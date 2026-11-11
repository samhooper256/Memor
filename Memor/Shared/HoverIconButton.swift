//
//  HoverIconButton.swift
//  Memor
//
//  The app-standard borderless icon button for list rows and page headers: an
//  SF Symbol padded 8pt in a rounded square that fills faintly while the
//  pointer is over it. It owns its hover state, so a row needs no @State per
//  button.
//

import AppKit
import SwiftUI

struct HoverIconButton: View {
    let systemName: String
    /// The glyph color and the hue of the hover fill. nil keeps the inherited
    /// foreground and hovers in gray.
    var tint: Color? = nil
    /// Overrides the glyph color only; the hover fill stays `tint` — a pin
    /// that is gray until pinned but hovers blue either way.
    var glyphColor: Color? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            glyph
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isHovered ? hoverFill : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    @ViewBuilder
    private var glyph: some View {
        if let color = glyphColor ?? tint {
            Image(systemName: systemName)
                .foregroundStyle(color)
        } else {
            Image(systemName: systemName)
        }
    }

    private var hoverFill: Color {
        tint?.opacity(0.14) ?? Color.secondary.opacity(0.18)
    }
}

/// "Copy ID": puts a type's, collection's or instance's id on the pasteboard.
struct CopyIDButton: View {
    let id: Int64

    var body: some View {
        HoverIconButton(systemName: "doc.on.doc") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(String(id), forType: .string)
        }
        .help("Copy ID")
    }
}
