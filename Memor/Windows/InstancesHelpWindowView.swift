//
//  InstancesHelpWindowView.swift
//  Memor
//
//  Lightweight reference window describing what Instances are, opened from the
//  help button next to the title on the Instances page.
//

import SwiftUI

struct InstancesHelpWindowView: View {
    var body: some View {
        HelpWindowScaffold(title: "Instances") {
            HelpParagraph("An instance is a data object: it stores information about something you want to remember. Every instance has a type, which describes what data fields the instance stores.")

            HelpParagraph("The left sidebar of this page lists all of your types. When you click a type in the sidebar, the central table displays all the instances of that type. The first column shows each instance's display field. Every other column shows one of the query types attached to that type.")

            HelpParagraph("A type's extensions are listed under it in the sidebar. Each row shows the instances of exactly that type—an extension's instances appear under the extension, not under its parent. An extension's table has a column for every query type of its parent, followed by its own.")

            HelpParagraph("Each checkbox toggles the corresponding query for the row's instance. An enabled query is a flashcard—it starts New (blue), joins any stacks whose search matches it, and carries its own study history. Unchecking a box deletes the flashcard and its study history.")

            HelpParagraph("Use Add Instance to create instances, or double-click a row to edit one. Deleting an instance deletes its queries with it.")
        }
    }
}
