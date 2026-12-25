import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The rendered view of one Markdown, CSV or HTML buffer, kept alive with its tab so
/// switching back and forth is instant.
///
/// A Markdown or CSV page is HTML from the format's renderer (`MarkdownHTMLRenderer`,
/// `CSVHTMLRenderer`), styled to match the editor and drawn on a transparent
/// background so the glass card shows through. Scripts in the document itself never
/// run; Silica's own small script (scroll position, updates while typing) runs in a separate
/// script world. Relative images load from disk through the `silica-preview:` scheme,
/// links to project files open in Silica, and web links open in the browser.
///
/// An HTML file is shown as a browser would show it: on its own background, with its
/// scripts running and the keyboard going to the page. It loads as a `file:` page, so
/// WebKit's rules for local files apply, as in Safari: the page can load the images,
/// styles and scripts around it, but its scripts can't read local files. The
/// `silica-preview:` scheme, which serves any file, isn't used for it.
final class DocumentPreview: NSObject, WKNavigationDelegate {
    let webView: PreviewWebView

    /// Opens another file in the project (a link to it was clicked).
    var onOpenFile: ((URL) -> Void)?
    /// Follows a `[[wikilink]]` that was clicked.
    var onOpenWikiLink: ((WikiLink) -> Void)?
    /// A character was typed; switch to the source and insert it.
    var onType: ((String) -> Void)?
    /// Keeps the editor beside the preview at the same place, while there is one.
    weak var scrollSync: PreviewScrollSync?

    private let fileURL: URL
    private let format: PreviewFormat
    /// The folder an HTML page may load files from.
    private let readAccessURL: URL
    private var pendingLine: Int?
    private var renderTask: Task<Void, Never>?
    /// HTML to show once the web content process may read `readAccessURL` (see `show(html:)`).
    private var pendingHTML: String?
    /// The load that gives the web content process access to `readAccessURL`.
    private var accessNavigation: WKNavigation?
    /// The web content process has been given access to `readAccessURL`, which it
    /// keeps until it exits.
    private var hasReadAccess = false
    /// The last load of the editor's text as the HTML page.
    private var pageNavigation: WKNavigation?
    /// `pageNavigation` has been asked for and hasn't committed yet. Only then may the
    /// page's own URL load, so a self-link, form or script can't swap the page for the
    /// file on disk.
    private var isStartingPage = false
    /// Where to scroll an HTML page to once it has loaded.
    private var pendingScroll: CGPoint?
    /// Where an HTML page was scrolled to when it was taken down (see `unloadPage()`).
    private var savedScroll: CGPoint?
    private var isUnloaded = false
    /// The page of a format Silica renders is there, for `update(_:)` to change in place.
    private var isPageLoaded = false
    private var baseURL: URL {
        URL(string: Self.scheme + "://local" + Self.encodedPath(fileURL.deletingLastPathComponent().path(percentEncoded: false)))!
    }

    static let scheme = "silica-preview"

    /// `readAccessURL` is the folder an HTML page may load files from, which should
    /// contain `fileURL`; it defaults to the file's own folder.
    init(fileURL: URL, format: PreviewFormat, readAccessURL: URL? = nil) {
        self.fileURL = fileURL
        self.format = format
        self.readAccessURL = readAccessURL ?? fileURL.deletingLastPathComponent()

        let configuration = WKWebViewConfiguration()
        if format == .html {
            configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        } else {
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.setURLSchemeHandler(LocalFileSchemeHandler(), forURLScheme: Self.scheme)
            configuration.userContentController.addUserScript(WKUserScript(
                source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient
            ))
        }
        webView = PreviewWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        if format.allowsSideBySide {
            // In Silica's own script world, so that nothing in the document can post to it.
            configuration.userContentController.add(ScrollMessageHandler(self), contentWorld: .defaultClient, name: "silicaScroll")
        }

        // An HTML page keeps the web view's own background, and the keyboard, as in a browser.
        guard format != .html else { return }
        webView.underPageBackgroundColor = .clear
        webView.setValue(false, forKey: "drawsBackground")
        webView.onType = { [weak self] characters in self?.onType?(characters) }
        NotificationCenter.default.addObserver(
            self, selector: #selector(syntaxThemeDidChange),
            name: .syntaxThemeDidChange, object: nil
        )
    }

