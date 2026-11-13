//
//  PlainCodeTextView.swift
//  Memor
//
//  Shared code editor (NSTextView-based) plus HTML/CSS editor panes, the split-pane wrapper,
//  and radio-selection toggle used on the Types page and in the Global Code Editor window.
//

import AppKit
import SwiftUI

enum HTMLContentMode {
    case query
    case answer
}

enum FocusedEditor: Hashable {
    case html
    case css
}

private struct QueryTypeEditorPane: View {
    @Binding var activeEditor: FocusedEditor?
    let editor: FocusedEditor
    let title: String
    @Binding var text: String
    let highlightedTokens: Set<String>
    let fieldNames: Set<String>
    let booleanFieldNames: Set<String>
    var isEditable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            PlainCodeTextView(
                text: $text,
                highlightedTokens: highlightedTokens,
                fieldNames: fieldNames,
                booleanFieldNames: booleanFieldNames,
                isEditable: isEditable,
                isFocused: Binding(
                    get: { activeEditor == editor },
                    set: { isFocused in
                        if isFocused {
                            activeEditor = editor
                        } else if activeEditor == editor {
                            activeEditor = nil
                        }
                    }
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PlainCodeTextView: NSViewRepresentable {
    @Binding var text: String
    let highlightedTokens: Set<String>
    let fieldNames: Set<String>
    let booleanFieldNames: Set<String>
    /// False shows the text read-only (still selectable and copyable) — a
    /// type extension's page showing a query type it inherits.
    var isEditable = true
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            highlightedTokens: highlightedTokens,
            fieldNames: fieldNames,
            booleanFieldNames: booleanFieldNames,
            isFocused: $isFocused
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = FocusTrackingTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.disableAutomaticSubstitutions()
        textView.allowsUndo = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 8, height: 8)
        // The base look lives on the view (uniform in a plain-text view);
        // highlighting is a color-only rendering overlay on top of it.
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textColor = .labelColor
        textView.string = text
        textView.isEditable = isEditable
        textView.onFocusChange = { isFocused in
            DispatchQueue.main.async {
                context.coordinator.isFocused = isFocused
            }
        }

        if let textContainer = textView.textContainer {
            textContainer.widthTracksTextView = true
            textContainer.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        }

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.applySyntaxHighlighting()
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
        }

        if textView.string != text {
            textView.string = text
            // External reset (switching query types, Question/Answer, or type detail pages)
            // invalidates undo entries' ranges into the old text.
            textView.undoManager?.removeAllActions()
        }

        context.coordinator.highlightedTokens = highlightedTokens
        context.coordinator.fieldNames = fieldNames
        context.coordinator.booleanFieldNames = booleanFieldNames
        context.coordinator.applySyntaxHighlighting()

        if isFocused, textView.window?.firstResponder !== textView {
            textView.window?.makeFirstResponder(textView)
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        // Nothing can route undo: to this editor's manager once the editor is gone
        // (see undoManager(for:)), but drop its entries anyway so no stored
        // invocation outlives the text storage it targets.
        coordinator.editorUndoManager.removeAllActions()
        (nsView.documentView as? NSTextView)?.delegate = nil
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String
        var highlightedTokens: Set<String>
        var fieldNames: Set<String>
        var booleanFieldNames: Set<String>
        @Binding var isFocused: Bool
        weak var textView: NSTextView?
        /// This editor's own undo stack — handed to AppKit via undoManager(for:).
        let editorUndoManager = UndoManager()

        init(
            text: Binding<String>,
            highlightedTokens: Set<String>,
            fieldNames: Set<String>,
            booleanFieldNames: Set<String>,
            isFocused: Binding<Bool>
        ) {
            _text = text
            self.highlightedTokens = highlightedTokens
            self.fieldNames = fieldNames
            self.booleanFieldNames = booleanFieldNames
            _isFocused = isFocused
        }

        /// Gives the text view its OWN undo manager instead of the window's.
        ///
        /// AppKit registers typing undo with the text view's NSTextStorage as an
        /// UNRETAINED target on `textView.undoManager` — without this method, the
        /// window's manager. The Types page tears these editors down on every
        /// page/type/query-type switch while the main window (and its manager)
        /// lives on, leaving invocations aimed at freed storage; the next
        /// Edit › Undo anywhere in that window would pop one and crash in
        /// objc_msgSend (the 2026-10-02 crash — same mechanism as InstanceTextView).
        /// A per-editor manager dies with the editor.
        func undoManager(for view: NSTextView) -> UndoManager? {
            editorUndoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            text = textView.string
            applySyntaxHighlighting()
            DispatchQueue.main.async {
                self.isFocused = true
            }
        }

        // Highlighting is applied as RENDERING attributes (TextKit 2; temporary
        // attributes under a TextKit 1 fallback), never as text-storage edits.
        // The previous implementation rewrote storage attributes over the whole
        // document on every keystroke, which invalidates the entire TextKit 2
        // layout — the scroll position jumped while typing and invalidated-but-
        // unrendered fragments stayed invisible until scrolled into. Rendering
        // attributes affect drawing only, so this pass can never move the
        // scroll or perturb layout. TextKit clears them for edited portions
        // automatically; textDidChange re-applies the full set.
        func applySyntaxHighlighting() {
            guard let textView else { return }
            let coloredRanges = highlightRanges(in: textView.string)

            if let textLayoutManager = textView.textLayoutManager,
               let contentManager = textLayoutManager.textContentManager {
                textLayoutManager.invalidateRenderingAttributes(for: textLayoutManager.documentRange)
                for (range, color) in coloredRanges {
                    guard let textRange = Self.textRange(for: range, in: contentManager) else { continue }
                    textLayoutManager.setRenderingAttributes([.foregroundColor: color], for: textRange)
                }
            } else if let layoutManager = textView.layoutManager {
                let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
                layoutManager.setTemporaryAttributes([:], forCharacterRange: fullRange)
                for (range, color) in coloredRanges {
                    layoutManager.setTemporaryAttributes([.foregroundColor: color], forCharacterRange: range)
                }
            }
        }

        // Later entries win where ranges overlap (placeholders over tokens),
        // matching the old storage-attribute application order.
        private func highlightRanges(in string: String) -> [(NSRange, NSColor)] {
            var result: [(NSRange, NSColor)] = []
            let nsString = string as NSString

            for highlightedToken in highlightedTokens where !highlightedToken.isEmpty {
                var searchRange = NSRange(location: 0, length: nsString.length)

                while true {
                    let matchRange = nsString.range(of: highlightedToken, options: [], range: searchRange)
                    if matchRange.location == NSNotFound {
                        break
                    }

                    result.append((matchRange, .systemPink))

                    let nextLocation = matchRange.location + matchRange.length
                    searchRange = NSRange(location: nextLocation, length: nsString.length - nextLocation)
                }
            }

            if !fieldNames.isEmpty {
                let placeholderRegex = try? NSRegularExpression(pattern: #"\{\{([^{}]+)\}\}"#)
                let fullStringRange = NSRange(location: 0, length: nsString.length)
                placeholderRegex?.enumerateMatches(in: string, range: fullStringRange) { match, _, _ in
                    guard
                        let match,
                        match.numberOfRanges >= 2,
                        match.range.location != NSNotFound,
                        let range = Range(match.range(at: 1), in: string)
                    else {
                        return
                    }

                    let content = String(string[range])
                    // Plain {{FieldName}} for any field, plus the Boolean-only colon
                    // forms {{BoolField:bit}} and {{BoolField:value_if_true:value_if_false}}
                    // (recognized by the part before the first colon being a boolean field).
                    let isPlaceholder: Bool
                    if fieldNames.contains(content) {
                        isPlaceholder = true
                    } else if let colonIndex = content.firstIndex(of: ":") {
                        isPlaceholder = booleanFieldNames.contains(String(content[..<colonIndex]))
                    } else {
                        isPlaceholder = false
                    }
                    guard isPlaceholder else { return }

                    result.append((match.range, .systemBlue))
                }
            }

            return result
        }

        private static func textRange(for range: NSRange, in contentManager: NSTextContentManager) -> NSTextRange? {
            let documentStart = contentManager.documentRange.location
            guard let start = contentManager.location(documentStart, offsetBy: range.location),
                  let end = contentManager.location(start, offsetBy: range.length) else { return nil }
            return NSTextRange(location: start, end: end)
        }
    }

    final class FocusTrackingTextView: NSTextView {
        var onFocusChange: ((Bool) -> Void)?

        // Tab inserts four spaces in the HTML/CSS code editors. (Instance-field
        // editors are a different class — InstanceTextView — where Tab is
        // reserved for field navigation.) insertText keeps undo and the
        // textDidChange -> highlighting pipeline working normally.
        override func insertTab(_ sender: Any?) {
            insertText("    ", replacementRange: selectedRange())
        }

        override func becomeFirstResponder() -> Bool {
            let didBecomeFirstResponder = super.becomeFirstResponder()
            if didBecomeFirstResponder {
                onFocusChange?(true)
            }
            return didBecomeFirstResponder
        }

        override func resignFirstResponder() -> Bool {
            let didResignFirstResponder = super.resignFirstResponder()
            if didResignFirstResponder {
                onFocusChange?(false)
            }
            return didResignFirstResponder
        }
    }
}

struct RadioSelectionButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                Text(title)
            }
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }
}

