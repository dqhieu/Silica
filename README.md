# Silica

A lightweight code editor for macOS, made of glass. Open a folder, find files fast,
and edit with syntax highlighting and a Markdown, HTML and CSV preview. Images, PDFs
and video open beside your code, all in a native SwiftUI and AppKit app.

![Silica editing a Swift project, with the file tree on the left and the editor on a glass card](.github/assets/screenshot.jpg)

## Download

Get the latest DMG from [Releases](https://github.com/dqhieu/Silica/releases/latest),
open it and drag Silica to Applications. Or install it with [Homebrew](https://brew.sh):

```
brew install --cask dqhieu/tap/silica
```

Silica checks for updates once a day and installs them for you; you can turn that
off in Settings › General.

Silica needs macOS 15 or later. The Liquid Glass look needs macOS 26; earlier versions get plain bordered cards.

## Features

- **Projects.** Open a folder to get a window with a file tree. Files and folders
  your `.gitignore` excludes are dimmed, and the tree updates as files change on disk.
  Create, rename and move files to the Trash right in the tree, and filter it as you type.
  Go through it with the arrow keys: → and ← expand and collapse a folder, and files
  open as you reach them, in one tab that's reused until you click or edit the file.
- **Git.** In a git repository, changed files carry a letter in the tree
  (M for modified, U for untracked and so on) and the status bar names the branch.
  The Source Control panel lists every changed file; select one to see its changes
  inline or side by side, with the words that changed marked. Stage whole files or
  single changes, write a message and commit (or amend or undo the last commit),
  then fetch, pull and push. The branch name opens a list you can search to switch,
  create, merge, rename or delete branches, and changes can be discarded or stashed.
  When a merge or rebase stops for conflicts, the panel offers to continue or abort
  and the editor offers to accept either side. Below the changes is the branch's
  history, or one file's: open a commit to see its files and what it did to each.
  Line Blame in the View menu shows who last changed the line you're on.
- **A file tree that keeps its bearings.** Scrolled deep into a project, the folders
  that contain the rows you're looking at stay pinned at the top. Folders show their
  Finder icons, so custom icons and packages such as `.xcodeproj` look like what they are.
- **Quick Open, project search and replace.** Jump to any file with fuzzy matching, or
  search the text of every file in the project and replace what it finds: one match,
  one file's, or all of them at once.
- **Tabs.** Drag tabs to reorder them, step through them with ⌃Tab, and close one with
  a middle click. With more tabs than fit, a mouse wheel scrolls the tab bar.
  Right-click a tab to reveal its file in the explorer or in Finder, or to copy its path.
- **Split panes.** Split the editor to the right or downwards, as often as you like, to
  see files side by side, or two places in one file: a new pane opens on the file you're
  in, and an edit in one pane shows in the other. ⌥-click a file in the explorer to
  open it in a new pane. Each pane has its own tabs: drag a tab onto another pane to
  move it there, and drag the line between two panes to resize them. Preview a
  Markdown file in one pane while you write it in the other.
- **Syntax highlighting** for 27 languages, including Swift, JavaScript, TypeScript,
  Python, Go, Rust, C, C++, Java, Kotlin, Dart, HTML, CSS, JSON, YAML and Markdown. Diff and
  patch files show added lines in green and removed lines in red.
- **Nine color themes**, each with a light and a dark palette: Atom One, GitHub,
  Xcode, Solarized, Catppuccin, Gruvbox, Tokyo Night, Rosé Pine and Dracula.
- **Your fonts.** Choose the editor's font and size, and set the sidebar's text size
  on its own, in Settings › Fonts & Colors.
- **Markdown preview**, with highlighted code blocks, and with Mermaid sequence diagrams
  (`sequenceDiagram` in a `mermaid` code block) drawn as diagrams. Show it in place of the
  source, or beside it (⌥⇧⌘V): the two scroll together, and the preview follows as you
  type. Settings › Editor puts one above the other instead. Silica remembers your last
  choice when you open another Markdown file.
- **Wikilinks.** Click a `[[note]]`, `[[note#Heading]]` or `[[note|text]]` in a Markdown
  preview to go to that file, wherever it is in the project. It takes the place of the
  tab you're in, as a preview; Settings › Editor can open a new tab or the editor instead.
- **Callouts.** GitHub's alerts (`> [!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` and
  `[!CAUTION]`) and Obsidian's callouts show in color with an icon in a Markdown preview.
  `> [!NOTE] Title` gives one a title of its own, and with `[!NOTE]+` or `[!NOTE]-` it
  folds with a click, and starts open or closed.
- **CSV preview.** See `.csv` and `.tsv` files as a table.
- **HTML preview.** `.html` files render as in a browser, with their styles, images
  and scripts, and with your unsaved changes.
- **Images, PDFs and video.** Images, PDF files and videos open in their own tabs
  instead of as binary files. Animated GIFs, PNGs and WebPs play, a password-protected
  PDF asks for its password, and each tab keeps its place in its video.
- **Code folding.** A ribbon beside the line numbers shows how blocks nest. Point at it
  to see a block, and click to fold it; click again, or the ••• after its first line,
  to open it. Going to folded text, with Find for example, opens it too. Turn the
  ribbon off in Settings › Editor.
- **Outline.** A sidebar on the right lists a Markdown file's headings, or the types and
  functions of a source file, inside one another. Click one to go to it, in the editor
  and in the preview. The one the cursor is in is highlighted.
- **File info.** The same sidebar shows a file's size, dates, Finder tags, permissions,
  owner and path, its encoding and line endings, and how many lines, words and
  characters it has, or the selection has.
- **Editing tools.** Line numbers, indent guides, an optional minimap, word wrap, go to
  line, toggle comment, and moving or duplicating lines.
- **A terminal under the editor.** ⌃`, or the button at the end of the tab bar,
  opens your shell in the project's folder, in a card of its own below the editor.
  In Settings → General, turn on “Terminal follows the active file’s folder”
  to switch to a shell in that folder as you move between project files. If
  none is there, Silica reuses a tab started in that folder or opens a new one.
  Other shells keep running, and any manual changes of directory are preserved.
  Open as many as you need with ⌃⇧` or the card's + button: each gets a tab in the
  card's header, which you can drag to another place in the row. It runs on
  [libghostty](https://lib.ghostty.org), the terminal emulator inside Ghostty, so
  full-screen programs, true color and the mouse work as they do there. It follows
  the editor's font, and light and dark mode. ⌘-click a web address to open it, or
  a file's path to open the file in a tab, at the line a compiler or a search
  printed after it.
- **Picks up where you left off.** Projects reopen their tabs, and recent projects
  and files are on the welcome window.
- **Single files and quick notes.** A file that isn't in an open project or a git
  repository opens in a small window of its own, without a file tree, and is
  listed in the recents by itself. New File works with no project open too: the note
  asks where to go when you save it.
- **Works with Finder.** Use Open With or drop files on the Dock icon. Drag a file or
  folder out of the sidebar, or the project's folder icon from beside its name, to
  hand it to Terminal, Finder or another app.
- **Opens from the terminal.** `silica .` opens the current folder as a project, and
  `silica <file>` opens a file, in its project if it has one. Homebrew installs the
  command with the app; otherwise install it from Settings › General.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘P | Quick Open |
| ⇧⌘F | Find in Project |
| ⌥⌘J | Filter files in the tree |
| ⌘L | Go to Line |
| ⇧⌘V | Toggle Markdown, CSV or HTML preview |
| ⌥⇧⌘V | Show a Markdown file and its preview side by side |
| ⌃⌘S | Show or hide the left sidebar |
| ⌥⌘B | Show or hide the right sidebar |
| ⌃` | Show the terminal, or hide it from there |
| ⌃⇧` | New terminal |
| ⌘K | Clear the terminal |
| ⌃Tab / ⌃⇧Tab | Select the next or previous tab (also ⇧⌘] / ⇧⌘[); from a terminal, the terminals' tabs |
| ⌘D / ⇧⌘D | Split the editor to the right or downwards |
| ⌥⌘→ / ⌥⌘← | Go to the next or previous pane |
| ⌃⌘W | Close the pane, keeping its tabs |
| ⌘/ | Toggle comment |
| ⌥↑ / ⌥↓ | Move lines up or down |
| ⇧⌥↑ / ⇧⌥↓ | Duplicate lines up or down |
| ⌥Z | Word wrap |
| ⌘+ / ⌘− / ⌘0 | Increase, decrease or reset the font size |

## Building from source

You need Xcode 27 or later.

1. Clone the repository and open `Silica.xcodeproj`.
2. In the Silica target's Signing & Capabilities, choose your own team (or "Sign to
   Run Locally"). Please don't commit that change.
3. Press ⌘R. Xcode fetches the Swift packages on the first build.

## Contributing

Bug reports, ideas and pull requests are welcome. Read
[CONTRIBUTING.md](CONTRIBUTING.md) before you start on a change.

## Star History

<a href="https://www.star-history.com/?repos=dqhieu%2Fsilica&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=dqhieu/silica&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=dqhieu/silica&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=dqhieu/silica&type=date&legend=top-left" />
 </picture>
</a>

## License

Silica is released under the [MIT License](LICENSE). It includes
[swift-markdown](https://github.com/swiftlang/swift-markdown),
[swift-cmark](https://github.com/swiftlang/swift-cmark),
[Sparkle](https://sparkle-project.org),
[libghostty-vt](https://lib.ghostty.org) and the sequence diagrams of
[Mermaid](https://mermaid.js.org), whose licenses are in
`Silica/Resources/Licenses` and in Settings › About.
