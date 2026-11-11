//
//  StacksHelpWindowView.swift
//  Memor
//
//  Lightweight reference window describing what Stacks are, opened from the
//  help button next to the stack count on the Stacks page.
//

import SwiftUI

private struct StackColorLegendEntry: Identifiable {
    let id = UUID()
    let name: String
    let color: Color
    let description: String
}

// Colors mirror the per-stack query counts on the stack cards.
private let stackColorLegend: [StackColorLegendEntry] = [
    StackColorLegendEntry(
        name: "Blue",
        color: .blue,
        description: "New — never studied."
    ),
    StackColorLegendEntry(
        name: "Red",
        color: .red,
        description: "Being learned — studied, but its interval is still under a day."
    ),
    StackColorLegendEntry(
        name: "Green",
        color: .green,
        description: "Answered correctly, but its interval is still under a day."
    ),
    StackColorLegendEntry(
        name: "Magenta",
        color: Color(nsColor: .magenta),
        description: "Mature — its interval is a day or more."
    )
]

struct StacksHelpWindowView: View {
    var body: some View {
        HelpWindowScaffold(title: "What Are Stacks?") {
            HelpParagraph("A stack is a saved search over your queries: a named \"deck of flashcards\" containing every query that matches its search text. Click a stack to study it.")

            HelpParagraph("Stacks don't own their queries—one query can be in multiple stacks simultaneously. Membership is recomputed from the search on every refresh, so new queries that match join automatically. Editing a stack's search changes what it contains. Deleting a stack never deletes any queries.")

            Text("Each stack card counts its queries by study state:")
                .font(.callout)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(stackColorLegend) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(entry.name)
                            .foregroundStyle(entry.color)
                            .fontWeight(.medium)
                            .frame(width: 80, alignment: .leading)

                        Text(entry.description)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            HelpParagraph("Studying a stack shows overdue red queries first, then draws randomly from the blue and green pools. Your rating (Again, Hard, Good, or Easy) shrinks or grows each query's interval, which decides when you'll see it next.")

            HelpParagraph("To create a stack, click Add Stack: it opens the Search window in Queries mode, where you can refine a search until it matches the queries you want, then save it as a stack.")
        }
    }
}
