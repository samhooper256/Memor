//
//  CollectionsHelpWindowView.swift
//  Memor
//
//  Lightweight reference window describing what Collections are, opened from
//  the help button next to the collection count on the Collections page.
//

import SwiftUI

struct CollectionsHelpWindowView: View {
    var body: some View {
        HelpWindowScaffold(title: "Collections") {
            HelpParagraph("A collection is a named group of instances. One instance can be in multiple collections simultaneously, and one collection can hold instances of different types.")

            HelpParagraph("Collections exist to be searched: search components can target a collection by name or ID, so a stack can be built from exactly the queries of a collection's members.")

            HelpParagraph("This page lists your collections. Click one to open it—there you can rename it, give it a description, add instances, or remove instances.")

            HelpParagraph("While studying, press Shift to overlay the collections that the current query's instance belongs to. Each collection's \"Visible before answer is revealed\" toggle controls whether it appears in that overlay before the answer is shown—turn it off when a collection's name would give the answer away.")

            HelpParagraph("Deleting a collection never deletes its instances.")
        }
    }
}
