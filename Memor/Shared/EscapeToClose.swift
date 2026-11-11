//
//  EscapeToClose.swift
//  Memor
//
//  `.closesWindowOnEscape()`: Escape closes the secondary window whose root
//  view carries it. `.onExitCommand` alone needs a focused control to deliver
//  the cancel command, so a hidden cancel-action button backs it up — that
//  one fires when nothing holds focus (and while a web view does).
//
//  Windows that host a search field need more than this: an NSTextView eats
//  Escape before either route sees it. They add a key monitor
//  (`WindowEscapeKeyHandler`, or their own).
//

import SwiftUI

private struct EscapeToCloseModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .onExitCommand { dismiss() }
            .background(
                Button("", action: { dismiss() })
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            )
    }
}

extension View {
    func closesWindowOnEscape() -> some View {
        modifier(EscapeToCloseModifier())
    }
}
