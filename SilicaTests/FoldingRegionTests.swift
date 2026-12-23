import Foundation
import Testing

/// The regions of `text` as "header: first–last hidden line, to last line", counting
/// lines from 1.
private func regions(_ text: String, _ language: SyntaxLanguage?) -> [String] {
    let string = text as NSString
    func line(_ offset: Int) -> Int {
        string.substring(to: offset).replacingOccurrences(of: "\r\n", with: "\n").filter { $0 == "\n" || $0 == "\r" }.count + 1
    }
    return find(text, language).map {
        "\(line($0.header)): \(line($0.hidden.location))–\(line(NSMaxRange($0.hidden) - 1)), to \(line($0.last))"
    }
}

private func find(_ text: String, _ language: SyntaxLanguage?) -> [FoldingRegion] {
    let tokens = language?.tokenizer.tokenize(text as NSString) ?? []
    guard let style = language == nil ? .indentation : language?.foldingStyle else { return [] }
    return FoldingRegions.find(in: text as NSString, tokens: tokens, style: style, tabWidth: 4)
}

@Suite("FoldingRegions.find") struct FoldingRegionTests {
    @Test func bracketsFoldTheLinesBetweenThem() {
        #expect(regions("func a() {\n  one\n  two\n}\n", .swift) == ["1: 2–3, to 4"])
    }

    @Test func bracketsWithNoLinesBetweenThemDoNotFold() {
        #expect(regions("a { b }\nc {\n}\n", .swift) == [])
    }

    @Test func blocksNest() {
        #expect(regions("class A {\n  func b() {\n    c\n  }\n}", .swift) == ["1: 2–4, to 5", "2: 3–3, to 4"])
    }

    @Test func elseStartsWhereIfEnds() {
        #expect(regions("if a {\n  b\n} else {\n  c\n}", .swift) == ["1: 2–2, to 3", "3: 4–4, to 5"])
    }

    @Test func aLineHasOneRegionTheLargest() {
        #expect(regions("a(b {\n  c\n}, [\n  d\n])", .swift) == ["1: 2–4, to 5", "3: 4–4, to 5"])
    }

    @Test func bracketsInStringsAndCommentsDoNotCount() {
        #expect(regions("a {\n  \"}\"\n  // }\n  b\n}", .swift) == ["1: 2–4, to 5"])
        #expect(regions("{\n  \"a}\": 1,\n  \"b\": 2\n}", .json) == ["1: 2–3, to 4"])
    }

    @Test func aBracketLeftOpenKeepsTheBlocksAroundIt() {
        #expect(regions("a {\n  b(\n  c\n}\nd {\n  e\n}", .swift) == ["1: 2–3, to 4", "5: 6–6, to 7"])
    }

    @Test func aClosingBracketAloneIsPassedOver() {
        #expect(regions("}\na {\n  ]\n  b\n}", .swift) == ["2: 3–4, to 5"])
    }

    @Test func aCommentFoldsToItsFirstLine() {
        #expect(regions("/* a\n b\n c */\nd", .swift) == ["1: 2–3, to 3"])
        #expect(regions("/* a\n b\n c */ d", .swift) == ["1: 2–2, to 3"])
    }

    @Test func aStringKeepsItsLastLine() {
        #expect(regions("a = \"\"\"\n  b {\n  \"\"\"\nc", .swift) == ["1: 2–2, to 3"])
    }

    @Test func windowsLineEndingsAreHiddenWhole() {
        let text = "a {\r\n  b\r\n}\r\n"
        #expect(find(text, .swift).map(\.hidden) == [NSRange(location: 5, length: 5)])
    }

