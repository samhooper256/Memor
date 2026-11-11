//
//  TypesHelpWindowView.swift
//  Memor
//
//  Lightweight reference window describing what Types are, opened from the
//  help button next to the title on the Types page.
//

import SwiftUI

struct TypesHelpWindowView: View {
    var body: some View {
        HelpWindowScaffold(title: "Types") {
            HelpParagraph("A type is the schema shared by its instances: a named set of data fields, the query types that turn those instances into flashcards, and the CSS that styles the rendered cards.")

            HelpParagraph("A query type is a question/answer pair of HTML templates. {{FieldName}} placeholders splice in each instance's field values, so one query type defines a flashcard for every instance of the type.")

            HelpParagraph("This page lists your types. Create new ones with Add Type, or open a type to edit its fields, query types, and CSS with a live preview. Edit Global HTML and Edit Global CSS edit the shared wrapper that every card in the app renders inside.")

            HelpParagraph("Person, PointMap, and BoundaryMap are built-in types—they can't be renamed or deleted, and parts of them (Person's protected fields and built-in queries, the map types' editors) are managed by the app.")

            HelpParagraph("Deleting a type is destructive: all of its instances, and their queries, are deleted with it.")
        }
    }
}
