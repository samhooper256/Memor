//
//  SearchHelpWindowView.swift
//  Memor
//
//  Lightweight reference windows listing the search-query components, color-coded
//  to match the live highlighting in the search fields. Opened from the help
//  buttons next to the Search Instances / Search Queries boxes.
//
//  The two searches share almost all components; only instance search supports
//  the instance-only `:noqueries` flag, so each window gets its own component
//  list and the query-search window omits it.
//

import SwiftUI

// Colors mirror `applySearchQueryHighlighting` in SearchHighlightingTextView.swift.
private let searchOperatorColor = Color(nsColor: .systemBlue)
private let searchLogicalColor = Color(nsColor: .systemGreen)
private let searchPunctuationColor = Color(nsColor: .systemGray)

private struct SearchHelpComponent: Identifiable {
    let id = UUID()
    let segments: [(text: String, color: Color?)]
    let description: String

    var syntaxText: Text {
        segments.reduce(Text(verbatim: "")) { partial, segment in
            var piece = Text(verbatim: segment.text)
            if let color = segment.color {
                piece = piece.foregroundColor(color)
            }
            // Text interpolation is the replacement for `+` (deprecated in macOS 26).
            return Text("\(partial)\(piece)")
        }
    }
}

// Components shared by both instance and query search.
private let sharedSearchHelpComponents: [SearchHelpComponent] = [
    SearchHelpComponent(
        segments: [("literal:", searchOperatorColor), ("text", nil)],
        description: "Match items with a field containing text. A bare word with no prefix works the same way."
    ),
    SearchHelpComponent(
        segments: [("type:", searchOperatorColor), ("name", nil)],
        description: "Restrict to items of the named type."
    ),
    SearchHelpComponent(
        segments: [("type:", searchOperatorColor), ("ID", nil)],
        description: "Restrict to items of the type with this numeric ID, e.g. type:5. (Type names can't start with a digit, so this is unambiguous.)"
    ),
    SearchHelpComponent(
        segments: [("qt:", searchOperatorColor), ("type:query", nil)],
        description: "Restrict to the named query type on the named type, e.g. qt:Vocab:ToDefinition. In instance search this matches instances of the type with that query type enabled; in query search, that query type's queries. The type may be a name or numeric ID. Person built-in query names (Mother, Children with, an office's name, All Offices, …) and map Forward/Reverse count as query type names."
    ),
    SearchHelpComponent(
        segments: [("collection:", searchOperatorColor), ("name", nil)],
        description: "Restrict to items in the named collection."
    ),
    SearchHelpComponent(
        segments: [("col:", searchOperatorColor), ("name", nil)],
        description: "Shorthand for collection:."
    ),
    SearchHelpComponent(
        segments: [("col:", searchOperatorColor), ("ID", nil)],
        description: "Restrict to items in the collection with this numeric ID, e.g. col:67. (collection:ID works too. Collection names can't start with a digit, so this is unambiguous.)"
    ),
    SearchHelpComponent(
        segments: [("office:", searchOperatorColor), ("name", nil)],
        description: "Restrict to Person instances that hold the named office (in query search, all of those instances' queries), e.g. \"office:U.S. President\". Matches by holding, whether or not the office's built-in query is enabled — use qt:Person:officeName for enabled office queries only. Office names are matched case-insensitively; there is no ID form (office names may start with a digit)."
    ),
    SearchHelpComponent(
        segments: [("id:", searchOperatorColor), ("number", nil)],
        description: "Restrict to the single instance with this ID."
    ),
    SearchHelpComponent(
        segments: [("OR", searchLogicalColor)],
        description: "Match if either neighboring component matches. Components are otherwise combined with AND."
    ),
    SearchHelpComponent(
        segments: [("NOT", searchLogicalColor)],
        description: "Exclude whatever the following component matches."
    ),
    SearchHelpComponent(
        segments: [("(", searchPunctuationColor), (" … ", nil), (")", searchPunctuationColor)],
        description: "Group components to control how OR and AND combine."
    ),
    SearchHelpComponent(
        segments: [("\"", searchPunctuationColor), ("literal:hi there", nil), ("\"", searchPunctuationColor)],
        description: "Wrap a component in double quotes to include spaces."
    )
]

// Instance-only component.
private let noQueriesSearchHelpComponent = SearchHelpComponent(
    segments: [(":noqueries", searchOperatorColor)],
    description: "Match only instances that have no queries enabled (a Person's built-in relationship queries count as queries here)."
)

// Query-only component.
private let newSearchHelpComponent = SearchHelpComponent(
    segments: [(":new", searchOperatorColor)],
    description: "Match only queries that are new (never studied). Matches standard queries and Person built-in relationship queries; map queries never match."
)

private let instanceSearchHelpComponents: [SearchHelpComponent] =
    sharedSearchHelpComponents + [noQueriesSearchHelpComponent]

private let querySearchHelpComponents: [SearchHelpComponent] =
    sharedSearchHelpComponents + [newSearchHelpComponent]

// Point & boundary search supports only a restricted subset: text/literal,
// OR/NOT, grouping, and quotes (no type:/collection:/col:/id:).
private let mapElementSearchHelpComponents: [SearchHelpComponent] = [
    SearchHelpComponent(
        segments: [("literal:", searchOperatorColor), ("text", nil)],
        description: "Match points or boundaries whose name (or their map's title) contains text. A bare word with no prefix works the same way."
    ),
    SearchHelpComponent(
        segments: [("OR", searchLogicalColor)],
        description: "Match if either neighboring component matches. Components are otherwise combined with AND."
    ),
    SearchHelpComponent(
        segments: [("NOT", searchLogicalColor)],
        description: "Exclude whatever the following component matches."
    ),
    SearchHelpComponent(
        segments: [("(", searchPunctuationColor), (" … ", nil), (")", searchPunctuationColor)],
        description: "Group components to control how OR and AND combine."
    ),
    SearchHelpComponent(
        segments: [("\"", searchPunctuationColor), ("hi there", nil), ("\"", searchPunctuationColor)],
        description: "Wrap a component in double quotes to include spaces."
    )
]

private struct SearchHelpContentView: View {
    @Environment(\.dismiss) private var dismiss

    let heading: String
    let components: [SearchHelpComponent]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(heading)
                    .font(.headline)

                Text("Separate components with spaces to combine them with AND. An empty search matches everything.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(components) { component in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            component.syntaxText
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(width: 130, alignment: .leading)

                            Text(component.description)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 460, height: 460)
        .onExitCommand { dismiss() }
        .background(
            // Reliable Escape-to-close even when no control holds focus.
            Button("", action: { dismiss() })
                .keyboardShortcut(.cancelAction)
                .hidden()
        )
    }
}

struct InstanceSearchHelpWindowView: View {
    var body: some View {
        SearchHelpContentView(
            heading: "Instance Search Components",
            components: instanceSearchHelpComponents
        )
    }
}

struct QuerySearchHelpWindowView: View {
    var body: some View {
        SearchHelpContentView(
            heading: "Query Search Components",
            components: querySearchHelpComponents
        )
    }
}

struct MapElementSearchHelpWindowView: View {
    var body: some View {
        SearchHelpContentView(
            heading: "Point & Boundary Search Components",
            components: mapElementSearchHelpComponents
        )
    }
}

struct HelpWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    let windowID: String
    let tooltip: String

    var body: some View {
        Button {
            openWindow(id: windowID)
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 16))
        }
        .buttonStyle(.borderless)
        .help(tooltip)
    }
}
