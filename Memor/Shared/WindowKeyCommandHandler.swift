//
//  WindowKeyCommandHandler.swift
//  Memor
//
//  Background NSView that installs a local key monitor and routes ⌘-prefixed chords to closures.
//

import AppKit
import SwiftUI

struct WindowKeyCommandHandler: NSViewRepresentable {
    // Escape and the fixed chords (⌘Return, ⌘S, ⌘B, ⌘I, Insert Image/⌘O, ⌘J,
    // ⌘L, ⌘T) are CONSUMED in the hosting window whether or not their handler
    // is set — an Escape-only use still swallows ⌘S, ⌘B, …. The two
    // ShortcutSettings-bound actions at the end (onFocusCollectionSearch,
    // onOpenPriorityMenu) are matched only when their handler is set.
    let onEscape: () -> Void
    var onCommandReturn: (() -> Void)? = nil
    var onCommandS: (() -> Void)? = nil
    var onCommandB: (() -> Void)? = nil
    var onCommandI: (() -> Void)? = nil
    var onCommandO: (() -> Void)? = nil
    var onCommandJ: (() -> Void)? = nil
    var onCommandL: (() -> Void)? = nil
    var onCommandT: (() -> Void)? = nil
    var onFocusCollectionSearch: (() -> Void)? = nil
    var onOpenPriorityMenu: (() -> Void)? = nil
    var shortcutSettings: ShortcutSettings? = nil

    func makeNSView(context: Context) -> KeyCommandHandlingView {
        let view = KeyCommandHandlingView()
        view.onEscape = onEscape
        view.onCommandReturn = onCommandReturn
        view.onCommandS = onCommandS
        view.onCommandB = onCommandB
        view.onCommandI = onCommandI
        view.onCommandO = onCommandO
        view.onCommandJ = onCommandJ
        view.onCommandL = onCommandL
        view.onCommandT = onCommandT
        view.onFocusCollectionSearch = onFocusCollectionSearch
        view.onOpenPriorityMenu = onOpenPriorityMenu
        view.shortcutSettings = shortcutSettings
        return view
    }

    func updateNSView(_ nsView: KeyCommandHandlingView, context: Context) {
        nsView.onEscape = onEscape
        nsView.onCommandReturn = onCommandReturn
        nsView.onCommandS = onCommandS
        nsView.onCommandB = onCommandB
        nsView.onCommandI = onCommandI
        nsView.onCommandO = onCommandO
        nsView.onCommandJ = onCommandJ
        nsView.onCommandL = onCommandL
        nsView.onCommandT = onCommandT
        nsView.onFocusCollectionSearch = onFocusCollectionSearch
        nsView.onOpenPriorityMenu = onOpenPriorityMenu
        nsView.shortcutSettings = shortcutSettings
    }

    final class KeyCommandHandlingView: WindowEventMonitorView {
        var onEscape: (() -> Void)?
        var onCommandReturn: (() -> Void)?
        var onCommandS: (() -> Void)?
        var onCommandB: (() -> Void)?
        var onCommandI: (() -> Void)?
        var onCommandO: (() -> Void)?
        var onCommandJ: (() -> Void)?
        var onCommandL: (() -> Void)?
        var onCommandT: (() -> Void)?
        var onFocusCollectionSearch: (() -> Void)?
        var onOpenPriorityMenu: (() -> Void)?
        var shortcutSettings: ShortcutSettings?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            if event.isEscapeKey {
                onEscape?()
            } else if isCommandReturn(event) {
                onCommandReturn?()
            } else if event.isCommandChord("s") {
                onCommandS?()
            } else if event.isCommandChord("b") {
                onCommandB?()
            } else if event.isCommandChord("i") {
                onCommandI?()
            } else if matchesInsertImage(event) {
                onCommandO?()
            } else if event.isCommandChord("j") {
                onCommandJ?()
            } else if event.isCommandChord("l") {
                onCommandL?()
            } else if event.isCommandChord("t") {
                onCommandT?()
            } else if onFocusCollectionSearch != nil, matches(.editorFocusCollectionSearch, event) {
                onFocusCollectionSearch?()
            } else if onOpenPriorityMenu != nil, matches(.editorOpenPriorityMenu, event) {
                onOpenPriorityMenu?()
            } else {
                return event
            }
            // The first matching key is consumed, even when its handler is nil.
            return nil
        }

        private func isCommandReturn(_ event: NSEvent) -> Bool {
            let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifierFlags == [.command] else { return false }

            return event.keyCode == 36
                || event.keyCode == 76
                || event.charactersIgnoringModifiers == "\r"
                || event.charactersIgnoringModifiers == "\u{3}"
        }

        private func matchesInsertImage(_ event: NSEvent) -> Bool {
            if shortcutSettings != nil {
                return matches(.editorInsertImage, event)
            }
            return event.isCommandChord("o")
        }

        private func matches(_ action: ShortcutAction, _ event: NSEvent) -> Bool {
            shortcutSettings?.binding(for: action).matches(event) == true
        }
    }
}
