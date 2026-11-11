//
//  HelpWindowScaffold.swift
//  Memor
//
//  The frame shared by the reference windows behind the `?` buttons: a
//  headline over scrollable, left-aligned content in a fixed 460pt-wide
//  window that Escape closes. `HelpParagraph` is one paragraph of its copy.
//

import SwiftUI

struct HelpWindowScaffold<Content: View>: View {
    let title: String
    var height: CGFloat = 440
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.headline)

                content
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 460, height: height)
        .closesWindowOnEscape()
    }
}

struct HelpParagraph: View {
    private let text: LocalizedStringKey

    // A LocalizedStringKey, like the `Text("…")` literals it replaces.
    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}
