import AppKit

/// Extra carets: Add Caret Above and Below (⌥⌘↑, ⌥⌘↓) put a caret on the line above
/// the top caret or below the bottom one, at the column the first caret was in (or the
/// line's end, if it's shorter). Typing, pasting, Return, Tab and Delete then edit at
/// every caret in one undoable step, and the arrow keys move them all.
///
/// The text view's own selection is the first caret; the others are kept here and
/// drawn with insertion indicators of their own. Anything else that moves the selection
/// (a click, Find, Select All) or edits the text goes back to the one caret, as does
/// Escape.
extension EditorTextView {
    /// What the carets need between edits; kept on the view (see `caretState`).
    final class CaretState {
        /// The carets besides the selection, as offsets in the text.
        var extras: [Int] = []
        /// The column new carets go to: the first caret's, so they line up even past
        /// shorter lines.
        var column = 0
        /// Set while the carets themselves move the selection or edit the text, which
        /// otherwise drop them.
        var isUpdating = false
        var indicators: [NSTextInsertionIndicator] = []
    }

    /// Whether there's more than one caret.
    var hasExtraCarets: Bool { !caretState.extras.isEmpty }

    /// Every caret, the selection's included, in order.
    var caretLocations: [Int] {
        Array(Set(caretState.extras + [selectedRange().location])).sorted()
    }

    // MARK: Adding and removing carets

    @objc func addCaretAbove(_ sender: Any?) {
        addCaret(below: false)
    }

    @objc func addCaretBelow(_ sender: Any?) {
        addCaret(below: true)
    }

