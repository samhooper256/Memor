//
//  WindowEventMonitorView.swift
//  Memor
//
//  Base class for the invisible NSViews behind the app's window-scoped event
//  handlers — the `.background { SomeKeyHandler(...) }` representables. It owns
//  the NSEvent local monitor's lifetime (installed when the view joins a
//  window, removed when it leaves one or is deallocated) and hands a subclass
//  every monitored event addressed to the view's own window. A subclass holds
//  its callbacks as properties and overrides `handleMonitoredEvent(_:)`.
//
//  A local monitor sees an event before the window dispatches it, so these
//  handlers work wherever focus is — including inside an NSTextView, which
//  would otherwise swallow keys like Escape.
//

import AppKit
import SwiftUI

class WindowEventMonitorView: NSView {
    /// The events to monitor; key presses unless a subclass overrides it.
    class var monitoredEvents: NSEvent.EventTypeMask { .keyDown }

    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeMonitor()
        } else {
            installMonitorIfNeeded()
        }
    }

    deinit {
        removeMonitor()
    }

    /// Handles a monitored event addressed to this view's window. Return nil
    /// to consume the event, or the event to pass it on.
    func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
        event
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: Self.monitoredEvents) { [weak self] event in
            // `let window`: an event that carries no window never matches.
            guard let self, let window = self.window, event.window === window else { return event }
            return self.handleMonitoredEvent(event)
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

// MARK: - Escape

/// Window-level Escape for a view that hosts search fields: an open
/// autocomplete popup closes first, otherwise `onEscape` runs. A monitor, not
/// `.onExitCommand` alone — a search field is an NSTextView, which takes
/// Escape as `complete:` and never passes the cancel command up, and the
/// monitor sees the key before the field does (see
/// SearchAutocompleteController.dismissActivePopup). Used by the Stacks
/// detail page (back to the list) and the Graph Settings window (close).
struct WindowEscapeKeyHandler: NSViewRepresentable {
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onEscape = onEscape
    }

    final class MonitorView: WindowEventMonitorView {
        var onEscape: (() -> Void)?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            guard event.keyCode == 53 else { return event }
            if SearchAutocompleteController.dismissActivePopup() { return nil }
            onEscape?()
            return nil
        }
    }
}

// MARK: - Double-click

/// Runs `onDoubleClick` for a left double-click over the view it backs — put
/// in a row's `.background`. A monitor rather than `.onTapGesture(count: 2)`:
/// beside a single-tap gesture that either holds every selecting click back
/// for the double-click interval or leaves which of the two fires to SwiftUI.
/// The row's own single tap still gets the first click.
///
/// Only the part of the row actually showing counts: a row scrolled out of
/// its list still has a frame, lying under whatever is drawn beyond the
/// list's edge. Return false to let the double-click through — a row whose
/// text field should take it. (The map editors' own catcher,
/// `MapDoubleClickCatcher`, reports the click's location instead.)
struct RowDoubleClickCatcher: NSViewRepresentable {
    let onDoubleClick: () -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class CatcherView: WindowEventMonitorView {
        var onDoubleClick: (() -> Bool)?

        override class var monitoredEvents: NSEvent.EventTypeMask { .leftMouseDown }

        // Clicks pass through to the row; the monitor does the catching.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            // `visibleRect` alone is not enough: a view that doesn't clip to
            // its bounds reports everything its scroll view shows, so every
            // row would claim a click on any row.
            let showing = bounds.intersection(visibleRect)
            guard event.clickCount == 2,
                  showing.contains(convert(event.locationInWindow, from: nil)),
                  onDoubleClick?() == true
            else { return event }
            return nil
        }
    }
}

// MARK: - Fixed-key predicates

extension NSEvent {
    /// Escape, by key code or by character.
    var isEscapeKey: Bool {
        keyCode == 53 || charactersIgnoringModifiers == "\u{1b}"
    }

    /// ⌘ alone plus the given lowercase letter — a hard-coded chord, matched
    /// by character so it follows the keyboard layout.
    func isCommandChord(_ letter: String) -> Bool {
        modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command]
            && charactersIgnoringModifiers?.lowercased() == letter
    }
}