struct QueryTypeEditorsSplitView: View {
    @Binding var htmlText: String
    @Binding var cssText: String
    let fieldNames: Set<String>
    let booleanFieldNames: Set<String>
    @Binding var activeEditor: FocusedEditor?
    @Binding var splitRatio: CGFloat
    /// The pane headers; a type extension's page says whose HTML is shown
    /// and that its CSS comes after the parent's.
    var htmlTitle = "HTML"
    var cssTitle = "CSS"
    /// False makes the HTML pane read-only (an inherited query type).
    var isHTMLEditable = true

    @State private var dragStartDividerX: CGFloat?

    private let dividerWidth: CGFloat = 12
    private let minimumPaneWidth: CGFloat = 160

    var body: some View {
        GeometryReader { geometry in
            let availableWidth = geometry.size.width
            let clampedDividerX = clampDividerX(in: availableWidth)
            let leftPaneWidth = clampedDividerX
            let rightPaneWidth = max(
                availableWidth - leftPaneWidth - dividerWidth,
                minimumPaneWidth
            )

            HStack(spacing: 0) {
                QueryTypeEditorPane(
                    activeEditor: $activeEditor,
                    editor: .html,
                    title: htmlTitle,
                    text: $htmlText,
                    highlightedTokens: ["{{#QuestionContent}}", "{{#Tags}}", "{{#InstanceID}}"],
                    fieldNames: fieldNames,
                    booleanFieldNames: booleanFieldNames,
                    isEditable: isHTMLEditable
                )
                    .frame(width: leftPaneWidth)

                Rectangle()
                    .fill(.clear)
                    .frame(width: dividerWidth)
                    .overlay {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.2))
                            .frame(width: 1)
                    }
                    .contentShape(Rectangle())
                    .onHover { isHovering in
                        if isHovering {
                            NSCursor.resizeLeftRight.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStartDividerX == nil {
                                    dragStartDividerX = leftPaneWidth
                                }

                                updateSplitRatio(
                                    for: (dragStartDividerX ?? leftPaneWidth) + value.translation.width,
                                    totalWidth: availableWidth
                                )
                            }
                            .onEnded { _ in
                                dragStartDividerX = nil
                            }
                    )

                QueryTypeEditorPane(
                    activeEditor: $activeEditor,
                    editor: .css,
                    title: cssTitle,
                    text: $cssText,
                    highlightedTokens: [],
                    fieldNames: [],
                    booleanFieldNames: []
                )
                    .frame(width: rightPaneWidth)
            }
        }
    }

    private func clampDividerX(in totalWidth: CGFloat) -> CGFloat {
        let maximumDividerX = max(totalWidth - minimumPaneWidth - dividerWidth, minimumPaneWidth)
        let proposedDividerX = totalWidth * splitRatio
        return min(max(proposedDividerX, minimumPaneWidth), maximumDividerX)
    }

    private func updateSplitRatio(for dividerX: CGFloat, totalWidth: CGFloat) {
        let maximumDividerX = max(totalWidth - minimumPaneWidth - dividerWidth, minimumPaneWidth)
        let clampedDividerX = min(max(dividerX, minimumPaneWidth), maximumDividerX)
        splitRatio = clampedDividerX / totalWidth
    }
}

