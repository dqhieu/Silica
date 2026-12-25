import Foundation
import Testing

struct CalloutTests {
    @Test(arguments: [
        ("[!NOTE]", .note, nil, "Note", ""),
        ("[!note]", .note, nil, "Note", ""),
        ("[!TIP] ", .tip, nil, "Tip", ""),
        ("[!IMPORTANT] Read this", .important, nil, "Important", "Read this"),
        ("[!NOTE]+ Custom Title!", .note, .open, "Note", "Custom Title!"),
        ("[!warning]- Folded", .warning, .closed, "Warning", "Folded"),
        ("[!caution]-", .caution, .closed, "Caution", ""),
        ("[!note] - a dash", .note, nil, "Note", "- a dash"),
        ("[!quote|wide] Someone", .quote, nil, "Quote", "Someone"),
        ("[!faq]", .question, nil, "FAQ", ""),
        ("[!tldr]", .abstract, nil, "TL;DR", ""),
        ("[!my-type]", .note, nil, "My type", ""),
        ("[!bug] In [brackets]", .bug, nil, "Bug", "In [brackets]"),
    ] as [(String, Callout.Kind, Callout.Folding?, String, String)])
    func readsTheMarker(line: String, kind: Callout.Kind, folding: Callout.Folding?, defaultTitle: String, title: String) throws {
        let (callout, rest) = try #require(Callout.parse(line))
        #expect(callout.kind == kind)
        #expect(callout.folding == folding)
        #expect(callout.defaultTitle == defaultTitle)
        #expect(rest == title)
    }

    @Test(arguments: ["", "Note", "[NOTE]", "[!NOTE", "[!]", "[! ]", "See [!NOTE]", "![note]", "[![image]"])
    func leavesOtherQuotesAlone(line: String) {
        #expect(Callout.parse(line) == nil)
    }
}