    @Test func indentedLinesFoldUnderTheOneAbove() {
        #expect(regions("def a():\n  if b:\n    c\n  d\n\n\ndef e():\n  f\n", .python)
            == ["1: 2–4, to 4", "2: 3–3, to 3", "7: 8–8, to 8"])
    }

    @Test func aBlankLineDoesNotEndABlock() {
        #expect(regions("a:\n  b: 1\n\n  c: 2\n", .yaml) == ["1: 2–4, to 4"])
    }

    @Test func aStringAtTheMarginDoesNotEndABlock() {
        #expect(regions("def a():\n  b = \"\"\"\nc\n\"\"\"\n  d\ne", .python) == ["1: 2–5, to 5", "2: 3–3, to 4"])
    }

    @Test func tabsCountAsTheirWidth() {
        #expect(regions("a\n    b\n\tc\n", nil) == ["1: 2–3, to 3"])
    }

    @Test func aFoldCanReachTheEndOfTheText() {
        #expect(find("a:\n  b", .yaml).map(\.hidden) == [NSRange(location: 3, length: 3)])
    }

    @Test func thereIsNothingToFoldInShortTextsAndDiffs() {
        #expect(regions("", .swift) == [])
        #expect(regions("a {", .swift) == [])
        #expect(regions("a {\n", .swift) == [])
        #expect(regions("@@ -1 +1 @@\n a\n", .diff) == [])
    }

    /// Whatever the text, folding relies on whole lines that nest.
    @Test(arguments: SyntaxLanguage.allCases) func regionsNestAndHideWholeLines(_ language: SyntaxLanguage) {
        var random = SeededGenerator(state: 7)
        let pieces = ["{", "}", "(", ")", "[", "]", "/*", "*/", "\"\"\"", "\"", "//", "#", "<!--", "-->", "a", "  ", "\t", "\n", "\n", "\n", "\r\n", "\n  ", "\n    ", ":"]
        for _ in 0..<150 {
            let text = (0..<60).map { _ in pieces.randomElement(using: &random)! }.joined()
            let string = text as NSString
            var around: [FoldingRegion] = []
            var header = -1
            for region in find(text, language) {
                #expect(region.header > header)
                header = region.header
                #expect(region.hidden.length > 0 && NSMaxRange(region.hidden) <= string.length)
                #expect(NSMaxRange(string.lineRange(for: NSRange(location: region.header, length: 0))) == region.hidden.location)
                let end = NSMaxRange(region.hidden)
                #expect(end == string.length || string.lineRange(for: NSRange(location: end, length: 0)).location == end)
                while let outer = around.last, NSMaxRange(outer.hidden) <= region.header { around.removeLast() }
                if let outer = around.last { #expect(end <= NSMaxRange(outer.hidden)) }
                around.append(region)
            }
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

@Suite("FoldingRegion.moved") struct FoldingRegionMoveTests {
    /// "a {\n  b\n}\n" after five characters.
    private let region = FoldingRegion(header: 5, hidden: NSRange(location: 9, length: 4), last: 13)

    @Test func anEditAboveMovesIt() {
        #expect(region.moved(byReplacing: NSRange(location: 1, length: 2), delta: 3)
            == FoldingRegion(header: 8, hidden: NSRange(location: 12, length: 4), last: 16))
    }

    @Test func typingInTheHeaderMovesTheRest() {
        #expect(region.moved(byReplacing: NSRange(location: 6, length: 0), delta: 1)
            == FoldingRegion(header: 5, hidden: NSRange(location: 10, length: 4), last: 14))
    }

    @Test func typingAtTheStartOfTheLastLineLeavesItAlone() {
        #expect(region.moved(byReplacing: NSRange(location: 13, length: 0), delta: 1) == region)
    }
}

@Suite("VisibleLines") struct VisibleLinesTests {
    private let lines = VisibleLines(lineCount: 10, hidden: [3..<5, 7..<8])

    @Test func rowsLeaveHiddenLinesOut() {
        #expect(lines.rowCount == 7)
        #expect((0..<7).map(lines.line(atRow:)) == [1, 2, 5, 6, 8, 9, 10])
    }

    @Test func aHiddenLineIsOnTheRowItIsFoldedUnder() {
        #expect((1...10).map(lines.row(ofLine:)) == [0, 1, 1, 1, 2, 3, 3, 4, 5, 6])
    }
}
