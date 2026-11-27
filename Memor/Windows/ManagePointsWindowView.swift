//
//  ManagePointsWindowView.swift
//  Memor
//
//  Standalone window for the point library: every point in one flat,
//  sortable table (name, hint, coordinates, the PointMaps it is in), whether
//  or not any PointMap uses it. A point is an app-wide entity, so everything
//  here writes at once and reaches every PointMap showing the point: New
//  Point and Edit (the point form, without a PointMap's query settings), Add
//  to PointMap… (the selected points join a PointMap chosen from the picker),
//  and Delete, which always confirms with what it cascades through — the
//  PointMaps the points leave and the queries, with their study progress,
//  that go with them. The search field (Find in List shortcut, ⌘F) matches
//  names, hints, descriptions, sources and PointMap titles; "Unused only"
//  keeps the points no PointMap shows. The window follows
//  memorDidChangeDatabase, so edits made in a PointMap editor or through MCP
//  appear as they happen.
//

import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class ManagePointsWindowState: ObservableObject {
    @Published var requestNonce = UUID()

    func requestOpen() {
        requestNonce = UUID()
    }
}

/// One point as the table shows, sorts and searches it.
struct ManagedPointRow: Identifiable, Hashable {
    let point: LibraryPoint
    /// The name rendered to one line of plain text: the sort key, and what a
    /// search and the alerts use.
    let displayName: String
    let hint: String
    let latitude: Double
    let coordinatesText: String
    let usedInCount: Int
    /// The titles of the PointMaps showing the point, in title order; empty
    /// for an unused point.
    let usedInText: String
    /// Everything a search looks through, in one string.
    let searchText: String

    var id: Int64 { point.id }

    init(_ row: PointLibraryRow) {
        let properties = row.point.properties
        point = row.point
        displayName = fieldDisplayPlainText(properties.name)
        hint = properties.hint
        latitude = properties.latitude
        coordinatesText = String(format: "%.4f, %.4f", properties.latitude, properties.longitude)
        usedInCount = row.pointMaps.count
        usedInText = row.pointMaps
            .map { $0.title.isEmpty ? "(untitled)" : $0.title }
            .joined(separator: ", ")
        searchText = [
            displayName,
            properties.hint,
            fieldDisplayPlainText(properties.description),
            fieldDisplayPlainText(properties.source),
            usedInText,
        ].joined(separator: "\n")
    }