    private func addCaret(below: Bool) {
        let text = string as NSString
        if !hasExtraCarets {
            let location = selectedRange().location
            caretState.column = visualColumn(at: location)
            if selectedRange().length > 0 { setCarets(primary: location, extras: []) }
        }
        let carets = caretLocations
        let edge = below ? carets.last! : carets.first!
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: edge, length: 0))

        let lineStart: Int
        if below {
            // The last line, unless the text ends in a break: then the empty line after it.
            guard end > contentsEnd else { return NSSound.beep() }
            lineStart = end
        } else {
            guard start > 0 else { return NSSound.beep() }
            lineStart = text.lineRange(for: NSRange(location: start - 1, length: 0)).location
        }
        let caret = location(ofColumn: caretState.column, inLineStartingAt: lineStart)
        setCarets(primary: selectedRange().location, extras: caretState.extras + [caret])
        scrollRangeToVisible(NSRange(location: caret, length: 0))
    }

    /// Back to the one caret, the selection.
    func removeExtraCarets() {
        guard hasExtraCarets else { return }
        caretState.extras = []
        updateCaretIndicators()
    }

    override func cancelOperation(_ sender: Any?) {
        if hasExtraCarets {
            removeExtraCarets()
        } else {
            super.cancelOperation(sender)
        }
    }

    // MARK: Editing at every caret

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let selection = selectedRange()
        guard hasExtraCarets, !hasMarkedText(),
              replacementRange.location == NSNotFound || replacementRange == selection else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let insertion = (insertString as? NSAttributedString)?.string ?? (insertString as? String) ?? ""
        editAtCarets(actionName: "Typing") { _, caret in (NSRange(location: caret, length: 0), insertion) }
    }

    /// Pastes at every caret. Text with a line for each caret, as copied from as many
    /// carets in another editor, is shared out a line to each.
    override func paste(_ sender: Any?) {
        guard hasExtraCarets, let pasted = NSPasteboard.general.string(forType: .string) else {
            super.paste(sender)
            return
        }
        var lines = pasted.components(separatedBy: .newlines)
        // `components` splits "\r\n" in two.
        if pasted.contains("\r\n") { lines = pasted.components(separatedBy: "\r\n") }
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        let carets = caretLocations
        let sharesOut = lines.count == carets.count && carets.count > 1
        editAtCarets(actionName: "Paste") { index, caret in
            (NSRange(location: caret, length: 0), sharesOut ? lines[index] : pasted)
        }
    }

    /// Return at every caret, keeping each line's indentation.
    func insertNewlineAtCarets() {
        let text = string as NSString
        editAtCarets(actionName: "Typing") { [lineEnding] _, caret in
            let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
            var indentEnd = lineStart
            while indentEnd < caret, [0x20, 0x09].contains(text.character(at: indentEnd)) { indentEnd += 1 }
            let indent = text.substring(with: NSRange(location: lineStart, length: indentEnd - lineStart))
            return (NSRange(location: caret, length: 0), lineEnding + indent)
        }
    }

    /// Tab at every caret: a tab, or spaces to the next indent stop.
    func insertTabAtCarets() {
        let indentation = indentation
        editAtCarets(actionName: "Typing") { _, caret in
            let insertion = indentation.usesTabs
                ? "\t"
                : String(repeating: " ", count: indentation.width - visualColumn(at: caret) % indentation.width)
            return (NSRange(location: caret, length: 0), insertion)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        guard hasExtraCarets else { return super.deleteBackward(sender) }
        let text = string as NSString
        editAtCarets(actionName: "Delete") { _, caret in
            caret > 0 ? (text.rangeOfComposedCharacterSequence(at: caret - 1), "") : nil
        }
    }

    override func deleteForward(_ sender: Any?) {
        guard hasExtraCarets else { return super.deleteForward(sender) }
        let text = string as NSString
        editAtCarets(actionName: "Delete") { _, caret in
            caret < text.length ? (text.rangeOfComposedCharacterSequence(at: caret), "") : nil
        }
    }

    /// Makes one change at each caret (`edit` gets the caret's index and offset, and
    /// returns what to replace, or `nil` to leave it) in one undoable step. Each caret
    /// ends up after what was put in at it.
    private func editAtCarets(actionName: String, _ edit: (Int, Int) -> (range: NSRange, insert: String)?) {
        let carets = caretLocations
        let primary = selectedRange().location
        var edits: [(range: NSRange, insert: String, caret: Int)] = []
        for (index, caret) in carets.enumerated() {
            guard let change = edit(index, caret) else { continue }
            // Carets next to each other can reach for the same text: it changes once.
            if let last = edits.last, change.range.location < NSMaxRange(last.range) { continue }
            edits.append((change.range, change.insert, caret))
        }
        guard !edits.isEmpty,
              shouldChangeText(inRanges: edits.map { NSValue(range: $0.range) }, replacementStrings: edits.map(\.insert))
        else { return }

        let before = (primary: primary, extras: caretState.extras)
        // Run last when undoing, so the carets come back after the text does.
        registerCaretUndo(setting: before, thenRegistering: nil)
        breakUndoCoalescing()

        caretState.isUpdating = true
        textStorage?.beginEditing()
        for change in edits.reversed() {
            replaceCharacters(in: change.range, with: change.insert)
        }
        textStorage?.endEditing()
        didChangeText()
        caretState.isUpdating = false

        // Where each caret went: after its own insertion, moved by the changes before it.
        func moved(_ caret: Int) -> Int {
            var shift = 0
            for change in edits {
                let length = (change.insert as NSString).length
                if change.caret == caret || NSLocationInRange(caret, change.range) {
                    return change.range.location + shift + length
                }
                guard NSMaxRange(change.range) <= caret else { break }
                shift += length - change.range.length
            }
            return caret + shift
        }
        let after = (primary: moved(primary), extras: caretState.extras.map(moved))
        setCarets(primary: after.primary, extras: after.extras)
        // Run last when redoing.
        registerCaretUndo(setting: nil, thenRegistering: after)
        undoManager?.setActionName(actionName)
        scrollRangeToVisible(NSRange(location: after.primary, length: 0))
    }

    /// Registers an undo step that puts the carets at `setting`, if given, and registers
    /// the opposite step: one that puts them at `thenRegistering`. A step on each side of
    /// the text change, each setting the carets on its own way through, puts them where
    /// they were both when undoing and when redoing.
    private func registerCaretUndo(setting: (primary: Int, extras: [Int])?, thenRegistering next: (primary: Int, extras: [Int])?) {
        undoManager?.registerUndo(withTarget: self) { view in
            view.registerCaretUndo(setting: next, thenRegistering: setting)
            guard let setting else { return }
            // Once the undo is through: the text view selects what it changed after the
            // step's other actions have run.
            DispatchQueue.main.async {
                let length = (view.string as NSString).length
                view.setCarets(primary: min(setting.primary, length), extras: setting.extras.filter { $0 <= length })
            }
        }
    }

    // MARK: Moving every caret

    override func moveLeft(_ sender: Any?) {
        moveCarets(sender, super.moveLeft) { text, caret in
            caret > 0 ? text.rangeOfComposedCharacterSequence(at: caret - 1).location : 0
        }
    }

    override func moveRight(_ sender: Any?) {
        moveCarets(sender, super.moveRight) { text, caret in
            caret < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: caret)) : caret
        }
    }

    override func moveUp(_ sender: Any?) {
        moveCarets(sender, super.moveUp) { [unowned self] text, caret in
            let line = text.lineRange(for: NSRange(location: caret, length: 0))
            guard line.location > 0 else { return 0 }
            let above = text.lineRange(for: NSRange(location: line.location - 1, length: 0)).location
            return location(ofColumn: visualColumn(at: caret), inLineStartingAt: above)
        }
    }

    override func moveDown(_ sender: Any?) {
        moveCarets(sender, super.moveDown) { [unowned self] text, caret in
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
            guard end > contentsEnd else { return text.length }
            return location(ofColumn: visualColumn(at: caret), inLineStartingAt: end)
        }
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        moveCarets(sender, super.moveToBeginningOfLine) { text, caret in
            text.lineRange(for: NSRange(location: caret, length: 0)).location
        }
    }

    override func moveToLeftEndOfLine(_ sender: Any?) {
        moveCarets(sender, super.moveToLeftEndOfLine) { text, caret in
            text.lineRange(for: NSRange(location: caret, length: 0)).location
        }
    }

    override func moveToEndOfLine(_ sender: Any?) {
        moveCarets(sender, super.moveToEndOfLine, to: Self.lineContentsEnd)
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        moveCarets(sender, super.moveToRightEndOfLine, to: Self.lineContentsEnd)
    }

    private static func lineContentsEnd(_ text: NSString, _ caret: Int) -> Int {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        return contentsEnd
    }

    /// Moves every caret with `destination`, or with the text view's own move when
    /// there's only the one. (With extra carets the selection is always a caret: any
    /// other selection drops them.)
    private func moveCarets(_ sender: Any?, _ single: (Any?) -> Void, to destination: (NSString, Int) -> Int) {
        guard hasExtraCarets else { return single(sender) }
        let text = string as NSString
        let primary = destination(text, selectedRange().location)
        setCarets(primary: primary, extras: caretState.extras.map { destination(text, $0) })
        scrollRangeToVisible(NSRange(location: primary, length: 0))
    }

    // MARK: Selection

    /// Puts the selection at `primary` and the other carets at `extras`.
    private func setCarets(primary: Int, extras: [Int]) {
        caretState.isUpdating = true
        setSelectedRange(NSRange(location: primary, length: 0))
        caretState.isUpdating = false
        caretState.extras = Array(Set(extras).subtracting([primary])).sorted()
        updateCaretIndicators()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !caretState.isUpdating { removeExtraCarets() }
    }

    /// Whether the change is one the carets make; any other drops them.
    func caretsDidSeeTextChange() {
        if !caretState.isUpdating { removeExtraCarets() }
    }

    // MARK: Drawing

    /// Puts an insertion indicator at each extra caret, blinking with the selection's.
    func updateCaretIndicators() {
        let state = caretState
        let rects = state.extras.compactMap(caretRect(at:))
        while state.indicators.count > rects.count {
            state.indicators.removeLast().removeFromSuperview()
        }
        while state.indicators.count < rects.count {
            let indicator = NSTextInsertionIndicator(frame: .zero)
            addSubview(indicator)
            state.indicators.append(indicator)
        }
        let isActive = window?.firstResponder === self && window?.isKeyWindow == true
        for (indicator, rect) in zip(state.indicators, rects) {
            indicator.frame = rect
            indicator.color = insertionPointColor
            indicator.displayMode = isActive ? .automatic : .hidden
        }
    }

    /// Where the caret at `offset` is drawn, in this view's coordinates.
    private func caretRect(at offset: Int) -> NSRect? {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset),
              let range = NSTextRange(location: location, end: location) else { return nil }
        layoutManager.ensureLayout(for: range)
        var frame: CGRect?
        layoutManager.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, segment, _, _ in
            frame = segment
            return false
        }
        guard let frame else { return nil }
        let origin = textContainerOrigin
        return NSRect(x: (frame.minX + origin.x).rounded(.down), y: frame.minY + origin.y, width: 1, height: frame.height)
    }

    // MARK: Helpers

    /// The offset `column` columns (tabs expanded) into the line starting at
    /// `lineStart`, or the line's end if it's shorter.
    func location(ofColumn column: Int, inLineStartingAt lineStart: Int) -> Int {
        let text = string as NSString
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
        var current = 0
        var index = start
        while index < contentsEnd, current < column {
            current += text.character(at: index) == 0x09 ? Self.tabWidth - current % Self.tabWidth : 1
            index = NSMaxRange(text.rangeOfComposedCharacterSequence(at: index))
        }
        return index
    }
}
