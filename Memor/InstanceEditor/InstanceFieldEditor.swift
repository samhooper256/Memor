//
//  InstanceFieldEditor.swift
//  Memor
//
//  Per-field editor surface inside the instance editor: the styled text view,
//  its focus/routing controller, and the labeled container view.
//

import AppKit
import Combine
import SwiftUI

final class AddInstanceFieldFocusController: ObservableObject {
    private final class WeakTextView {
        weak var value: NSTextView?

        init(_ value: NSTextView) {
            self.value = value
        }
    }

    private var textViewsByFieldID: [Int64: WeakTextView] = [:]
    private(set) var activeFieldID: Int64?
    private(set) var lastFocusedFieldID: Int64?
    private var pendingFocusedFieldID: Int64?
    weak var collectionSearchField: NSTextField?

    func register(_ textView: NSTextView, fieldID: Int64) {
        textViewsByFieldID[fieldID] = WeakTextView(textView)

        if pendingFocusedFieldID == fieldID {
            pendingFocusedFieldID = nil
            focusField(fieldID)
        }
    }

    func setActiveField(_ fieldID: Int64?) {
        activeFieldID = fieldID
        if let fieldID {
            lastFocusedFieldID = fieldID
        }
    }

    func focusField(_ fieldID: Int64?) {
        activeFieldID = fieldID

        guard let fieldID else {
            pendingFocusedFieldID = nil
            return
        }

        guard let textView = textViewsByFieldID[fieldID]?.value else {
            pendingFocusedFieldID = fieldID
            return
        }

        pendingFocusedFieldID = nil
        textView.window?.makeFirstResponder(textView)
    }

