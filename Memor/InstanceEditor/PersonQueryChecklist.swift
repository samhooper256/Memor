//
//  PersonQueryChecklist.swift
//  Memor
//
//  The built-in queries in the Person instance editor's query panel: one
//  checkbox row per standalone relationship kind plus one "Children with
//  {partner}" row per partner card, then an Offices section with one row per
//  DISTINCT held office (however many stint cards it has — the per-office
//  query is shared) plus the "All Offices" row. A warning triangle appears when an
//  enabled query's answer would currently be empty (every kind except Full
//  Siblings and the per-office queries, whose answers always name the person)
//  — the query stays enable-able regardless.
//

import SwiftUI

struct PersonQueryChecklist: View {
    @ObservedObject var draft: InstanceEditorDraft
    let mode: InstanceEditorMode
    /// The row the editor's keyboard highlight (⌘E, then ↑/↓) is on — drawn
    /// with the same blue frame as a highlighted user query type row.
    var highlightedRowID: String? = nil
    let onPreview: (PersonQueryKind, _ partnerEntryID: UUID?, _ officeEntryID: UUID?) -> Void
    let onResetDueDate: (PersonQueryKind, _ partnerEntryID: UUID?, _ officeEntryID: UUID?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Relationships")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            ForEach(relationshipRows, id: \.rowID) { row in
                checklistRow(row)
            }

