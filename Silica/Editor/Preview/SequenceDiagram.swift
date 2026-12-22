import Foundation
import JavaScriptCore

/// Draws Mermaid sequence diagrams (` ```mermaid ` blocks that start with
/// `sequenceDiagram`) as SVG for the Markdown preview.
///
/// The drawing is done by Mermaid itself, bundled with only its sequence diagrams (see
/// `scripts/mermaid/build.sh`). It runs in a JavaScriptCore context of its own, which
/// has no page, files or network to reach, so the preview's web view still runs no
/// scripts but Silica's.
nonisolated struct SequenceDiagram {
    /// An `<svg>` element, safe to put in the page as it is.
    let svg: String
    /// Its natural width in px, where its text is `fontSize` px.
    let width: Double

    /// The size of the text in a drawing, Mermaid's default.
    static let fontSize = 16.0

    /// Whether a fenced code block may be a sequence diagram. Cheap, so that a file
    /// without one never loads Mermaid; Mermaid has the last word, as comments, front
    /// matter and directives can all come before `sequenceDiagram`.
    static func isCandidate(_ code: String, fenceName: String?) -> Bool {
        // The rest of the line after the fence can hold more than the name.
        fenceName?.split(whereSeparator: \.isWhitespace).first?.lowercased() == "mermaid"
            && code.contains("sequenceDiagram")
    }

    /// Nil if `code` isn't a valid sequence diagram, or is one Mermaid can't draw.
    init?(_ code: String) {
        self.init(code, renderer: .shared)
    }

    init?(_ code: String, renderer: Renderer?) {
        guard let (svg, width) = renderer?.draw(code), width.isFinite, width > 0,
              SVGCheck.isSafe(svg) else { return nil }
        self.svg = svg
        self.width = width
    }

    // MARK: Mermaid

    /// Mermaid, loaded and ready to draw.
    final class Renderer: @unchecked Sendable {
        /// Loaded by the first diagram, and kept for the next ones and for each refresh
        /// while typing.
        static let shared = Bundle.main.url(forResource: "mermaid-sequence.min", withExtension: "js")
            .flatMap(Renderer.init(scriptURL:))

        private let function: JSValue
        /// Previews render in the background, and several can at once.
        private let lock = NSLock()

        init?(scriptURL: URL) {
            guard let script = try? String(contentsOf: scriptURL, encoding: .utf8),
                  let context = JSContext() else { return nil }
            context.evaluateScript(script, withSourceURL: scriptURL)
            guard let function = context.objectForKeyedSubscript("drawSequenceDiagram"), function.isObject else { return nil }
            self.function = function
        }

        fileprivate func draw(_ code: String) -> (svg: String, width: Double)? {
            lock.withLock {
                guard let drawing = function.call(withArguments: [code]),
                      let svg = drawing.objectForKeyedSubscript("svg"), svg.isString,
                      let width = drawing.objectForKeyedSubscript("width"), width.isNumber else { return nil }
                return (svg.toString(), width.toDouble())
            }
        }
    }
}

/// Lets a drawing into the page only if it's made of nothing but shapes and text.
///
/// Mermaid escapes the text of a diagram and checks its own output, but that text can
/// come from anyone, so Silica doesn't count on it: a drawing with a script, a link, a
/// style sheet, or anything that loads from elsewhere is turned down as a whole.
nonisolated private final class SVGCheck: NSObject, XMLParserDelegate {
    private static let elements: Set<String> = [
        "svg", "g", "path", "rect", "circle", "ellipse", "polygon", "polyline", "line",
        "text", "tspan", "title", "desc",
    ]
    private static let attributes: Set<String> = [
        "xmlns", "viewBox", "width", "height", "preserveAspectRatio", "class", "id", "role",
        "style", "transform", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry",
        "dx", "dy", "d", "points", "fill", "fill-opacity", "fill-rule", "clip-rule", "stroke",
        "stroke-width", "stroke-dasharray", "stroke-dashoffset", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-opacity", "opacity", "filter", "color",
        "font-family", "font-size", "font-weight", "font-style", "text-anchor",
        "dominant-baseline", "text-decoration", "letter-spacing", "pointer-events", "xml:space",
    ]

    private var isSafe = true

    static func isSafe(_ svg: String) -> Bool {
        // Nothing before the root element, such as a document type.
        guard svg.hasPrefix("<svg") else { return false }
        let check = SVGCheck()
        let parser = XMLParser(data: Data(svg.utf8))
        parser.delegate = check
        return parser.parse() && check.isSafe
    }

    private func reject(_ parser: XMLParser) {
        isSafe = false
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        guard Self.elements.contains(name), attributes.allSatisfy({ name, value in
            // Mermaid's own data- and aria- attributes hold names from the diagram,
            // which nothing in the page reads.
            if name.hasPrefix("data-") || name.hasPrefix("aria-") { return true }
            // A backslash can spell `url(` another way in CSS.
            return Self.attributes.contains(name) && !value.contains("\\")
                && value.range(of: "url(", options: .caseInsensitive) == nil
        }) else { return reject(parser) }
    }

    // An HTML page doesn't read these as XML does, so what's in them could turn into markup.
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { reject(parser) }
    func parser(_ parser: XMLParser, foundComment comment: String) { reject(parser) }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { reject(parser) }
}
