import Testing

@Suite("CSVTable cell limit")
struct CSVTableTests {
    @Test func paddingCountsTowardTheLimit() {
        let table = CSVTable(parsing: "a,b,c\n1\n2\n3", delimiter: nil, maxCells: 6)
        #expect(table.rows.map(\.fields) == [["a", "b", "c"], ["1"]])
        #expect(table.rowCount == 4)
    }

    @Test func aWiderRowWouldAlsoPadPreviousRows() {
        let table = CSVTable(parsing: "a\n1\n2,3,4\n5", delimiter: nil, maxCells: 6)
        #expect(table.rows.map(\.fields) == [["a"], ["1"]])
        #expect(table.rowCount == 4)
    }
}