    func focusCollectionSearch(placingCaretAtEnd: Bool = false) {
        activeFieldID = nil
        pendingFocusedFieldID = nil
        guard let collectionSearchField else { return }
        collectionSearchField.window?.makeFirstResponder(collectionSearchField)
        if placingCaretAtEnd, let editor = collectionSearchField.currentEditor() {
            let length = (collectionSearchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    /// Ends editing in the hosting window (resigning whatever control is
    /// focused) while the draft state backing that control is still intact.
    /// Call BEFORE emptying or replacing draft arrays that mounted views are
    /// bound to, so the resigning control's end-of-editing flush reads the
    /// still-valid old state. The partner and office card fields all use
    /// id-keyed bindings (safe no-ops once their entry is gone), so this is
    /// belt-and-braces for them — but keep it: it also covers focus-restore
    /// ordering, and any future positionally-bound control would crash
    /// without it.
    func endEditing() {
        let window = textViewsByFieldID.values.compactMap { $0.value?.window }.first
            ?? collectionSearchField?.window
        window?.makeFirstResponder(nil)
    }

    func reset(with fieldIDs: [Int64]) {
        let validIDs = Set(fieldIDs)
        textViewsByFieldID = textViewsByFieldID.filter { validIDs.contains($0.key) && $0.value.value != nil }

        if let activeFieldID, !validIDs.contains(activeFieldID) {
            self.activeFieldID = nil
        }

        if let pendingFocusedFieldID, !validIDs.contains(pendingFocusedFieldID) {
            self.pendingFocusedFieldID = nil
        }

        if let lastFocusedFieldID, !validIDs.contains(lastFocusedFieldID) {
            self.lastFocusedFieldID = nil
        }
    }

    func insertTextAtFocusedField(_ insertedText: String) -> Bool {
        guard let targetFieldID = activeFieldID ?? lastFocusedFieldID,
              let textView = textViewsByFieldID[targetFieldID]?.value else {
            return false
        }

        let selectedRange = textView.selectedRange()
        textView.insertText(insertedText, replacementRange: selectedRange)
        textView.window?.makeFirstResponder(textView)
        setActiveField(targetFieldID)
        return true
    }

    func wrapFocusedSelection(openTag: String, closeTag: String) -> Bool {
        guard let targetFieldID = activeFieldID,
              let textView = textViewsByFieldID[targetFieldID]?.value else {
            return false
        }

        let selectedRange = textView.selectedRange()
        let replacementString: String
        let resultingCaretLocation: Int

        if selectedRange.length == 0 {
            replacementString = openTag + closeTag
            resultingCaretLocation = selectedRange.location + (openTag as NSString).length
        } else {
            let nsString = textView.string as NSString
            let selectedText = nsString.substring(with: selectedRange)
            replacementString = openTag + selectedText + closeTag
            resultingCaretLocation = selectedRange.location
                + (openTag as NSString).length
                + (selectedText as NSString).length
        }

        guard textView.shouldChangeText(in: selectedRange, replacementString: replacementString) else {
            return false
        }

        let replacementAttributes = textView.typingAttributes
        let replacementAttributedString = NSAttributedString(
            string: replacementString,
            attributes: replacementAttributes
        )
        textView.textStorage?.replaceCharacters(in: selectedRange, with: replacementAttributedString)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: resultingCaretLocation, length: 0))
        textView.window?.makeFirstResponder(textView)
        setActiveField(targetFieldID)
        return true
    }

    /// Inserts `text` at the end of the line containing the caret in the focused (or
    /// last-focused) field. If `selectionSubstring` is given, selects its first occurrence
    /// within the inserted text. Returns false if no field is targetable.
    func insertAtEndOfFocusedLine(_ text: String, selecting selectionSubstring: String?) -> Bool {
        guard let targetFieldID = activeFieldID ?? lastFocusedFieldID,
              let textView = textViewsByFieldID[targetFieldID]?.value else {
            return false
        }

        let nsString = textView.string as NSString
        let caret = min(textView.selectedRange().location, nsString.length)
        let searchRange = NSRange(location: caret, length: nsString.length - caret)
        let newlineRange = nsString.range(of: "\n", options: [], range: searchRange)
        let endOfLine = newlineRange.location == NSNotFound ? nsString.length : newlineRange.location
        let insertionRange = NSRange(location: endOfLine, length: 0)

        guard textView.shouldChangeText(in: insertionRange, replacementString: text) else {
            return false
        }

        let attributedText = NSAttributedString(string: text, attributes: textView.typingAttributes)
        textView.textStorage?.replaceCharacters(in: insertionRange, with: attributedText)
        textView.didChangeText()

        if let selectionSubstring {
            let offset = (text as NSString).range(of: selectionSubstring).location
            if offset != NSNotFound {
                textView.setSelectedRange(NSRange(location: endOfLine + offset,
                                                  length: (selectionSubstring as NSString).length))
            } else {
                textView.setSelectedRange(NSRange(location: endOfLine + (text as NSString).length, length: 0))
            }
        } else {
            textView.setSelectedRange(NSRange(location: endOfLine + (text as NSString).length, length: 0))
        }

        textView.window?.makeFirstResponder(textView)
        setActiveField(targetFieldID)
        return true
    }

}

struct InstanceFieldEditor: View {
    private static let minimumEditorHeight: CGFloat = 64

    let fieldName: String
    @Binding var text: String
    let focusController: AddInstanceFieldFocusController
    let fieldID: Int64
    let isSticky: Bool
    let showStickyToggle: Bool
    let isCollapsed: Bool
    let onToggleSticky: () -> Void
    let onToggleCollapsed: () -> Void
    let onSubmit: () -> Void
    let onRequestHyperlink: ((InstanceTextView.CommandAwareTextView) -> Void)?
    let onMoveToNextField: () -> Void
    let onMoveToPreviousField: () -> Void
    var dedupesTrailingLineBreak: Bool = false
    @State private var editorHeight: CGFloat = minimumEditorHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    Text(fieldName)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)

                    if !text.isEmpty {
                        // Content indicator — shown collapsed or expanded.
                        Circle()
                            .fill(.blue)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)

                Spacer(minLength: 0)