    /// Swaps in the new code colors without reloading, so the scroll position stays.
    @objc private func syntaxThemeDidChange() {
        guard let data = try? JSONEncoder().encode(Self.css), let css = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("{ const style = document.querySelector('head > style'); if (style) style.textContent = \(css); }", in: nil, in: .defaultClient) { _ in }
    }

    /// Renders the file's `text` and, once loaded, scrolls to the block nearest `line`.
    /// An HTML page has no source lines to match, and comes back to where it was.
    func show(_ text: String, line: Int) {
        guard format != .html else {
            show(html: text)
            return
        }
        // Off the main actor, as a large file takes a while to turn into HTML. A newer
        // call takes over from one that is still rendering.
        renderTask?.cancel()
        renderTask = Task { [weak self, format] in
            let body = await Task.detached(priority: .userInitiated) {
                format.html(for: text)
            }.value
            guard let self, !Task.isCancelled else { return }
            // Set with the load it belongs to, not before: a page still loading from
            // an earlier call would take it when it finishes.
            self.pendingLine = line
            self.isPageLoaded = false
            self.webView.loadHTMLString(Self.page(body: body, isTable: format.isTable), baseURL: self.baseURL)
        }
    }

    /// Renders the file's `text` again into the page that's showing, which keeps its
    /// place and changes only the blocks that differ: loading the page anew, as
    /// `show(_:line:)` does, would blink with every pause in typing.
    func update(_ text: String) {
        renderTask?.cancel()
        renderTask = Task { [weak self, format] in
            let body = await Task.detached(priority: .userInitiated) {
                format.html(for: text)
            }.value
            guard let self, !Task.isCancelled else { return }
            guard isPageLoaded else {
                // Still loading an older text, or its process is gone.
                show(text, line: pendingLine ?? 1)
                return
            }
            webView.callAsyncJavaScript(
                "silica.update(body, css)", arguments: ["body": body, "css": Self.css], in: nil, in: .defaultClient
            ) { [weak self] _ in self?.scrollSync?.previewDidChange() }
        }
    }

    /// Scrolls to where the editor beside the preview is, a file of `lineCount` lines.
    func scroll(toSyncPosition position: Double, lineCount: Int, completion: @escaping () -> Void) {
        webView.evaluateJavaScript("silica.sync(\(position), \(PreviewScrollSync.end(lineCount: lineCount)))", in: nil, in: .defaultClient) { _ in completion() }
    }

    /// Scrolls to the block nearest `line`, and the editor beside the preview with it.
    func scroll(toLine line: Int) {
        guard isPageLoaded else {
            pendingLine = line
            return
        }
        webView.evaluateJavaScript("silica.goToLine(\(line))", in: nil, in: .defaultClient) { _ in }
    }

    /// Opens the callouts that the heading at `line` is folded away in, for an editor
    /// beside the preview that's about to go there. `scroll(toLine:)` does so itself.
    func revealHeading(atLine line: Int) {
        guard isPageLoaded else { return }
        webView.evaluateJavaScript("silica.revealHeading(\(line))", in: nil, in: .defaultClient) { _ in }
    }

    /// Hands the page's scroll messages on. The web view keeps its message handlers
    /// alive, and the preview keeps the web view: this breaks the circle.
    private final class ScrollMessageHandler: NSObject, WKScriptMessageHandler {
        private weak var preview: DocumentPreview?

        init(_ preview: DocumentPreview) {
            self.preview = preview
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let position = message.body as? Double else { return }
            preview?.scrollSync?.previewDidScroll(to: position)
        }
    }

    /// Shows `html` as if it were the file. The text comes from the editor, not the
    /// disk, so unsaved changes show and it's read in the editor's encoding: WebKit
    /// takes a file without a `<meta charset>` to be Latin-1.
    ///
    /// WebKit only lets an HTML string load local files once the process has been
    /// given access by loading a file URL, and only a load that gets as far as showing
    /// the file gives access to the whole of `readAccessURL`. So the first time, the
    /// file itself is loaded from disk with its scripts off, and the editor's text
    /// takes its place as soon as that's begun.
    private func show(html: String) {
        isUnloaded = false
        // Coming back to the same place in the page, as a Markdown preview comes back
        // to the editor's line.
        scrollPosition { [weak self] position in
            // Not if the source was shown again in the meantime.
            guard let self, !isUnloaded else { return }
            // A place the page hasn't got to yet, or had when it was taken down,
            // comes before where it is now.
            pendingScroll = pendingScroll ?? savedScroll ?? position
            savedScroll = nil
            load(html: html)
        }
    }

