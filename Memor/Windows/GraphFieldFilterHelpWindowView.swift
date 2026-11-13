//
//  GraphFieldFilterHelpWindowView.swift
//  Memor
//
//  Lightweight reference window describing the Graph tab's field filter,
//  opened from the help button beside the filter box.
//

import SwiftUI

struct GraphFieldFilterHelpWindowView: View {
    var body: some View {
        HelpWindowScaffold(title: "Field Filter", height: 500) {
            HelpParagraph("Think of it as choosing which pages of a book count as citations—only links found in the listed fields draw arrows.")

            HelpParagraph("By default the graph draws an arrow from one instance to another whenever any text field of the first contains a link to the second. With the field filter on, only the listed fields are scanned; links anywhere else are ignored.")

            HelpParagraph("Each entry is typename:fieldname, separated by spaces—for example Vocab:Definition Person:Description. Names match regardless of case. Quote an entry whose type or field name contains a space: \"Written Work:Notes\".")

            HelpParagraph("An entry for a type also covers that type's extensions, whose instances have the same field. Name an extension—Vocab.Verb:Conjugation—to scan one of its own fields, or to scan a field only on that extension's instances.")

            HelpParagraph("The filter changes arrows only. The nodes are still exactly the instances the search matches, so an instance whose type isn't listed still appears—with no outgoing arrows, though it can still receive them.")

            HelpParagraph("Autocomplete offers your types as you type and, after the colon, that type's text fields (only text fields can hold links). Return in the box runs the search. Turning the checkbox on or off re-runs the last search at once; edits to the text apply on the next Search.")

            HelpParagraph("An entry naming an unknown type or field is an error—the graph isn't drawn until it's fixed. The filter's text and its checkbox are remembered between visits and launches.")
        }
    }
}
