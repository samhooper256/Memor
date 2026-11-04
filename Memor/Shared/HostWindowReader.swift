//
//  HostWindowReader.swift
//  Memor
//
//  Reports the NSWindow hosting a SwiftUI view, and when that window becomes
//  key — macOS SwiftUI has no environment value for either. Dropped in a
//  `.background`, like the key-command handlers. The instance editor uses it
//  to hold the auto-opened Edit Point popup (a key-taking panel that closes
//  itself on resigning key) until its window actually IS key: SwiftUI's
//  openWindow makes a new window key some time after the view has appeared
//  and loaded, and `NSApp.keyWindow` is still the opener until then.
//

import AppKit
import SwiftUI

struct HostWindowReader: NSViewRepresentable {
    /// The hosting window, nil when the view leaves it. Reported a turn after
    /// the move, because `viewDidMoveToWindow` can run inside a SwiftUI
    /// update, where state writes are unreliable.
    var onWindow: (NSWindow?) -> Void
    /// The hosting window became key.
    var onWindowDidBecomeKey: (() -> Void)? = nil

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        view.onWindowDidBecomeKey = onWindowDidBecomeKey
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onWindow = onWindow
        nsView.onWindowDidBecomeKey = onWindowDidBecomeKey
    }

    final class ReaderView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        var onWindowDidBecomeKey: (() -> Void)?
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observedWindow {
                NotificationCenter.default.removeObserver(
                    self, name: NSWindow.didBecomeKeyNotification, object: observedWindow
                )
            }
            let window = self.window
            observedWindow = window
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowDidBecomeKey(_:)),
                    name: NSWindow.didBecomeKeyNotification, object: window
                )
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                self.onWindow?(window)
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            onWindowDidBecomeKey?()
        }
    }
}