    /// Whether the row matches a search: the text anywhere in its name, hint,
    /// description, source or PointMap titles, ignoring case and diacritics.
    /// Empty text matches every row.
    func matches(_ text: String) -> Bool {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return searchText.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// A delete awaiting confirmation: the points and what deleting them takes
/// along, read when the alert opens.
private struct PointDeleteRequest: Identifiable {
    let id = UUID()
    let pointIDs: [Int64]
    /// The one point's name, when there is exactly one.
    let singleName: String?
    let usage: AppDatabase.PointUsage

    var title: String {
        if let singleName {
            return "Delete \u{201C}\(singleName)\u{201D}?"
        }
        return "Delete \(pointIDs.count) points?"
    }

    var message: String {
        let isSingle = pointIDs.count == 1
        guard !usage.isEmpty else {
            return isSingle
                ? "No PointMap uses it. This cannot be undone."
                : "No PointMap uses them. This cannot be undone."
        }
        let subject = isSingle ? "It is" : "They are"
        let maps = usage.pointMapInstanceCount == 1 ? "1 PointMap" : "\(usage.pointMapInstanceCount) PointMaps"
        let queries: String
        switch usage.queryCount {
        case 0: queries = ""
        case 1: queries = ", along with 1 query and its study progress"
        default: queries = ", along with \(usage.queryCount) queries and their study progress"
        }
        return "\(subject) removed from \(maps)\(queries). This cannot be undone."
    }
}

struct ManagePointsWindowView: View {
    let appDatabase: AppDatabase
    @EnvironmentObject private var windowState: ManagePointsWindowState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings

    @State private var rows: [ManagedPointRow] = []
    @State private var selection: Set<Int64> = []
    @State private var sortOrder = [KeyPathComparator(\ManagedPointRow.displayName, comparator: .localizedStandard)]

    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var showsUnusedOnly = false

    @StateObject private var pointFormController = AddPointPopupController()
    @StateObject private var pointMapPickerController = PickerPanelController()
    @State private var deleteRequest: PointDeleteRequest?
    @State private var isDeleteConfirmationPresented = false

    @State private var errorMessage: String?
    @State private var toast: ToastMessage?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Points")
                    .font(.largeTitle)
                    .fontWeight(.semibold)
                Text(countText)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("New Point\u{2026}") {
                    presentNewPointForm()
                }
                .buttonStyle(.borderedProminent)

                TextField(searchPlaceholder, text: $searchText)
                    .solidFocusField()
                    .focused($isSearchFocused)
                    .frame(maxWidth: .infinity)

                Toggle("Unused only", isOn: $showsUnusedOnly)
                    .toggleStyle(.checkbox)
                    .help("Show only the points that are in no PointMap")
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if rows.isEmpty {
                emptyState("You have no points. A point is created here, or from a PointMap\u{2019}s Add Point list.")
            } else if visibleRows.isEmpty {
                emptyState(showsUnusedOnly && trimmedSearchText.isEmpty
                    ? "Every point is in at least one PointMap."
                    : "No points match.")
            } else {
                pointsTable
            }
        }
        .padding(24)
        .frame(minWidth: 680, minHeight: 440)
        .navigationTitle("Manage Points")
        .background {
            ShortcutActionsKeyHandler(shortcutSettings: shortcutSettings, action: .findInList) {
                isSearchFocused = true
            }
        }
        .overlay(alignment: .topTrailing) {
            if let toast {
                ToastView(toast: toast)
                    .padding(.top, 16)
                    .padding(.trailing, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toast)
        .onAppear {
            reload()
        }
        .onChange(of: windowState.requestNonce) { _, _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .memorDidChangeDatabase)) { _ in
            // A point created or edited in a PointMap editor, an MCP write, a
            // PointMap saved or deleted (the "Used in" column).
            reload()
        }
        .onDisappear {
            // The floating panels outlive this view unless closed.
            pointFormController.close()
            pointMapPickerController.close()
        }
        .closesWindowOnEscape()
        .alert(
            deleteRequest?.title ?? "",
            isPresented: $isDeleteConfirmationPresented,
            presenting: deleteRequest
        ) { request in
            Button("Delete", role: .destructive) {
                commitDelete(request)
            }
            Button("Cancel", role: .cancel) {
                deleteRequest = nil
            }
        } message: { request in
            Text(request.message)
        }
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var pointsTable: some View {
        Table(visibleRows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.displayName) { row in
                Text(row.displayName.isEmpty
                    ? AttributedString("(unnamed)")
                    : attributedPointName(row.point.properties.name, lineBreakReplacement: " "))
                    .lineLimit(1)
            }
            .width(min: 160, ideal: 240)

            TableColumn("Hint", value: \.hint) { row in
                Text(row.hint)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 140)

            TableColumn("Coordinates", value: \.latitude) { row in
                Text(row.coordinatesText)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 130, ideal: 150)

            TableColumn("Used in", value: \.usedInCount) { row in
                Text(row.usedInCount == 0 ? "\u{2014}" : row.usedInText)
                    .foregroundStyle(row.usedInCount == 0 ? .secondary : .primary)
                    .lineLimit(1)
                    .help(row.usedInText)
            }
            .width(min: 120, ideal: 220)
        }
        .contextMenu(forSelectionType: Int64.self) { pointIDs in
            if pointIDs.count == 1, let pointID = pointIDs.first {
                Button("Edit\u{2026}") {
                    presentEditPointForm(pointID)
                }
            }
            if !pointIDs.isEmpty {
                Button("Add to PointMap\u{2026}") {
                    presentAddToPointMapPicker(pointIDs)
                }
                Divider()
                Button("Delete\u{2026}", role: .destructive) {
                    requestDelete(pointIDs)
                }
            }
        } primaryAction: { pointIDs in
            if pointIDs.count == 1, let pointID = pointIDs.first {
                presentEditPointForm(pointID)
            }
        }
        .onDeleteCommand {
            requestDelete(selection)
        }
    }

    // MARK: - What the table shows

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleRows: [ManagedPointRow] {
        rows
            .filter { row in
                (!showsUnusedOnly || row.usedInCount == 0) && row.matches(searchText)
            }
            .sorted(using: sortOrder)
    }

    private var searchPlaceholder: String {
        "Search points (\(shortcutSettings.binding(for: .findInList).displayString))"
    }

    private var countText: String {
        let total = rows.count
        let shown = visibleRows.count
        let noun = total == 1 ? "point" : "points"
        if shown == total {
            return "\(total.formatted()) \(noun)"
        }
        return "\(shown.formatted()) of \(total.formatted()) \(noun)"
    }

    private func reload() {
        do {
            rows = try appDatabase.fetchPointLibraryRows().map(ManagedPointRow.init)
            selection.formIntersection(Set(rows.map(\.id)))
            errorMessage = nil
        } catch {
            errorMessage = "Failed to load points: \(error.localizedDescription)"
        }
    }

    private func row(_ pointID: Int64) -> ManagedPointRow? {
        rows.first { $0.id == pointID }
    }

    // MARK: - New / edit

    private func presentNewPointForm() {
        pointFormController.present(
            from: NSApp.keyWindow,
            request: PointFormRequest(title: "New Point", submitTitle: "Create")
        ) { result in
            do {
                let pointID = try appDatabase.createPoint(result.properties)
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                reload()
                selection = [pointID]
                showToast("Created \u{201C}\(fieldDisplayPlainText(result.properties.name))\u{201D}")
                return nil
            } catch {
                return "Couldn\u{2019}t create the point: \(error.localizedDescription)"
            }
        }
    }

    /// The point form on a library point: its shared fields only. Saving
    /// writes the point at once, on every PointMap that shows it.
    private func presentEditPointForm(_ pointID: Int64) {
        guard let row = row(pointID) else { return }
        let properties = row.point.properties
        pointFormController.present(
            from: NSApp.keyWindow,
            request: PointFormRequest(
                title: "Edit Point",
                submitTitle: "Save",
                name: properties.name,
                hint: properties.hint,
                latitude: String(properties.latitude),
                longitude: String(properties.longitude),
                description: properties.description,
                source: properties.source,
                alsoInPointMaps: ((try? appDatabase.fetchPointMapUsages(pointID: pointID)) ?? [])
                    .map { $0.title.isEmpty ? "(untitled)" : $0.title }
            )
        ) { result in
            guard result.properties != properties else { return nil }
            do {
                try appDatabase.updatePoint(id: pointID, result.properties)
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                reload()
                showToast("Saved \u{201C}\(fieldDisplayPlainText(result.properties.name))\u{201D}")
                return nil
            } catch {
                return "Couldn\u{2019}t save the point: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Add to a PointMap

    /// Picks a PointMap for the selected points and attaches them to it at
    /// once (Forward enabled, Reverse off — a new point's defaults). Points
    /// the PointMap already has are left as they are and counted in the
    /// toast.
    private func presentAddToPointMapPicker(_ pointIDs: Set<Int64>) {
        // In table order, so the PointMap lists them the way they read here.
        let orderedIDs = visibleRows.map(\.id).filter(pointIDs.contains)
        guard !orderedIDs.isEmpty else { return }
        let maps = (try? appDatabase.fetchPointMapInstanceList()) ?? []
        pointMapPickerController.present(
            from: NSApp.keyWindow,
            title: orderedIDs.count == 1 ? "Add 1 Point to\u{2026}" : "Add \(orderedIDs.count) Points to\u{2026}",
            placeholder: "Search PointMaps\u{2026}",
            emptyText: maps.isEmpty ? "You have no PointMaps." : "No matching PointMaps.",
            items: maps.map { PickerPanelItem(id: $0.id, title: $0.title.isEmpty ? "(untitled)" : $0.title) }
        ) { target in
            do {
                let result = try appDatabase.attachPoints(pointIDs: orderedIDs, toPointMap: target.id)
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                reload()
                let added = result.attached.count
                let already = result.alreadyThere.count
                var message = "Added \(added) \(added == 1 ? "point" : "points") to \u{201C}\(target.title)\u{201D}."
                if already > 0 {
                    message += " \(already) \(already == 1 ? "was" : "were") already there."
                }
                showToast(message)
            } catch {
                errorMessage = "Failed to add the points: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Delete

    private func requestDelete(_ pointIDs: Set<Int64>) {
        let ids = rows.map(\.id).filter(pointIDs.contains)
        guard !ids.isEmpty else { return }
        do {
            let usage = try appDatabase.fetchPointUsage(pointIDs: ids)
            deleteRequest = PointDeleteRequest(
                pointIDs: ids,
                singleName: ids.count == 1 ? row(ids[0]).map { $0.displayName.isEmpty ? "(unnamed)" : $0.displayName } : nil,
                usage: usage
            )
            isDeleteConfirmationPresented = true
        } catch {
            errorMessage = "Failed to check where the points are used: \(error.localizedDescription)"
        }
    }

    private func commitDelete(_ request: PointDeleteRequest) {
        deleteRequest = nil
        do {
            try appDatabase.deletePoints(ids: request.pointIDs)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            reload()
            if let name = request.singleName {
                showToast("Deleted \u{201C}\(name)\u{201D}")
            } else {
                showToast("Deleted \(request.pointIDs.count) points")
            }
        } catch {
            errorMessage = "Failed to delete: \(error.localizedDescription)"
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toast = ToastMessage(message: message, style: .success)

        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}
