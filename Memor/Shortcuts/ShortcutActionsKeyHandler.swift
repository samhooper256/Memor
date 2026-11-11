//
//  ShortcutActionsKeyHandler.swift
//  Memor
//
//  Background NSEvent monitor that runs the handler of whichever listed
//  action's CURRENT binding matches a key press in the hosting view's window.
//  Drop it in a `.background` of the view whose lifetime the shortcuts should
//  share: the monitor is installed when the view joins a window and removed
//  when it leaves. The first listed match wins and the event is consumed.
//  Bindings are read live, so a rebinding in Settings takes effect at once.
//

import AppKit
import SwiftUI

struct ShortcutActionsKeyHandler: NSViewRepresentable {
    let shortcutSettings: ShortcutSettings
    let handlers: [(action: ShortcutAction, handler: () -> Void)]

    init(shortcutSettings: ShortcutSettings, handlers: [(action: ShortcutAction, handler: () -> Void)]) {
        self.shortcutSettings = shortcutSettings
        self.handlers = handlers
    }

    /// The single-action form.
    init(shortcutSettings: ShortcutSettings, action: ShortcutAction, handler: @escaping () -> Void) {
        self.init(shortcutSettings: shortcutSettings, handlers: [(action, handler)])
    }

    func makeNSView(context: Context) -> KeyHandlingView {
        let view = KeyHandlingView()
        view.shortcutSettings = shortcutSettings
        view.handlers = handlers
        return view
    }

    func updateNSView(_ nsView: KeyHandlingView, context: Context) {
        nsView.shortcutSettings = shortcutSettings
        nsView.handlers = handlers
    }

    final class KeyHandlingView: WindowEventMonitorView {
        var shortcutSettings: ShortcutSettings?
        var handlers: [(action: ShortcutAction, handler: () -> Void)] = []

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            guard let settings = shortcutSettings else { return event }
            for entry in handlers where settings.binding(for: entry.action).matches(event) {
                entry.handler()
                return nil
            }
            return event
        }
    }
}
