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

            HelpParagraph("A type extension is an extended version of a type. Its instances have every field and query type of the parent type, plus the fields and query types the extension adds. The extension's CSS is applied after the parent's, so it wins where the two conflict. An extension is named Parent.name—Vocab.Verb is the Verb extension of Vocab.")

            HelpParagraph("Extensions are listed under their parent type. Add one from a type's row—hover it, or right-click it—or with Add Extension on the type's own page. An extension's page shows the parent's fields and query types, which are edited on the parent's page, above its own. A type can have many extensions; an extension can't be extended itself.")

            HelpParagraph("Person, PointMap, and BoundaryMap are built-in types—they can't be renamed or deleted, and parts of them (Person's protected fields and built-in queries, the map types' editors) are managed by the app. Person can be extended; the two map types can't.")

            HelpParagraph("Deleting a type is destructive: all of its instances, and their queries, are deleted with it—and so are its extensions, with theirs. Deleting an extension asks whether to delete its instances too or keep them as instances of the parent type.")

            HelpParagraph("Type and extension names can't contain a period or start with a digit.")
        }
    }
}