                if showStickyToggle {
                    StickyPinButton(isSticky: isSticky, action: onToggleSticky)
                        .padding(.trailing, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The whole bar toggles collapse (the sticky pin's own gesture
            // still wins for clicks on the pin).
            .contentShape(Rectangle())
            .pointerStyle(.link)
            .onTapGesture(perform: onToggleCollapsed)
            .help(isCollapsed ? "Expand field" : "Collapse field")

            if !isCollapsed {
                Divider()

                InstanceTextView(
                    text: $text,
                    focusController: focusController,
                    fieldID: fieldID,
                    onSubmit: onSubmit,
                    onRequestHyperlink: onRequestHyperlink,
                    onContentHeightChange: { contentHeight in
                        editorHeight = max(Self.minimumEditorHeight, contentHeight)
                    },
                    onMoveToNextField: onMoveToNextField,
                    onMoveToPreviousField: onMoveToPreviousField,
                    dedupesTrailingLineBreak: dedupesTrailingLineBreak
                )
                    .frame(
                        maxWidth: .infinity,
                        minHeight: Self.minimumEditorHeight,
                        idealHeight: editorHeight,
                        maxHeight: editorHeight,
                        alignment: .topLeading
                    )
            }
        }
        .background(Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }
}

/// A field's "sticky" pin (Add mode): blue while the field's value carries
/// over to the next new instance.
private struct StickyPinButton: View {
    let isSticky: Bool
    let action: () -> Void

    var body: some View {
        PinToggleButton(
            color: isSticky ? .blue : Color.secondary.opacity(0.4),
            isTilted: true,
            action: action
        )
        .help(isSticky ? "Unstick field (⌘S)" : "Stick field (⌘S)")
    }
}

// Editor cell for a boolean field: a plain checkbox labeled with the field name —
// no bordered container, unlike text fields. The value is stored as the string
// "0"/"1" in the draft. In Add mode the sticky pin sits inline after the checkbox.
struct InstanceBooleanFieldEditor: View {
    let fieldName: String
    @Binding var value: String
    let isSticky: Bool
    let showStickyToggle: Bool
    let onToggleSticky: () -> Void
    private var isOn: Binding<Bool> {
        Binding(
            get: { value == "1" },
            set: { value = $0 ? "1" : "0" }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: isOn) {
                Text(fieldName)
                    .font(.callout)
            }
            .toggleStyle(.checkbox)

            if showStickyToggle {
                StickyPinButton(isSticky: isSticky, action: onToggleSticky)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The built-in Person Sex field: a required Male/Female selector stored as
/// the literal string "Male"/"Female" (an unset draft value reads as "Male",
/// the default).
struct InstanceSexFieldEditor: View {
    let fieldName: String
    @Binding var value: String

    private var selection: Binding<String> {
        Binding(
            get: { value == "Female" ? "Female" : "Male" },
            set: { value = $0 }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(fieldName)
                .font(.callout)

            Picker("", selection: selection) {
                Text("Male").tag("Male")
                Text("Female").tag("Female")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 160)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InstanceTextView: NSViewRepresentable {
    @Binding var text: String
    let focusController: AddInstanceFieldFocusController
    let fieldID: Int64
    let onSubmit: () -> Void
    let onRequestHyperlink: ((CommandAwareTextView) -> Void)?
    let onContentHeightChange: (CGFloat) -> Void
    let onMoveToNextField: () -> Void
    let onMoveToPreviousField: () -> Void
    var dedupesTrailingLineBreak: Bool = false
    // First-responder tracking for AppKit-chromed hosts (solidFocusFieldChrome) —
    // @FocusState can't observe an NSTextView.
    var onFocusChange: ((Bool) -> Void)? = nil
    // The three below are for a one-line host that edits in place (the Manage
    // Offices rename field); the instance editor's fields leave them unset.
    // Return/Enter, with or without Shift, runs this instead of inserting
    // "<br>" or a newline.
    var onReturn: (() -> Void)? = nil
    // Escape runs this instead of the text view's word completion.
    var onCancel: (() -> Void)? = nil
    // Takes keyboard focus, with its text selected, when it joins a window.
    var focusesOnAppear: Bool = false

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            onSubmit: onSubmit,
            onContentHeightChange: onContentHeightChange,
            onMoveToNextField: onMoveToNextField,
            onMoveToPreviousField: onMoveToPreviousField
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = AutoSizingTextScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.borderType = .noBorder
        scrollView.verticalScrollElasticity = .none

        let textView = CommandAwareTextView()
        textView.delegate = context.coordinator
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isRichText = false
        textView.disableAutomaticSubstitutions()
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.string = text
        textView.fieldID = fieldID
        textView.focusController = focusController
        textView.dedupesTrailingLineBreak = dedupesTrailingLineBreak
        textView.commandHandler = { selector in
            context.coordinator.handleCommand(selector)
        }
        textView.onRequestHyperlink = onRequestHyperlink
        textView.onFocusChange = onFocusChange
        textView.onReturn = onReturn
        textView.onCancel = onCancel
        textView.focusesOnAppear = focusesOnAppear

        if let textContainer = textView.textContainer {
            textContainer.widthTracksTextView = true
            textContainer.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        }

        scrollView.documentView = textView
        scrollView.onLayout = { [weak coordinator = context.coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.updateContentHeight(for: textView)
        }
        context.coordinator.textView = textView
        focusController.register(textView, fieldID: fieldID)
        context.coordinator.applySyntaxHighlighting()
        context.coordinator.updateContentHeight(for: textView)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        if textView.string != text {
            textView.string = text
            // External reset (instance load, save-and-clear, type change) invalidates
            // undo entries' ranges into the old text.
            textView.undoManager?.removeAllActions()
            context.coordinator.applySyntaxHighlighting()
            if let layoutManager = textView.layoutManager, let textContainer = textView.textContainer {
                layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: (text as NSString).length), actualCharacterRange: nil)
                layoutManager.ensureLayout(for: textContainer)
            }
            // Force a full redraw of the text view AND its (non-opaque) clip/scroll view.
            // When a reused editor loads shorter content than it previously held (e.g. opening
            // a different instance of the same type), the text view shrinks to fit, but the area
            // it used to occupy now belongs to the transparent clip view, which nothing repaints
            // — leaving the previous instance's glyphs drawn there as a ghost. Those glyphs are
            // not in the text storage (so they're not selectable/editable) and not in the data;
            // marking the whole region dirty clears them.
            textView.needsDisplay = true
            nsView.contentView.needsDisplay = true
            nsView.needsDisplay = true
        }
        (textView as? CommandAwareTextView)?.onRequestHyperlink = onRequestHyperlink
        (textView as? CommandAwareTextView)?.dedupesTrailingLineBreak = dedupesTrailingLineBreak
        (textView as? CommandAwareTextView)?.onFocusChange = onFocusChange
        (textView as? CommandAwareTextView)?.onReturn = onReturn
        (textView as? CommandAwareTextView)?.onCancel = onCancel
        focusController.register(textView, fieldID: fieldID)
        context.coordinator.updateContentHeight(for: textView)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        // Nothing can route undo: to this field's manager once the field is gone
        // (see undoManager(for:)), but drop its entries anyway so no stored
        // invocation outlives the text storage it targets.
        coordinator.fieldUndoManager.removeAllActions()
        (nsView.documentView as? NSTextView)?.delegate = nil
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String
        let onSubmit: () -> Void
        let onContentHeightChange: (CGFloat) -> Void
        let onMoveToNextField: () -> Void
        let onMoveToPreviousField: () -> Void
        weak var textView: NSTextView?
        /// This field's own undo stack — handed to AppKit via undoManager(for:).
        let fieldUndoManager = UndoManager()
        /// Last height reported to SwiftUI; a decrease means the text view is
        /// vacating a strip of the clip view that must be repainted (see
        /// updateContentHeight).
        private var lastContentHeight: CGFloat?
        private let baseFont = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        private let baseColor = NSColor.labelColor
        private static let htmlTagRegex = try! NSRegularExpression(pattern: #"</?[a-zA-Z][^>]*>"#)
        private static let htmlEntityRegex = try! NSRegularExpression(
            pattern: #"&(?:[a-zA-Z][a-zA-Z0-9]*|#[0-9]+|#[xX][0-9a-fA-F]+);"#
        )
        private static let htmlTagColor = NSColor(srgbRed: 0xf9/255.0, green: 0x26/255.0, blue: 0x72/255.0, alpha: 1.0)

        init(
            text: Binding<String>,
            onSubmit: @escaping () -> Void,
            onContentHeightChange: @escaping (CGFloat) -> Void,
            onMoveToNextField: @escaping () -> Void,
            onMoveToPreviousField: @escaping () -> Void
        ) {
            _text = text
            self.onSubmit = onSubmit
            self.onContentHeightChange = onContentHeightChange
            self.onMoveToNextField = onMoveToNextField
            self.onMoveToPreviousField = onMoveToPreviousField
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            text = textView.string
            applySyntaxHighlighting()
            updateContentHeight(for: textView)
        }

        /// Gives the text view its OWN undo manager instead of the window's.
        ///
        /// AppKit registers typing undo (`_undoRedoTextOperation:`) with the text
        /// view's NSTextStorage as an UNRETAINED target, on whatever
        /// `textView.undoManager` returns — without this method, the window's
        /// manager via the responder chain. That manager outlives the field:
        /// SwiftUI tears fields down on an Add-Instance tab switch (`.id(draft.id)`),
        /// a type change, or an instance load that rebuilds the field list, and the
        /// window's manager kept invocations aimed at the freed storage. The next
        /// Edit › Undo in that window popped one and crashed in objc_msgSend
        /// (the 2026-10-02 crash). A per-field manager dies with the field, and
        /// Edit › Undo can only reach it through the live field (NSTextView's
        /// `undoManager` consults this delegate method).
        func undoManager(for view: NSTextView) -> UndoManager? {
            fieldUndoManager
        }

        func applySyntaxHighlighting() {
            guard let textView, let textStorage = textView.textStorage else { return }

            let selectedRanges = textView.selectedRanges
            let fullRange = NSRange(location: 0, length: textStorage.length)
            let defaultAttributes: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: baseColor
            ]

            textStorage.beginEditing()
            textStorage.setAttributes(defaultAttributes, range: fullRange)

            Self.htmlTagRegex.enumerateMatches(in: textStorage.string, range: fullRange) { match, _, _ in
                guard let match else { return }
                textStorage.addAttribute(.foregroundColor, value: Self.htmlTagColor, range: match.range)
            }

            Self.htmlEntityRegex.enumerateMatches(in: textStorage.string, range: fullRange) { match, _, _ in
                guard let match else { return }
                textStorage.addAttribute(.foregroundColor, value: Self.htmlTagColor, range: match.range)
            }

            textStorage.endEditing()
            textView.selectedRanges = selectedRanges
        }

        func updateContentHeight(for textView: NSTextView) {
            guard let textContainer = textView.textContainer,
                  let layoutManager = textView.layoutManager else { return }
            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height
            let contentHeight = ceil(usedHeight + (textView.textContainerInset.height * 2))
            // When the laid-out height SHRINKS (deleting/joining lines, undo,
            // un-soft-wrapping after a width change), the vertically-resizable
            // text view shrinks to fit and the strip it vacates belongs to the
            // transparent clip view, which nothing repaints — the old bottom
            // line lingers there as a ghost (same artifact updateNSView fixes
            // for external text replacement). The 64pt minimum field height
            // keeps that strip on-screen for short content, and SwiftUI never
            // relayouts below the floor, so invalidate synchronously here —
            // this method is the choke point every shrink path already calls
            // (textDidChange, the scroll view's layout hook, updateNSView).
            if let lastContentHeight, contentHeight < lastContentHeight {
                textView.needsDisplay = true
                if let scrollView = textView.enclosingScrollView {
                    scrollView.contentView.needsDisplay = true
                    scrollView.needsDisplay = true
                }
            }
            lastContentHeight = contentHeight
            DispatchQueue.main.async { [onContentHeightChange] in
                onContentHeightChange(contentHeight)
            }
        }

        func handleCommand(_ selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertLineBreak(_:))
                || selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
                || selector == #selector(NSResponder.insertParagraphSeparator(_:)) {
                onSubmit()
                return true
            }

            if selector == #selector(NSResponder.insertTab(_:)) {
                onMoveToNextField()
                return true
            }

            if selector == #selector(NSResponder.insertBacktab(_:)) {
                onMoveToPreviousField()
                return true
            }

            return false
        }
    }

    final class CommandAwareTextView: NSTextView {
        weak var focusController: AddInstanceFieldFocusController?
        var fieldID: Int64?
        var commandHandler: ((Selector) -> Bool)?
        var onRequestHyperlink: ((CommandAwareTextView) -> Void)?
        var onFocusChange: ((Bool) -> Void)?
        // When true, pressing Enter at the end of a line that already ends with
        // "<br>" inserts only a newline instead of another "<br>" + newline.
        var dedupesTrailingLineBreak = false
        // One-line hosts (see InstanceTextView): Return/Enter and Escape.
        var onReturn: (() -> Void)?
        var onCancel: (() -> Void)?
        var focusesOnAppear = false
        private var didTakeInitialFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard focusesOnAppear, !didTakeInitialFocus, window != nil else { return }
            didTakeInitialFocus = true
            // Deferred a turn: the view joins its window in the middle of a
            // SwiftUI update, and taking focus reports through onFocusChange,
            // which writes the host's state.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
                self.selectAll(nil)
            }
        }

        private struct PendingEntityRevert {
            let entityRange: NSRange
            let originalString: String
        }
        private var pendingRevert: PendingEntityRevert?

        override func becomeFirstResponder() -> Bool {
            let didBecomeFirstResponder = super.becomeFirstResponder()
            if didBecomeFirstResponder, let fieldID {
                focusController?.setActiveField(fieldID)
            }
            if didBecomeFirstResponder {
                onFocusChange?(true)
            }
            return didBecomeFirstResponder
        }

        override func resignFirstResponder() -> Bool {
            pendingRevert = nil
            let didResignFirstResponder = super.resignFirstResponder()
            if didResignFirstResponder, focusController?.activeFieldID == fieldID {
                focusController?.setActiveField(nil)
            }
            if didResignFirstResponder {
                onFocusChange?(false)
            }
            return didResignFirstResponder
        }

        override func setSelectedRanges(
            _ ranges: [NSValue],
            affinity: NSSelectionAffinity,
            stillSelecting: Bool
        ) {
            pendingRevert = nil
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        }

        // True when there is no selection, the caret is at the end of its line
        // (end of text or immediately before a newline), and the line text up to the
        // caret ends with "<br>".
        private func caretAtEndOfLineEndingWithBr() -> Bool {
            guard selectedRange().length == 0 else { return false }
            let caret = selectedRange().location
            let nsString = string as NSString
            guard caret <= nsString.length else { return false }
            if caret < nsString.length {
                let nextChar = nsString.substring(with: NSRange(location: caret, length: 1))
                guard nextChar == "\n" else { return false }
            }
            let lineBreak = nsString.range(
                of: "\n",
                options: .backwards,
                range: NSRange(location: 0, length: caret)
            )
            let lineStart = lineBreak.location == NSNotFound ? 0 : lineBreak.location + lineBreak.length
            let lineText = nsString.substring(with: NSRange(location: lineStart, length: caret - lineStart))
            return lineText.hasSuffix("<br>")
        }

        private func previousCharacter() -> String? {
            guard let storage = textStorage else { return nil }
            let caret = selectedRange().location
            guard caret > 0, caret <= storage.length else { return nil }
            let nsString = storage.string as NSString
            let range = NSRange(location: caret - 1, length: 1)
            guard range.location + range.length <= nsString.length else { return nil }
            return nsString.substring(with: range)
        }

        override func insertText(_ string: Any, replacementRange: NSRange) {
            let s = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
            if EditorSettings.shared.autoReplaceHTMLEntities,
               (s == "<" || s == ">"),
               selectedRange().length == 0,
               let storage = textStorage,
               let prev = previousCharacter(),
               prev == s {
                let entity = (s == "<") ? "&lt;" : "&gt;"
                let original = (s == "<") ? "<<" : ">>"
                let priorRange = NSRange(location: selectedRange().location - 1, length: 1)
                let entityNSLength = (entity as NSString).length
                if shouldChangeText(in: priorRange, replacementString: entity) {
                    let attributed = NSAttributedString(string: entity, attributes: typingAttributes)
                    storage.replaceCharacters(in: priorRange, with: attributed)
                    didChangeText()
                    let caretLocation = priorRange.location + entityNSLength
                    setSelectedRange(NSRange(location: caretLocation, length: 0))
                    pendingRevert = PendingEntityRevert(
                        entityRange: NSRange(location: priorRange.location, length: entityNSLength),
                        originalString: original
                    )
                    return
                }
            }
            pendingRevert = nil
            super.insertText(string, replacementRange: replacementRange)
        }

        override func deleteBackward(_ sender: Any?) {
            if let pending = pendingRevert,
               selectedRange() == NSRange(
                   location: pending.entityRange.location + pending.entityRange.length,
                   length: 0
               ),
               let storage = textStorage,
               shouldChangeText(in: pending.entityRange, replacementString: pending.originalString) {
                let attributed = NSAttributedString(
                    string: pending.originalString,
                    attributes: typingAttributes
                )
                storage.replaceCharacters(in: pending.entityRange, with: attributed)
                didChangeText()
                let caretLocation = pending.entityRange.location
                    + (pending.originalString as NSString).length
                pendingRevert = nil
                setSelectedRange(NSRange(location: caretLocation, length: 0))
                return
            }
            pendingRevert = nil
            super.deleteBackward(sender)
        }

        override func doCommand(by selector: Selector) {
            // Escape reaches a text view as complete: (its built-in word
            // completion), not cancelOperation:.
            if let onCancel,
               selector == #selector(NSTextView.complete(_:)) || selector == #selector(NSResponder.cancelOperation(_:)) {
                onCancel()
                return
            }

            if commandHandler?(selector) == true {
                return
            }

            super.doCommand(by: selector)
        }

