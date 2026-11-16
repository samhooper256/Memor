//
//  PriorityPopup.swift
//  Memor
//
//  The 1–10 list every PriorityMenu badge drops down. It replaced an NSMenu,
//  whose ↑/↓ stop at the ends: a never-key child panel (the badge's window
//  keeps key status — the borderless Add/Edit Point panel closes itself when
//  it loses it, which is what the NSMenu had been chosen for) driven by a
//  local key monitor while it shows. It opens with the current value
//  highlighted; ↑/↓ move with wraparound (highest first, so ↑ raises), Return
//  picks the highlight, a digit picks outright (1–9 that priority, 0 → 10),
//  Escape closes, hovering highlights, a click picks, and any click
//  elsewhere, the host window resigning key / resizing / closing, or the app
//  deactivating closes it. A window's own Escape monitor sees the key before
//  this controller's does, so such monitors call `dismissIfPresented()` first
//  (the editor's handleEscape, the Add/Edit Point panel's onEscape) — as with
//  SearchAutocompleteController.dismissActivePopup(). Study mode's Set
//  Instance Priority (⌘/) shows the same list centered over the study view
//  (`present(centeredOver:)`); Study's key monitor stands down while it
//  shows, closing it on Escape and ⌘/ itself and passing every other key on,
//  so the rating digits reach this monitor as priorities.
//

import AppKit
import Combine
import SwiftUI

final class PriorityPopupController: NSObject {
    static let shared = PriorityPopupController()

    private var panel: PriorityPopupPanel?
    private var state: PriorityPopupState?
    private weak var anchorView: NSView?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private weak var observedWindow: NSWindow?
    /// A click on the badge reaches the mouse monitor first, which closes the
    /// popup; the badge's mouseDown then asks `didJustDismiss(from:)` so the
    /// click toggles instead of reopening.
    private weak var lastDismissedAnchor: NSView?
    private var lastDismissedAt = Date.distantPast

    private static let observedWindowNotifications: [Notification.Name] = [
        NSWindow.didResignKeyNotification,
        NSWindow.willCloseNotification,
        NSWindow.didResizeNotification,
    ]

    var isPresented: Bool { panel?.isVisible == true }

    /// Closes a showing popup. True when there was one.
    @discardableResult
    func dismissIfPresented() -> Bool {
        guard isPresented else { return false }
        dismiss()
        return true
    }

    func didJustDismiss(from anchor: NSView) -> Bool {
        lastDismissedAnchor === anchor && Date().timeIntervalSince(lastDismissedAt) < 0.3
    }

    /// Closes the popup if `view` presented it — the Study key handler's view
    /// as it leaves its window (Study exited by a key or menu command while
    /// the list was up; a click would have closed it already). True when it did.
    @discardableResult
    func dismissIfPresented(anchoredTo view: NSView) -> Bool {
        guard isPresented, anchorView === view else { return false }
        dismiss()
        return true
    }

    /// Drops the list down from `anchor` (a badge). Asked again while showing
    /// for the same badge — ⌘/ a second time — it closes instead.
    func present(from anchor: NSView, currentPriority: Int, onSelect: @escaping (Int) -> Void) {
        present(anchoredTo: anchor, title: nil, currentPriority: currentPriority, onSelect: onSelect) { anchorRect, size, visibleFrame in
            // Below the badge's bottom-left corner, like a menu button; above
            // the badge when that would leave the screen.
            var frame = NSRect(x: anchorRect.minX, y: anchorRect.minY - size.height, width: size.width, height: size.height)
            if frame.minY < visibleFrame.minY {
                frame.origin.y = anchorRect.maxY
            }
            if frame.maxX > visibleFrame.maxX {
                frame.origin.x = max(visibleFrame.minX, visibleFrame.maxX - frame.width)
            }
            return frame
        }
    }

    /// Shows the list centered over `view` — Study mode's Set Instance
    /// Priority, over the whole study view. The same toggle rule as
    /// `present(from:)`: asked again for the same view, it closes.
    func present(centeredOver view: NSView, currentPriority: Int, onSelect: @escaping (Int) -> Void) {
        present(anchoredTo: view, title: nil, currentPriority: currentPriority, onSelect: onSelect, placement: Self.centeredPlacement)
    }