    /// Takes an HTML page down while the source is showing, so its scripts, timers,
    /// sound and video don't carry on unseen. `show(_:line:)` brings it back from the
    /// editor's text, at the same place.
    func unloadPage() {
        guard format == .html, !isUnloaded else { return }
        isUnloaded = true
        scrollPosition { [weak self] position in
            // Not if the preview was shown again in the meantime.
            guard let self, isUnloaded else { return }
            savedScroll = pendingScroll ?? savedScroll ?? position
            pendingScroll = nil
            // An empty page at the same address, which the process may already load.
            load(html: "")
        }
    }

    private func scrollPosition(_ completion: @escaping (CGPoint?) -> Void) {
        webView.evaluateJavaScript("[window.scrollX, window.scrollY]", in: nil, in: .defaultClient) { result in
            let offset = (try? result.get()) as? [Double]
            completion(offset.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil })
        }
    }

    private func load(html: String) {
        if pendingHTML != nil {
            // Still being given access; show this text when it's done instead.
            pendingHTML = html
        } else if hasReadAccess {
            loadPage(html)
        } else {
            hasReadAccess = true
            pendingHTML = html
            accessNavigation = webView.loadFileURL(fileURL, allowingReadAccessTo: readAccessURL)
        }
    }

    private func loadPage(_ html: String) {
        isStartingPage = true
        pageNavigation = webView.loadHTMLString(html, baseURL: fileURL)
    }

    /// Loads the page that was waiting for access to the folder.
    private func showPendingHTML() {
        guard let html = pendingHTML else { return }
        pendingHTML = nil
        accessNavigation = nil
        loadPage(html)
    }

    /// The file couldn't be loaded from disk (it's gone, say), so the process has no
    /// access. The page still shows, without the files around it, and the next time
    /// asks again.
    private func accessDidFail(_ navigation: WKNavigation) {
        guard navigation === accessNavigation else { return }
        hasReadAccess = false
        showPendingHTML()
    }

    /// The 1-based source line of the first block visible at the top.
    func topVisibleLine(_ completion: @escaping (Int) -> Void) {
        webView.evaluateJavaScript("silica.topLine()", in: nil, in: .defaultClient) { result in
            completion((try? result.get()) as? Int ?? 1)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if format == .html {
            if navigation === pageNavigation, let scroll = pendingScroll {
                pendingScroll = nil
                webView.evaluateJavaScript("window.scrollTo(\(scroll.x), \(scroll.y))", in: nil, in: .defaultClient) { _ in }
            }
            return
        }
        isPageLoaded = true
        guard let line = pendingLine else { return }
        pendingLine = nil
        webView.evaluateJavaScript("silica.scrollToLine(\(line))", in: nil, in: .defaultClient) { [weak self] _ in
            self?.scrollSync?.previewDidChange()
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === accessNavigation {
            // The process has its access; no need to show the file as it is on disk.
            showPendingHTML()
        } else if navigation === pageNavigation {
            // From here the page's own scripts run, and may not load its URL again.
            isStartingPage = false
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if navigation === pageNavigation { isStartingPage = false }
        accessDidFail(navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // A load that a newer one took over from fails here too; the newer one is
        // still starting.
        if navigation === pageNavigation { isStartingPage = false }
        accessDidFail(navigation)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        // Only the page itself loads in place (and subframes, e.g. an embedded video);
        // every other navigation is a link and is handled here instead.
        guard let url = navigationAction.request.url,
              navigationAction.targetFrame?.isMainFrame != false,
              url.absoluteString != baseURL.absoluteString, url.scheme != "about",
              !loadsInPlace(url, navigationAction.navigationType) else {
            // The file as it is on disk, loaded for access to its folder, runs nothing.
            if pendingHTML != nil { preferences.allowsContentJavaScript = false }
            decisionHandler(.allow, preferences)
            return
        }
        decisionHandler(.cancel, preferences)

        if format == .html {
            // Only a click opens anything, not a page's script sending it elsewhere.
            guard navigationAction.navigationType == .linkActivated else { return }
            if url.isFileURL {
                let target = URL(filePath: url.path(percentEncoded: false))
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: target.path(percentEncoded: false), isDirectory: &isDirectory), !isDirectory.boolValue {
                    onOpenFile?(target)
                }
            } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
                NSWorkspace.shared.open(url)
            }
            return
        }

        if url.scheme == WikiLink.scheme {
            guard navigationAction.navigationType == .linkActivated, let link = WikiLink(url: url) else { return }
            onOpenWikiLink?(link)
        } else if url.scheme == Self.scheme {
            let path = url.path(percentEncoded: false)
            if let fragment = url.fragment, path == baseURL.path(percentEncoded: false) || path == fileURL.path(percentEncoded: false) {
                // An #anchor in this document.
                let id = fragment.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
                webView.evaluateJavaScript("{ const target = document.getElementById('\(id)'); silica.reveal(target); target?.scrollIntoView(); }", in: nil, in: .defaultClient) { _ in }
                return
            }
            let target = URL(filePath: path)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: target.path(percentEncoded: false), isDirectory: &isDirectory), !isDirectory.boolValue {
                onOpenFile?(target)
            }
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
            NSWorkspace.shared.open(url)
        }
    }

    /// For an HTML file: the page while Silica is loading it, and a place in it
    /// (`#anchor`). Any other navigation to the page itself would load the file from
    /// disk, without unsaved edits and in the wrong encoding, so it's cancelled with
    /// the rest.
    private func loadsInPlace(_ url: URL, _ type: WKNavigationType) -> Bool {
        guard format == .html, url.isFileURL, url.query == nil,
              url.standardizedFileURL.path(percentEncoded: false) == fileURL.standardizedFileURL.path(percentEncoded: false) else { return false }
        // A jump within the page, which doesn't reload it.
        if url.fragment != nil { return true }
        // Silica's own loads, which are neither a reload, a link nor a form: the file
        // from disk for access, then the editor's text. That one is let through for
        // as long as it's starting, not once: when two loads follow closely, either's
        // check may come first, or only the second's.
        return type == .other && (pendingHTML != nil || isStartingPage)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // A new process starts without the access the old one was given.
        hasReadAccess = false
        isPageLoaded = false
        pendingHTML = nil
        accessNavigation = nil
        isStartingPage = false
    }

    // MARK: Page

    private static func encodedPath(_ path: String) -> String {
        let directory = path.hasSuffix("/") ? path : path + "/"
        return directory.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? directory
    }

    private static func page(body: String, isTable: Bool) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8"><style>\(css)</style></head>
        <body\(isTable ? " class=\"csv\"" : "")><article>\(body)</article></body></html>
        """
    }

    private static func hex(_ value: UInt32) -> String {
        String(format: "#%06X", value)
    }

    static var tokenCSS: (light: String, dark: String) {
        var light = "", dark = ""
        let theme = EditorSettings.shared.syntaxTheme
        for kind in TokenKind.allCases {
            let pair = theme.hexPair(for: kind)
            light += ".tok-\(kind) { color: \(hex(pair.light)); }\n"
            dark += ".tok-\(kind) { color: \(hex(pair.dark)); }\n"
        }
        return (light, dark)
    }

    private static let calloutColors: (light: String, dark: String) = {
        var light = "", dark = ""
        for color in Callout.Color.allCases {
            let pair = switch color {
            case .blue: ("9, 105, 218", "88, 166, 255")
            case .green: ("26, 127, 55", "63, 185, 80")
            case .purple: ("130, 80, 223", "171, 125, 248")
            case .amber: ("154, 103, 0", "210, 153, 34")
            case .red: ("207, 34, 46", "248, 81, 73")
            case .teal: ("0, 118, 130", "76, 190, 200")
            case .gray: ("110, 110, 115", "160, 160, 166")
            }
            light += ".callout.\(color) { --color: \(pair.0); }\n"
            dark += ".callout.\(color) { --color: \(pair.1); }\n"
        }
        return (light, dark)
    }()

    private static var css: String {
        let size = Int(EditorSettings.shared.fontSize) + 1
        // Code in the editor's font, when one is chosen in Settings.
        let codeFont = EditorSettings.shared.fontFamily.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\", " } ?? ""
        let link = EditorSettings.shared.syntaxTheme.linkPair
        let tokens = tokenCSS
        return """
        :root { color-scheme: light dark; }
        html, body { background: transparent; margin: 0; }
        body {
          font: \(size)px/1.6 -apple-system, BlinkMacSystemFont, sans-serif;
          color: rgba(0, 0, 0, 0.86);
          -webkit-font-smoothing: antialiased;
        }
        article { padding: 24px 32px 48px; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 0.6em; font-weight: 650; }
        h1 { font-size: 1.9em; } h2 { font-size: 1.45em; } h3 { font-size: 1.2em; }
        h1, h2 { padding-bottom: 0.3em; border-bottom: 1px solid rgba(128, 128, 128, 0.25); }
        article > :first-child { margin-top: 0; }
        p, ul, ol, blockquote, pre, table { margin: 0 0 1em; }
        a { color: \(hex(link.light)); text-decoration: none; }
        a:hover { text-decoration: underline; }
        code, pre { font-family: \(codeFont)ui-monospace, "SF Mono", Menlo, monospace; font-size: 0.88em; }
        :not(pre) > code { padding: 0.15em 0.35em; border-radius: 4px; background: rgba(128, 128, 128, 0.14); }
        pre { padding: 12px 14px; border-radius: 8px; background: rgba(128, 128, 128, 0.10); overflow-x: auto; line-height: 1.45; }
        blockquote { margin-left: 0; padding: 0 1em; border-left: 3px solid rgba(128, 128, 128, 0.35); color: rgba(0, 0, 0, 0.6); }
        /* Callouts: `> [!NOTE]`. */
        .callout { --color: 110, 110, 115; margin: 0 0 1em; padding: 10px 14px; border-radius: 8px; background: rgba(var(--color), 0.09); }
        \(calloutColors.light)
        .callout-title { display: flex; align-items: flex-start; gap: 0.5em; color: rgb(var(--color)); font-weight: 600; }
        .callout-title > span { min-width: 0; overflow-wrap: anywhere; }
        /* As high as a line of the title, which may have several. */
        .callout-title > svg { flex: none; width: 1.1em; height: 1.6em; fill: none; stroke: currentColor; stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; }
        .callout-title > .chevron { width: 0.8em; }
        summary.callout-title { list-style: none; cursor: default; -webkit-user-select: none; user-select: none; }
        summary.callout-title::-webkit-details-marker { display: none; }
        summary.callout-title:focus { outline: none; }
        summary.callout-title:focus-visible { outline: 2px solid rgba(var(--color), 0.5); outline-offset: 3px; border-radius: 4px; }
        details[open] > .callout-title > .chevron { rotate: 90deg; }
        .callout-body { margin-top: 0.35em; }
        .callout-body > :first-child { margin-top: 0; }
        .callout-body > :last-child { margin-bottom: 0; }
        ul, ol { padding-left: 1.6em; }
        li > p { margin: 0 0 0.4em; }
        li.task { list-style: none; margin-left: -1.3em; }
        li.task input { margin: 0 0.45em 0 0; vertical-align: -1px; }
        li.task > p:first-of-type { display: inline; }
        /* Leave a little room above whatever block the preview scrolls to. */
        [data-line] { scroll-margin-top: 20px; }
        /* No scroll bar, like the rest of Silica. */
        ::-webkit-scrollbar { display: none; }
        hr { border: none; border-top: 1px solid rgba(128, 128, 128, 0.3); margin: 1.6em 0; }
        table { border-collapse: collapse; display: block; overflow-x: auto; }
        th, td { border: 1px solid rgba(128, 128, 128, 0.3); padding: 6px 12px; }
        th { font-weight: 600; background: rgba(128, 128, 128, 0.08); }
        img { max-width: 100%; }
        /* A diagram's text is as large as the text around it. A wide one shrinks to fit,
           but only while it can still be read; then it scrolls, like a table. */
        .diagram { margin: 0 0 1em; overflow-x: auto; }
        .diagram > svg {
          --width: calc(var(--natural-width) * \(Double(size) / SequenceDiagram.fontSize));
          display: block; margin: 0 auto; height: auto; max-width: none !important;
          width: max(min(100%, var(--width)), 0.7 * var(--width));
        }
        .diagram {
          --mermaid-primaryTextColor: currentColor; --mermaid-noteTextColor: currentColor;
          --mermaid-actorBkg: rgba(128, 128, 128, 0.10); --mermaid-rectBkgColor: rgba(128, 128, 128, 0.12);
          --mermaid-actorBorder: rgba(0, 0, 0, 0.35); --mermaid-actorLineColor: rgba(0, 0, 0, 0.22);
          --mermaid-signalColor: #55555A; --mermaid-sequenceNumberColor: #FFFFFF;
          /* Drawn over lines, so not see-through. */
          --mermaid-mainBkg: #FFFFFF; --mermaid-labelBoxBkgColor: #F4F4F5;
          --mermaid-activationBkgColor: #E4E4E7; --mermaid-activationBorderColor: #A9A9AF;
          --mermaid-noteBkgColor: #FFF7DB; --mermaid-noteBorderColor: #E0CB86;
        }
        /* CSV: a table as wide as its columns. The page scrolls both ways, under a
           header row that stays at the top. Borders are drawn per cell, as collapsed
           ones don't move with a sticky row. */
        .csv article { width: max-content; padding: 16px 20px 40px; }
        .csv table { display: table; overflow: visible; border-collapse: separate; border-spacing: 0; font-size: 0.92em; line-height: 1.45; }
        .csv th, .csv td { border-width: 0 1px 1px 0; padding: 5px 12px; vertical-align: top; }
        .csv th > div, .csv td > div { max-width: 32em; overflow: hidden; text-overflow: ellipsis; white-space: pre; }
        .csv tr > :first-child { border-left-width: 1px; }
        .csv th { position: sticky; top: 0; border-top-width: 1px; text-align: left; background: rgba(244, 244, 245, 0.94); -webkit-backdrop-filter: blur(12px); backdrop-filter: blur(12px); }
        .csv .num { text-align: right; font-variant-numeric: tabular-nums; }
        .note { color: rgba(0, 0, 0, 0.5); font-size: 0.92em; }
        ::selection { background: rgba(64, 120, 242, 0.25); }
        \(tokens.light)
        @media (prefers-color-scheme: dark) {
          body { color: rgba(255, 255, 255, 0.88); }
          a { color: \(hex(link.dark)); }
          blockquote { color: rgba(255, 255, 255, 0.6); }
          .callout { --color: 160, 160, 166; background: rgba(var(--color), 0.13); }
          \(calloutColors.dark)
          .csv th { background: rgba(44, 44, 46, 0.94); }
          .note { color: rgba(255, 255, 255, 0.5); }
          .diagram {
            --mermaid-actorBorder: rgba(255, 255, 255, 0.4); --mermaid-actorLineColor: rgba(255, 255, 255, 0.25);
            --mermaid-signalColor: #C4C4C9; --mermaid-sequenceNumberColor: #1C1C1E;
            --mermaid-mainBkg: #1C1C1E; --mermaid-labelBoxBkgColor: #3A3A3C;
            --mermaid-activationBkgColor: #58585C; --mermaid-activationBorderColor: #8E8E93;
            --mermaid-noteBkgColor: #453E26; --mermaid-noteBorderColor: #7A6C3A;
          }
          /* Background colors written in a diagram are mostly pale, made for dark text. */
          .diagram .rect { fill-opacity: 0.25; }
          \(tokens.dark)
        }
        """
    }

    /// Runs in Silica's own script world, not the document's.
    private static let script = """
    window.silica = {
      // Without those folded away in a callout or another <details>, which are nowhere
      // on the page.
      blocks() {
        const isFolded = document.querySelector('details:not([open])') !== null;
        return Array.from(document.querySelectorAll(isFolded ? `[data-line]:not(${this.folded}, ${this.folded} *)` : '[data-line]'));
      },
      folded: 'details:not([open]) > :not(summary:first-of-type)',
      // Opens what an element is folded away in.
      reveal(element) {
        for (let el = element?.parentElement; el; el = el.parentElement) { if (el.localName === 'details') el.open = true; }
      },
      // A heading is somewhere to go to, even one that's folded away.
      revealHeading(line) { this.reveal(document.querySelector(`:is(h1, h2, h3, h4, h5, h6)[data-line="${line}"]`)); },
      // A CSV table's header row stays at the top, over the rows scrolled under it.
      headerHeight() {
        const header = document.querySelector('.csv thead');
        return header ? header.getBoundingClientRect().height : 0;
      },
      scrollToLine(line) {
        this.revealHeading(line);
        let target = null;
        const blocks = this.blocks();
        for (const el of blocks) { if (+el.dataset.line <= line) target = el; else break; }
        const header = this.headerHeight();
        if (!target || target === blocks[0]) window.scrollTo(0, 0);
        else if (header) window.scrollTo(window.scrollX, window.scrollY + target.getBoundingClientRect().top - header);
        else target.scrollIntoView({ block: 'start' });
        this.settle();
      },
      topLine() {
        // At the top, the source starts from its first line too, not the first block's.
        if (window.scrollY < 1) return 1;
        const top = this.headerHeight() + 1;
        for (const el of this.blocks()) { if (el.getBoundingClientRect().bottom > top) return +el.dataset.line; }
        return 1;
      },

      // Scrolling with the editor beside the preview; see PreviewScrollSync.

      // The place at the end of the text: PreviewScrollSync.end(lineCount:).
      end: 1,
      // Where Silica last scrolled the page to, to tell that from the user's scrolling.
      settled: 0,
      // What's at the top, which stays there when the page is resized and wraps anew.
      topPlace: 0,
      settle() {
        this.settled = window.scrollY;
        this.topPlace = this.placeAt(window.scrollY);
      },
      didResize() {
        window.scrollTo(window.scrollX, this.heightOf(this.topPlace));
        this.settled = window.scrollY;
      },
      height() { return document.documentElement.scrollHeight; },
      // The blocks on either side of a place, as [source line, distance from the top]:
      // from the last block for which `isBefore`, to the first one on a later line.
      span(isBefore) {
        const blocks = this.blocks();
        const at = el => [+el.dataset.line, el.getBoundingClientRect().top + window.scrollY];
        let low = 0, high = blocks.length;
        while (low < high) {
          const middle = (low + high) >> 1;
          if (isBefore(...at(blocks[middle]))) low = middle + 1; else high = middle;
        }
        const start = low > 0 ? at(blocks[low - 1]) : [0, 0];
        while (low < blocks.length && +blocks[low].dataset.line <= start[0]) low++;
        return [start, low < blocks.length ? at(blocks[low]) : [Math.max(this.end, start[0] + 1), this.height()]];
      },
      placeAt(y) {
        const [[line, top], [nextLine, nextTop]] = this.span((_, top) => top <= y);
        return line + (nextTop > top ? Math.min((y - top) / (nextTop - top), 1) : 0) * (nextLine - line);
      },
      heightOf(place) {
        const [[line, top], [nextLine, nextTop]] = this.span(line => line <= place);
        return top + Math.min((place - line) / (nextLine - line), 1) * (nextTop - top);
      },
      sync(place, end) {
        this.end = end;
        const y = this.heightOf(place) - window.innerHeight * place / end;
        // Not for a rounding error, when it's the editor that has followed the page.
        if (Math.abs(y - window.scrollY) > 1.5) window.scrollTo(window.scrollX, y);
        this.settle();
      },
      place() {
        // The one as far down the window as it is down the text.
        let low = 0, high = 1;
        for (let i = 0; i < 16; i++) {
          const middle = (low + high) / 2;
          if (this.placeAt(window.scrollY + window.innerHeight * middle) / this.end > middle) low = middle; else high = middle;
        }
        return this.placeAt(window.scrollY + window.innerHeight * high);
      },
      didScroll() {
        if (Math.abs(window.scrollY - this.settled) < 2) return;
        this.settle();
        this.report();
      },
      report() { window.webkit.messageHandlers.silicaScroll?.postMessage(this.place()); },
      goToLine(line) {
        this.scrollToLine(line);
        this.report();
      },

      // Whether each <details> is open in the source, whatever has been clicked since.
      written: new WeakMap(),
      noteFolds(root) {
        for (const el of root.querySelectorAll('details')) { if (!this.written.has(el)) this.written.set(el, el.open); }
      },
      // Folds what's in a new block as in the old one it takes the place of, except
      // where the source now says otherwise.
      keepFolds(from, to) {
        const details = node => node.nodeType === Node.ELEMENT_NODE
          ? [...(node.localName === 'details' ? [node] : []), ...node.querySelectorAll('details')] : [];
        const old = details(from), fresh = details(to);
        fresh.forEach((el, i) => {
          const written = this.written.get(el);
          el.open = old.length === fresh.length && this.written.get(old[i]) === written ? old[i].open : written;
        });
      },

      // Puts in the blocks that differ, and leaves the ones before and after them.
      update(body, css) {
        const style = document.querySelector('head > style');
        if (style.textContent !== css) style.textContent = css;
        const article = document.querySelector('article');
        const template = document.createElement('template');
        template.innerHTML = body;
        this.noteFolds(template.content);
        const old = Array.from(article.childNodes), fresh = Array.from(template.content.childNodes);
        const lined = node => node.nodeType === Node.ELEMENT_NODE
          ? [node, ...node.querySelectorAll('[data-line]')].filter(el => el.dataset.line) : [];
        // The same but for its place in the source, which the old one takes on.
        const matches = (a, b) => {
          this.keepFolds(a, b);
          const from = lined(b), to = lined(a);
          if (from.length !== to.length) return false;
          const lines = to.map(el => el.dataset.line);
          to.forEach((el, i) => { el.dataset.line = from[i].dataset.line; });
          if (a.isEqualNode(b)) return true;
          to.forEach((el, i) => { el.dataset.line = lines[i]; });
          return false;
        };
        let start = 0, end = 0;
        const shared = Math.min(old.length, fresh.length);
        while (start < shared && matches(old[start], fresh[start])) start++;
        while (end < shared - start && matches(old[old.length - 1 - end], fresh[fresh.length - 1 - end])) end++;
        // Blocks that were edited, and not added or removed.
        if (old.length === fresh.length) {
          for (let i = start; i < old.length - end; i++) this.keepFolds(old[i], fresh[i]);
        }
        const next = old[old.length - end] ?? null;
        for (const node of old.slice(start, old.length - end)) node.remove();
        for (const node of fresh.slice(start, fresh.length - end)) article.insertBefore(node, next);
        this.settle();
      }
    };
    silica.noteFolds(document);
    // Folding moves everything below it. The event doesn't bubble.
    document.addEventListener('toggle', () => { silica.topPlace = silica.placeAt(window.scrollY); }, true);
    window.addEventListener('scroll', () => silica.didScroll(), { passive: true });
    window.addEventListener('resize', () => silica.didResize());
    """
}

/// The preview's web view: printable keys hand control back to the editor, when
/// `onType` is set.
final class PreviewWebView: WKWebView {
    var onType: ((String) -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control])
        if let onType, modifiers.isEmpty, let characters = event.characters, !characters.isEmpty,
           characters.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            onType(characters)
            return
        }
        // Space, arrows and page keys keep scrolling the preview.
        super.keyDown(with: event)
    }
}

/// Serves local files (images next to the document) to the preview.
private final class LocalFileSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let data = try? Data(contentsOf: URL(filePath: url.path(percentEncoded: false))) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        urlSchemeTask.didReceive(URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// Hosts a buffer's preview web view in the editor card.
struct PreviewHost: NSViewRepresentable {
    let preview: DocumentPreview
    /// Whether the preview takes the keyboard when it's put in the card: not in a
    /// pane that isn't the focused one.
    var takesFocus = true
    /// Whether this card is still the one showing the preview; see `TextViewHost`.
    var isCurrent: () -> Bool = { true }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if preview.webView.superview !== container, isCurrent() {
            container.subviews.forEach { $0.removeFromSuperview() }
            attach(to: container)
        }
    }

    private func attach(to container: NSView) {
        let webView = preview.webView
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
        guard takesFocus else { return }
        DispatchQueue.main.async {
            webView.window?.makeFirstResponder(webView)
        }
    }
}
