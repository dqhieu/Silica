import Foundation
import Testing

private let renderer = SequenceDiagram.Renderer(scriptURL: URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Silica/Resources/mermaid-sequence.min.js"))

private func draw(_ code: String) -> SequenceDiagram? {
    SequenceDiagram(code, renderer: renderer)
}

/// The names of the elements in a drawing, and the names and values of their attributes.
private final class Markup: NSObject, XMLParserDelegate {
    var elements: Set<String> = []
    var attributes: [(name: String, value: String)] = []

    init(_ svg: String) {
        super.init()
        let parser = XMLParser(data: Data(svg.utf8))
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        elements.insert(name)
        self.attributes += attributes.map { ($0.key, $0.value) }
    }
}

@Suite("Sequence diagrams")
struct SequenceDiagramTests {
    @Test func bundledMermaidLoads() {
        #expect(renderer != nil)
    }

    @Test(arguments: [
        ("mermaid", "sequenceDiagram\nA->>B: Hi", true),
        ("Mermaid title=\"Login\"", "sequenceDiagram\nA->>B: Hi", true),
        ("mermaid", "%% A comment\nsequenceDiagram\nA->>B: Hi", true),
        ("mermaid", "flowchart LR\nA --> B", false),
        ("swift", "let sequenceDiagram = 1", false),
        ("", "sequenceDiagram\nA->>B: Hi", false),
    ])
    func onlyMermaidFencesAreCandidates(fence: String, code: String, expected: Bool) {
        #expect(SequenceDiagram.isCandidate(code, fenceName: fence) == expected)
        #expect(!SequenceDiagram.isCandidate(code, fenceName: nil))
    }

    @Test(arguments: [
        "sequenceDiagram\nAlice->>Bob: Hi",
        "%% A comment\n\nsequenceDiagram\nAlice->>Bob: Hi",
        "---\ntitle: Greeting\n---\nsequenceDiagram\nAlice->>Bob: Hi",
        "sequenceDiagram\r\nAlice->>Bob: Hi\r\n",
        """
        sequenceDiagram
          autonumber
          participant Alice
          actor Bob
          box Aqua Group
          participant D@{ "type": "database" } as Store
          end
          Alice->>+Bob: Hi
          Note right of Bob: Thinks
          Note over Alice,Bob: Both
          rect rgb(200, 220, 255)
          loop Every minute
            Bob-->>-Alice: Hi
          end
          end
          alt yes
            Alice-)D: Save
          else no
            Alice-xBob: Stop
          end
          par one
            Alice->>Bob: 1
          and two
            Alice->>D: 2
          end
          critical a
            Alice->>Bob: 1
          option b
            Alice->>Bob: 2
          end
          opt o
            break b
              Alice->>Bob: 1
            end
          end
          create participant New
          Bob->>New: Make
          destroy New
          New--xBob: Gone
        """,
    ])
    func validDiagramsAreDrawn(code: String) throws {
        let diagram = try #require(draw(code))
        #expect(diagram.svg.hasPrefix("<svg"))
        #expect(diagram.svg.contains(">Alice</text>"))
        #expect(diagram.svg.contains(">Bob</text>"))
        #expect(diagram.width > 100)
    }

    @Test(arguments: [
        "",
        "sequenceDiagram\nAlice->>",
        "sequenceDiagram\nloop Forever\nAlice->>Bob: Hi",
        "flowchart LR\nsequenceDiagram --> B",
        "not a diagram, but sequenceDiagram is in it",
    ])
    func invalidAndOtherDiagramsAreNot(code: String) {
        #expect(draw(code) == nil)
        // And don't get in the way of the next one.
        #expect(draw("sequenceDiagram\nA->>B: Hi") != nil)
    }

    @Test func moreParticipantsMakeAWiderDiagram() throws {
        let two = try #require(draw("sequenceDiagram\nA->>B: Hi"))
        let ten = try #require(draw("sequenceDiagram\n" + (1...9).map { "P\($0)->>P\($0 + 1): Hi" }.joined(separator: "\n")))
        #expect(ten.width > two.width * 2)
    }

    /// Text that tries to get markup, a script or a request into the page is shown as
    /// text or left out.
    @Test(arguments: [
        "sequenceDiagram\nparticipant A as <img src=x onerror=alert(1)>\nA->>B: Hi",
        "sequenceDiagram\nA->>B: <script>alert(1)</script>",
        "sequenceDiagram\nA->>B: </text></svg><script>alert(1)</script>",
        "sequenceDiagram\nA->>B: #lt;script#gt;alert(1)#lt;/script#gt; #60;img src=x onerror=alert(1)#62;",
        "sequenceDiagram\nA->>B: <a href=\"javascript:alert(1)\">x</a> <iframe src=\"https://example.com\"></iframe>",
        "sequenceDiagram\nA->>B: ![x](https://example.com/x.png) [y](https://example.com)",
        "sequenceDiagram\nNote over A: <style>*{background:url(https://example.com)}</style>",
        "sequenceDiagram\nNote over A: <![CDATA[<script>alert(1)</script>]]><!-- x --><?x y?>",
        "sequenceDiagram\nparticipant A\nlink A: Docs @ https://example.com\nlinks A: {\"X\": \"javascript:alert(1)\"}\nA->>B: Hi",
        "sequenceDiagram\nparticipant A\nproperties A: {\"class\": \"x\\\" onload=\\\"alert(1)\"}\nA->>B: Hi",
        "sequenceDiagram\nparticipant A\" onload=\"alert(1)\nA\" onload=\"alert(1)->>B: Hi",
        "sequenceDiagram\nrect url(https://example.com/x)\nA->>B: Hi\nend",
        "sequenceDiagram\nrect red\" onload=\"alert(1)\nA->>B: Hi\nend",
        "sequenceDiagram\nbox url(https://example.com/x) G\nparticipant A\nend\nA->>B: Hi",
        "%%{init: {'securityLevel': 'loose', 'themeCSS': '*{background:url(https://example.com)}'}}%%\nsequenceDiagram\nA->>B: <b onclick=\"alert(1)\">x</b>",
        "%%{init: {'themeVariables': {'actorBkg': 'url(https://example.com)', 'fontFamily': 'x\\\"><script>alert(1)</script>'}}}%%\nsequenceDiagram\nA->>B: Hi",
        "%%{init: {'sequence': {'actorFontFamily': 'x;background:url(https://example.com)', 'messageFontFamily': '\\\"><script>'}}}%%\nsequenceDiagram\nA->>B: Hi",
        "%%{init: {'__proto__': {'securityLevel': 'loose'}, 'constructor': {'prototype': {'x': 1}}}}%%\nsequenceDiagram\nA->>B: Hi",
        "---\ntitle: </title><script>alert(1)</script>\nconfig:\n  htmlLabels: true\n  themeCSS: 'body{display:none}'\n---\nsequenceDiagram\naccTitle: <script>alert(1)</script>\naccDescr: <img src=x onerror=alert(1)>\nA->>B: Hi",
    ])
    func untrustedTextStaysText(code: String) throws {
        let diagram = try #require(draw(code))
        let markup = Markup(diagram.svg)
        #expect(markup.elements.isSubset(of: ["svg", "g", "path", "rect", "circle", "ellipse", "polygon", "polyline", "line", "text", "tspan", "title", "desc"]))
        for (name, value) in markup.attributes {
            #expect(!name.lowercased().hasPrefix("on") && !["href", "xlink:href", "src"].contains(name))
            guard !name.hasPrefix("data-"), !name.hasPrefix("aria-") else { continue }
            #expect(!value.lowercased().contains("url(") && !value.contains("example.com"))
        }
    }

    /// The same, for output Mermaid isn't expected to make.
    @Test(arguments: [
        "<svg><script>alert(1)</script></svg>",
        "<svg onload=\"alert(1)\"></svg>",
        "<svg><a href=\"https://example.com\"><text>x</text></a></svg>",
        "<svg><image href=\"https://example.com/x.png\"/></svg>",
        "<svg><foreignObject><p>x</p></foreignObject></svg>",
        "<svg><style>*{display:none}</style></svg>",
        "<svg><rect fill=\"URL(https://example.com)\"/></svg>",
        "<svg><rect style=\"fill:u\\72l(https://example.com)\"/></svg>",
        "<svg><!-- x --></svg>",
        "<svg><text><![CDATA[<script>]]></text></svg>",
        "<svg><text>x</text></svg><script>alert(1)</script>",
        "<!DOCTYPE svg [<!ENTITY x \"y\">]><svg><text>&x;</text></svg>",
        "<svg><text>x</svg>",
    ])
    func onlyShapesAndTextGetIntoThePage(svg: String) throws {
        let quoted = String(decoding: try JSONEncoder().encode(svg), as: UTF8.self)
        #expect(try drawing(returning: "{ svg: \(quoted), width: 10 }") == nil)
    }

    @Test func anythingButADrawingIsTurnedDown() throws {
        #expect(try drawing(returning: "{ svg: '<svg><text>x</text></svg>', width: 10 }") != nil)
        #expect(try drawing(returning: "{ svg: '<svg><text>x</text></svg>', width: NaN }") == nil)
        #expect(try drawing(returning: "{ svg: '<svg><text>x</text></svg>' }") == nil)
        #expect(try drawing(returning: "{}") == nil)
        #expect(try drawing(returning: "null") == nil)
    }

    /// What becomes of a drawing from a stand-in for Mermaid.
    private func drawing(returning result: String) throws -> SequenceDiagram? {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).js")
        defer { try? FileManager.default.removeItem(at: url) }
        try "globalThis.drawSequenceDiagram = () => (\(result));".write(to: url, atomically: true, encoding: .utf8)
        return SequenceDiagram("sequenceDiagram", renderer: SequenceDiagram.Renderer(scriptURL: url))
    }
}