            Divider()
            Text("Offices")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            ForEach(officeRows, id: \.rowID) { row in
                checklistRow(row)
            }
        }
    }

    // MARK: Rows

    private struct ChecklistRow {
        let rowID: String
        let kind: PersonQueryKind
        let partnerEntryID: UUID?
        let officeEntryID: UUID?
        let title: String
        let showsEmptyWarning: Bool
        let isEnabled: Bool
        let interval: Int64?
        let priority: Int
    }

    // MARK: Keyboard highlight (the editor's ⌘E / ↑ / ↓ / Return)

    /// Every row's id in display order — the editor appends these to its user
    /// query type keys so ↑/↓ run through the built-ins too.
    static func rowIDs(draft: InstanceEditorDraft) -> [String] {
        (relationshipRows(draft: draft) + officeRows(draft: draft)).map(\.rowID)
    }

    /// Return on a highlighted row: flips it exactly like clicking its checkbox.
    static func toggleEnabled(rowID: String, draft: InstanceEditorDraft, mode: InstanceEditorMode) {
        let rows = relationshipRows(draft: draft) + officeRows(draft: draft)
        guard let row = rows.first(where: { $0.rowID == rowID }) else { return }
        setEnabled(!row.isEnabled, row: row, draft: draft, mode: mode)
    }

    private var relationshipRows: [ChecklistRow] { Self.relationshipRows(draft: draft) }
    private var officeRows: [ChecklistRow] { Self.officeRows(draft: draft) }

    private static func relationshipRows(draft: InstanceEditorDraft) -> [ChecklistRow] {
        var rows: [ChecklistRow] = []
        // Office kinds render in their own section below (the filter is
        // belt-and-braces for .office, which is never standalone).
        let relationshipKinds = PersonQueryKind.standaloneKinds.filter { $0 != .allOffices && $0 != .office }
        let childrenWithIndex = relationshipKinds.firstIndex(of: .fullSiblings) ?? 0
        for (index, kind) in relationshipKinds.enumerated() {
            if index == childrenWithIndex {
                // Per-partner rows sit between Children and Full Siblings.
                for partner in draft.personPartners {
                    rows.append(ChecklistRow(
                        rowID: "children_with:\(partner.id)",
                        kind: .childrenWith,
                        partnerEntryID: partner.id,
                        officeEntryID: nil,
                        title: "Children with \(partnerLabel(partner, draft: draft))",
                        showsEmptyWarning: partner.isChildrenQueryEnabled && partner.children.isEmpty,
                        isEnabled: partner.isChildrenQueryEnabled,
                        interval: partner.childrenQueryInterval,
                        priority: partner.childrenQueryPriority
                    ))
                }
            }
            let enabled = draft.personEnabledQueryKinds.contains(kind)
            rows.append(ChecklistRow(
                rowID: kind.rawValue,
                kind: kind,
                partnerEntryID: nil,
                officeEntryID: nil,
                title: kind.displayName,
                showsEmptyWarning: enabled && answerWouldBeEmpty(kind, draft: draft),
                isEnabled: enabled,
                interval: draft.personQueryIntervalsByKind[kind],
                priority: draft.personQueryPrioritiesByKind[kind] ?? QUERY_PRIORITY_DEFAULT
            ))
        }
        return rows
    }

    private static func officeRows(draft: InstanceEditorDraft) -> [ChecklistRow] {
        // One row per DISTINCT office — a multi-stint office has ONE shared
        // per-office query, so its cards collapse onto the first card's row
        // (toggling writes every sibling card; see setEnabled).
        var seenOfficeIDs: Set<Int64> = []
        var rows: [ChecklistRow] = []
        for office in draft.personOffices where seenOfficeIDs.insert(office.officeID).inserted {
            rows.append(ChecklistRow(
                rowID: "office:\(office.officeID)",
                kind: .office,
                partnerEntryID: nil,
                officeEntryID: office.id,
                // A checkbox label is plain text: the office's display name.
                title: AppDatabase.officeDisplayName(office.officeName),
                showsEmptyWarning: false,
                isEnabled: office.isOfficeQueryEnabled,
                interval: office.officeQueryInterval,
                priority: office.officeQueryPriority
            ))
        }
        let allOfficesEnabled = draft.personEnabledQueryKinds.contains(.allOffices)
        rows.append(ChecklistRow(
            rowID: PersonQueryKind.allOffices.rawValue,
            kind: .allOffices,
            partnerEntryID: nil,
            officeEntryID: nil,
            title: PersonQueryKind.allOffices.displayName,
            showsEmptyWarning: allOfficesEnabled && answerWouldBeEmpty(.allOffices, draft: draft),
            isEnabled: allOfficesEnabled,
            interval: draft.personQueryIntervalsByKind[.allOffices],
            priority: draft.personQueryPrioritiesByKind[.allOffices] ?? QUERY_PRIORITY_DEFAULT
        ))
        return rows
    }

    private static func partnerLabel(_ partner: PersonPartnerDraftEntry, draft: InstanceEditorDraft) -> String {
        switch partner.partner {
        case .instance(let id):
            let name = (draft.personDisplayNamesByID[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "#\(id)" : name
        case .bare(let name):
            return name
        }
    }

    /// Whether an enabled query's answer would currently be just "N/A" — a
    /// warning, never a block (Full Siblings is exempt by spec; a per-office
    /// answer always contains the person's own name).
    private static func answerWouldBeEmpty(_ kind: PersonQueryKind, draft: InstanceEditorDraft) -> Bool {
        switch kind {
        case .mother: return draft.personMother == nil
        case .father: return draft.personFather == nil
        case .adoptiveMother: return draft.personAdoptiveMother == nil
        case .adoptiveFather: return draft.personAdoptiveFather == nil
        case .parents: return draft.personMother == nil && draft.personFather == nil
        case .partners: return draft.personPartners.isEmpty
        case .children:
            return draft.personUngroupedChildren.isEmpty
                && draft.personPartners.allSatisfy { $0.children.isEmpty }
        case .allOffices:
            return draft.personOffices.isEmpty
        case .childrenWith, .fullSiblings, .office:
            return false
        }
    }

    @ViewBuilder
    private func checklistRow(_ row: ChecklistRow) -> some View {
        HStack(spacing: 12) {
            Toggle(
                row.title,
                isOn: Binding(
                    get: { row.isEnabled },
                    set: { isOn in Self.setEnabled(isOn, row: row, draft: draft, mode: mode) }
                )
            )
            .toggleStyle(.checkbox)

            if row.showsEmptyWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .font(.caption)
                    .help("Enabled, but this query currently has an empty answer.")
            }

            // Edit mode offers a preview for every kind; Add mode only for the
            // office-based kinds. Either way it renders from the draft
            // (fetchPersonDraftPreview), never from the saved rows.
            if mode == .edit || row.kind == .office || row.kind == .allOffices {
                Button {
                    onPreview(row.kind, row.partnerEntryID, row.officeEntryID)
                } label: {
                    Image(systemName: "eye")
                        .foregroundStyle(.gray)
                }
                .buttonStyle(.plain)
                .help("Preview")
            }

            if row.isEnabled {
                PriorityMenu(
                    priority: Binding(
                        get: { row.priority },
                        set: { setPriority($0, row: row) }
                    ),
                    effectivePriority: draft.instancePriority
                )
            }

            if mode == .edit, row.isEnabled {
                if let interval = row.interval, interval != 0 {
                    Text(formatStudyInterval(interval))
                        .font(.subheadline)
                        .foregroundStyle(interval < 86_400 ? Color.red : Color.green)

                    Button {
                        onResetDueDate(row.kind, row.partnerEntryID, row.officeEntryID)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                    .help("Reset Due Date")
                } else {
                    Text("New")
                        .font(.subheadline)
                        .foregroundStyle(Color.blue)
                }
            }
        }
        // The same inset and highlight frame as the user query type rows above
        // (InstanceEditorWindowView.queryTypeCheckboxList); the id is what the
        // editor scrolls to when the highlight moves here.
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .stroke(row.rowID == highlightedRowID ? Color.blue : Color.clear, lineWidth: 1)
        }
        .id("query-type-row-\(row.rowID)")
    }

    private func setPriority(_ priority: Int, row: ChecklistRow) {
        if let officeEntryID = row.officeEntryID {
            guard let entry = draft.personOffices.first(where: { $0.id == officeEntryID }) else { return }
            // Shared per-office query: every card of the office moves together.
            for index in draft.personOffices.indices where draft.personOffices[index].officeID == entry.officeID {
                draft.personOffices[index].officeQueryPriority = priority
            }
        } else if let partnerEntryID = row.partnerEntryID {
            guard let index = draft.personPartners.firstIndex(where: { $0.id == partnerEntryID }) else { return }
            draft.personPartners[index].childrenQueryPriority = priority
        } else {
            draft.personQueryPrioritiesByKind[row.kind] = priority
        }
    }

    private static func setEnabled(_ isOn: Bool, row: ChecklistRow, draft: InstanceEditorDraft, mode: InstanceEditorMode) {
        if let officeEntryID = row.officeEntryID {
            guard let entry = draft.personOffices.first(where: { $0.id == officeEntryID }) else { return }
            // Every card of the office moves together — the per-office query
            // is shared across stints, and the save ORs the cards' flags.
            for index in draft.personOffices.indices where draft.personOffices[index].officeID == entry.officeID {
                draft.personOffices[index].isOfficeQueryEnabled = isOn
                if !isOn {
                    draft.personOffices[index].officeQueryInterval = nil
                } else if mode == .edit {
                    draft.personOffices[index].officeQueryInterval = 0
                }
            }
        } else if let partnerEntryID = row.partnerEntryID {
            guard let index = draft.personPartners.firstIndex(where: { $0.id == partnerEntryID }) else { return }
            draft.personPartners[index].isChildrenQueryEnabled = isOn
            if !isOn {
                draft.personPartners[index].childrenQueryInterval = nil
            } else if mode == .edit {
                draft.personPartners[index].childrenQueryInterval = 0
            }
        } else {
            if isOn {
                draft.personEnabledQueryKinds.insert(row.kind)
                if mode == .edit {
                    draft.personQueryIntervalsByKind[row.kind] = 0
                }
            } else {
                draft.personEnabledQueryKinds.remove(row.kind)
                draft.personQueryIntervalsByKind.removeValue(forKey: row.kind)
            }
        }
    }
}