        override func keyDown(with event: NSEvent) {
            let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifierFlags == [.command], event.charactersIgnoringModifiers?.lowercased() == "k" {
                onRequestHyperlink?(self)
                return
            }

            // Return key (36) and numpad Enter (76)
            let isReturnKey = event.keyCode == 36 || event.keyCode == 76
            // A one-line host takes Return itself (Shift or not; Enter carries
            // the numeric-pad flag). Not while an input method is composing —
            // that Return confirms the composition.
            if isReturnKey, let onReturn, !hasMarkedText(),
               modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                onReturn()
                return
            }
            if isReturnKey {
                if modifierFlags == [] {
                    // Plain Return: insert <br> then a newline. If the caret already
                    // sits at the end of a line ending in "<br>", skip the extra "<br>"
                    // so the line isn't terminated by two of them.
                    if dedupesTrailingLineBreak, caretAtEndOfLineEndingWithBr() {
                        insertText("\n", replacementRange: selectedRange())
                    } else {
                        insertText("<br>\n", replacementRange: selectedRange())
                    }
                    return
                } else if modifierFlags == [.shift] {
                    // Shift+Return: insert a plain newline
                    insertText("\n", replacementRange: selectedRange())
                    return
                }
            }

            super.keyDown(with: event)
        }

        override func paste(_ sender: Any?) {
            guard let pastedString = NSPasteboard.general.string(forType: .string),
                  pastedString.hasPrefix("https://") else {
                super.paste(sender)
                return
            }

            let linkText = pastedString.removingPercentEncoding ?? pastedString
            let linkedString = #"<a href="\#(pastedString)">\#(linkText)</a>"#
            let selectedRange = selectedRange()
            guard shouldChangeText(in: selectedRange, replacementString: linkedString) else {
                return
            }

            let replacementAttributedString = NSAttributedString(
                string: linkedString,
                attributes: typingAttributes
            )
            textStorage?.replaceCharacters(in: selectedRange, with: replacementAttributedString)
            didChangeText()
            let caretLocation = selectedRange.location + (linkedString as NSString).length
            setSelectedRange(NSRange(location: caretLocation, length: 0))
        }
    }

    final class AutoSizingTextScrollView: NSScrollView {
        var onLayout: (() -> Void)?

        override func layout() {
            super.layout()
            onLayout?()
        }
    }
}