    /// Shows the list for a SELECTION rather than a badge — the rows selected
    /// in a list (instances, queries, map points…), via PriorityPickerPresenter.
    /// `title` heads the list, saying what the choice applies to; a nil
    /// `currentPriority` (the selection's priorities differ) checks and
    /// highlights nothing. With a `screenPoint` — the pointer, for a
    /// context-menu item — the list's top-left corner goes there, like the
    /// submenu it stands in for; without one it is centered over `anchor`
    /// (the Open Priority Menu shortcut) and, asked again while showing, it
    /// closes like the badge's.
    func present(
        forSelectionOver anchor: NSView,
        title: String,
        currentPriority: Int?,
        atScreenPoint screenPoint: NSPoint?,
        onSelect: @escaping (Int) -> Void
    ) {
        guard let screenPoint else {
            present(anchoredTo: anchor, title: title, currentPriority: currentPriority, onSelect: onSelect, placement: Self.centeredPlacement)
            return
        }
        present(
            anchoredTo: anchor, title: title, currentPriority: currentPriority,
            togglesWhenShowing: false, onSelect: onSelect
        ) { _, size, visibleFrame in
            var frame = NSRect(x: screenPoint.x, y: screenPoint.y - size.height, width: size.width, height: size.height)
            frame.origin.x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - frame.height)
            return frame
        }
    }

    /// Centered over the anchor, kept on screen.
    private static func centeredPlacement(_ viewRect: NSRect, _ size: NSSize, _ visibleFrame: NSRect) -> NSRect {
        var frame = NSRect(
            x: viewRect.midX - size.width / 2, y: viewRect.midY - size.height / 2,
            width: size.width, height: size.height
        )
        frame.origin.x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - frame.height)
        return frame
    }

    /// The shared presenter: `placement` turns the anchor's screen rect, the
    /// list's size and the screen's visible frame into the panel's frame.
    /// `togglesWhenShowing`: a request for the anchor whose list is already
    /// up closes it instead (a badge clicked or ⌘/ pressed a second time).
    private func present(
        anchoredTo anchor: NSView,
        title: String?,
        currentPriority: Int?,
        togglesWhenShowing: Bool = true,
        onSelect: @escaping (Int) -> Void,
        placement: (_ anchorRect: NSRect, _ size: NSSize, _ visibleFrame: NSRect) -> NSRect
    ) {
        guard let window = anchor.window else { return }
        if togglesWhenShowing, isPresented, anchorView === anchor {
            dismiss()
            return
        }
        dismiss()

        let state = PriorityPopupState(currentPriority: currentPriority, title: title)
        state.onChoose = { [weak self] value in
            onSelect(value)
            self?.dismiss()
        }
        self.state = state
        anchorView = anchor

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let hostingView = FirstMouseHostingView(rootView: PriorityPopupView(state: state))
        panel.contentView = hostingView
        let size = hostingView.fittingSize
        panel.setContentSize(size)

        let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        // No screen (unlikely) = no edge to keep clear of.
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        panel.setFrame(placement(anchorRect, size, visibleFrame), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        installMonitors(for: window)
    }

    func dismiss() {
        guard state != nil || isPresented else { return }
        if let anchorView {
            lastDismissedAnchor = anchorView
            lastDismissedAt = Date()
        }
        state = nil
        anchorView = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        removeMonitors()
    }

    private func makePanel() -> PriorityPopupPanel {
        let panel = PriorityPopupPanel(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        return panel
    }

    // MARK: - Keys and dismissal triggers

    private func installMonitors(for window: NSWindow) {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let state = self.state, event.window === self.observedWindow else { return event }
                // Plain keys only — a ⌘/⌃/⌥ chord is someone else's shortcut
                // (⌘/ itself comes back through the badge's openRequest and
                // toggles the popup closed).
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    .subtracting([.numericPad, .function])
                guard flags.isEmpty else { return event }
                switch event.keyCode {
                case 126: // ↑: toward the top of the list, a higher priority
                    state.moveHighlight(by: -1)
                    return nil
                case 125: // ↓
                    state.moveHighlight(by: 1)
                    return nil
                case 36, 76: // Return, keypad Enter
                    state.chooseHighlighted()
                    return nil
                case 53: // Escape
                    self.dismiss()
                    return nil
                default:
                    // A digit picks outright: 1–9 that priority, 0 priority 10
                    // (main row or keypad — matched by character, not key code,
                    // so any keyboard layout's digit row works).
                    if let value = Self.priority(forDigitKey: event), state.values.contains(value) {
                        state.choose(value)
                        return nil
                    }
                    return event
                }
            }
        }
        if mouseMonitor == nil {
            // Any click outside the popup — the badge included — closes it.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self else { return event }
                if event.window !== self.panel {
                    self.dismiss()
                }
                return event
            }
        }
        if observedWindow !== window {
            if let observedWindow {
                for name in Self.observedWindowNotifications {
                    NotificationCenter.default.removeObserver(self, name: name, object: observedWindow)
                }
            }
            observedWindow = window
            for name in Self.observedWindowNotifications {
                NotificationCenter.default.addObserver(self, selector: #selector(hostChanged(_:)), name: name, object: window)
            }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostChanged(_:)), name: NSApplication.didResignActiveNotification, object: nil
        )
    }

    /// The priority an unmodified digit key picks: 1–9 themselves, 0 → 10.
    /// Nil for anything else (letters, the +/- of shifted digits never get
    /// here — the monitor rejects modified keys first).
    private static func priority(forDigitKey event: NSEvent) -> Int? {
        guard let characters = event.charactersIgnoringModifiers,
              characters.count == 1,
              let digit = Int(characters), (0...9).contains(digit) else { return nil }
        return digit == 0 ? 10 : digit
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        if let observedWindow {
            for name in Self.observedWindowNotifications {
                NotificationCenter.default.removeObserver(self, name: name, object: observedWindow)
            }
            self.observedWindow = nil
        }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func hostChanged(_ notification: Notification) {
        dismiss()
    }
}

