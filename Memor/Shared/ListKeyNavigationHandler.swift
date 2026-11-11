//
//  ListKeyNavigationHandler.swift
//  Memor
//
//  Background NSEvent monitor for list pages (Types, Collections, Stacks): bare
//  ↑/↓ move the keyboard-selected row and Return/Enter opens it. A window-scoped
//  local monitor fires before the event reaches the focused field editor, so
//  these keys work even while the page's search box has focus — and consuming
//  them (returning nil) leaves that focus untouched (the search box keeps its
//  caret).
//

import AppKit
import SwiftUI

struct ListKeyNavigationHandler: NSViewRepresentable {
    let isEnabled: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onOpen: () -> Void

    func makeNSView(context: Context) -> KeyHandlingView {
        let view = KeyHandlingView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: KeyHandlingView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: KeyHandlingView) {
        view.isEnabled = isEnabled
        view.onMoveUp = onMoveUp
        view.onMoveDown = onMoveDown
        view.onOpen = onOpen
    }

    final class KeyHandlingView: WindowEventMonitorView {
        var isEnabled = false
        var onMoveUp: (() -> Void)?
        var onMoveDown: (() -> Void)?
        var onOpen: (() -> Void)?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            guard isEnabled else { return event }
            // Only grab bare keys — leave anything with ⌘/⌥/⌃/⇧ to other handlers.
            // NB: arrow keys always carry .function and .numericPad, so we must
            // ignore those (and .capsLock) rather than require *no* modifiers.
            let blockingModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
            guard event.modifierFlags.intersection(blockingModifiers).isEmpty else { return event }

            switch event.keyCode {
            case 126: // up arrow
                onMoveUp?()
                return nil
            case 125: // down arrow
                onMoveDown?()
                return nil
            case 36, 76: // Return / keypad Enter
                onOpen?()
                return nil
            default:
                return event
            }
        }
    }
}