/// The popup's rows and highlight; the view observes it, the key monitor
/// drives it.
final class PriorityPopupState: ObservableObject {
    /// Highest first, so ↑ (toward the top) raises the priority.
    let values = Array((QUERY_PRIORITY_MIN...QUERY_PRIORITY_MAX).reversed())
    /// The value checked and first highlighted; nil for a selection whose
    /// priorities differ.
    let currentPriority: Int?
    /// What the choice applies to, shown above the rows; nil for a badge's
    /// list, which hangs off the thing itself.
    let title: String?
    /// Nil until a key or the pointer picks a row, when nothing is current —
    /// so a stray Return can't set a mixed selection to some default.
    @Published var highlightedValue: Int?
    var onChoose: ((Int) -> Void)?

    init(currentPriority: Int?, title: String? = nil) {
        self.currentPriority = currentPriority
        self.title = title
        highlightedValue = currentPriority
    }

    /// Moves the highlight `delta` rows, wrapping at both ends. With nothing
    /// highlighted, ↓ starts at the top row and ↑ at the bottom one.
    func moveHighlight(by delta: Int) {
        guard let highlightedValue, let index = values.firstIndex(of: highlightedValue) else {
            highlightedValue = delta >= 0 ? values[0] : values[values.count - 1]
            return
        }
        self.highlightedValue = values[(index + delta + values.count) % values.count]
    }

    func chooseHighlighted() {
        guard let highlightedValue else { return }
        onChoose?(highlightedValue)
    }

    func choose(_ value: Int) {
        onChoose?(value)
    }
}

private struct PriorityPopupView: View {
    @ObservedObject var state: PriorityPopupState

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let title = state.title {
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.top, 3)
                    .padding(.bottom, 4)
            }
            ForEach(state.values, id: \.self) { value in
                row(value)
            }
        }
        .padding(4)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        }
    }

    private func row(_ value: Int) -> some View {
        let isHighlighted = value == state.highlightedValue
        return HStack(spacing: 8) {
            // The checkmark marks the current value, like the old menu's.
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 12)
                .opacity(value == state.currentPriority ? 1 : 0)
            PriorityBadge(priority: value)
            Text(Self.title(for: value))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        // maxWidth: every row spans the list, whose width a long title sets.
        .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
        .background(isHighlighted ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .foregroundStyle(isHighlighted ? Color.white : Color.primary)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { state.highlightedValue = value }
        }
        .onTapGesture { state.choose(value) }
    }

    /// A row's label: the level, with the two ends named.
    private static func title(for value: Int) -> String {
        switch value {
        case QUERY_PRIORITY_MAX: return "\(value) (highest)"
        case QUERY_PRIORITY_DEFAULT: return "\(value) (default)"
        default: return "\(value)"
        }
    }
}

/// Never key, never main: the badge's window keeps key status.
final class PriorityPopupPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A click in a window that isn't key normally only brings it forward; this
/// panel never becomes key, so its rows take the first click as a click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
