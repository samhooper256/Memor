//
//  SearchWindowView.swift
//  Memor
//
//  The unified "Search" window: one window with three switchable modes —
//  Instances, Queries, and Points & Boundaries — mirroring the ⌘K hyperlink
//  popup's mode switcher (Shift+Tab to cycle).
//

import AppKit
import Combine
import SwiftUI

enum SearchMode: Hashable, CaseIterable {
    case instances
    case queries
    case pointsAndBoundaries

    var next: SearchMode {
        switch self {
        case .instances: return .queries
        case .queries: return .pointsAndBoundaries
        case .pointsAndBoundaries: return .instances
        }
    }
}

@MainActor
final class SearchWindowState: ObservableObject {
    @Published private(set) var requestNonce = UUID()
    // Persists across window open/close (this object lives for the app's
    // lifetime as a @StateObject), but resets to .instances on relaunch.
    @Published var mode: SearchMode = .instances
    @Published private(set) var addToCollection: Collection?
    @Published private(set) var requestedSearchText: String?
    @Published var persistedSearchText: String = ""

    @Published private(set) var latestCollectionsDataChange = UUID()
    @Published private(set) var latestStacksDataChange = UUID()

    /// Opens the window preserving the last-used mode (⌘⇧S).
    func requestOpen() {
        addToCollection = nil
        requestedSearchText = nil
        requestNonce = UUID()
    }

    /// Opens the window forced to Queries mode, preserving the persisted text.
    func requestOpenQueries() {
        addToCollection = nil
        mode = .queries
        requestedSearchText = nil
        requestNonce = UUID()
    }

    /// Opens the window forced to Queries mode with the given text (⌘⌥S with an
    /// active study stack, Stacks row "Search").
    func requestOpen(searchText: String) {
        addToCollection = nil
        mode = .queries
        requestedSearchText = searchText
        requestNonce = UUID()
    }

    /// Opens the window forced to Instances mode in add-to-collection mode.
    func requestOpenForCollection(_ collection: Collection) {
        addToCollection = collection
        mode = .instances
        requestedSearchText = nil
        requestNonce = UUID()
    }

    func notifyCollectionsDataChange() {
        latestCollectionsDataChange = UUID()
    }

    func notifyStacksDataChange() {
        latestStacksDataChange = UUID()
    }
}

struct SearchWindowView: View {
    @EnvironmentObject private var windowState: SearchWindowState
    @EnvironmentObject private var editInstanceWindowState: EditInstanceWindowState
    @EnvironmentObject private var addInstanceWindowState: AddInstanceWindowState
    @EnvironmentObject private var queryPreviewWindowState: QueryPreviewWindowState
    @EnvironmentObject private var stacksPageState: StacksPageState
    @EnvironmentObject private var quickStudyState: QuickStudyState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings
    @EnvironmentObject private var changeTypeWindowState: ChangeTypeWindowState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    let appDatabase: AppDatabase

    @FocusState private var isStackNameFocused: Bool
    @FocusState private var resultsListFocused: Bool

    @State private var searchQuery = ""
    @State private var debouncedSearchQuery = ""
    // Applies to literal text in every mode; persisted across launches.
    @AppStorage("com.sam.Memor.searchCaseSensitive") private var isCaseSensitive = false
    @State private var errorMessage: String?
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchFocusRequest = UUID()
    /// Where the next `searchFocusRequest` leaves the caret: Jump to Search Bar
    /// puts it after the text; opening the window and ⌘F keep the field's own.
    @State private var searchFocusCaret: SearchFieldFocusCaret = .keep

    // Per-mode results.
    @State private var instanceSections: [InstanceSearchSection] = []
    @State private var querySections: [QuerySearchSection] = []
    @State private var mapElementSections: [MapElementSearchSection] = []

    // Selections.
    @State private var selectedInstanceIDs: Set<Int64> = []
    /// Opens the priority picker over the results — from the "Set … Priority…"
    /// menu items and the Open Priority Menu shortcut.
    @State private var priorityPicker = PriorityPickerPresenter()
    @State private var selectedQueryIDs: Set<String> = []
    @State private var selectedMapElementIDs: Set<String> = []

    // Instances mode: add-to-collection + deletion.
    @State private var instanceIDsInCollection: Set<Int64> = []
    @State private var pendingDeletionInstanceIDs: [Int64] = []
    @State private var isDeletionConfirmationPresented = false

    // Queries mode: stacks + reset/delete.
    @State private var isAddStackPopoverPresented = false
    @State private var newStackName = ""
    @State private var isResetDueDatesConfirmationPresented = false
    @State private var isDeleteQueriesConfirmationPresented = false
    @State private var queryIDsPendingReset: Set<String> = []
    @State private var queryIDsPendingDelete: Set<String> = []

    // Both tabs: the "Add to collection…" picker.
    @StateObject private var collectionPickerController = PickerPanelController()

    private var collectionInAddMode: Collection? { windowState.addToCollection }

    private var resultsCount: Int {
        switch windowState.mode {
        case .instances: return instanceSections.reduce(0) { $0 + $1.instances.count }
        case .queries: return querySections.reduce(0) { $0 + $1.queries.count }
        case .pointsAndBoundaries: return mapElementSections.reduce(0) { $0 + $1.elements.count }
        }
    }

    private var selectedCount: Int {
        switch windowState.mode {
        case .instances: return selectedInstanceIDs.count
        case .queries: return selectedQueryIDs.count
        case .pointsAndBoundaries: return selectedMapElementIDs.count
        }
    }

    private var resultsCountText: String {
        let noun = resultsCount == 1 ? "result" : "results"
        var text = "\(resultsCount) \(noun)"
        if selectedCount > 1 {
            text += " — \(selectedCount) selected"
        }
        return text
    }

    private var emptyStateText: String {
        switch windowState.mode {
        case .instances: return "No instances match the current search."
        case .queries: return "No queries match the current search."
        case .pointsAndBoundaries: return "No points or boundaries match the current search."
        }
    }

    private var helpWindowID: String {
        switch windowState.mode {
        case .instances: return "instance-search-help"
        case .queries: return "query-search-help"
        case .pointsAndBoundaries: return "map-element-search-help"
        }
    }

    private var deletionConfirmationTitle: String {
        let count = pendingDeletionInstanceIDs.count
        if count == 1 {
            return "Are you sure you want to delete this instance?"
        } else {
            return "Are you sure you want to delete these \(count) instances?"
        }
    }

    @State private var deletionConfirmationMessage = ""


    private var resetDueDatesCount: Int {
        queryIDsPendingReset.isEmpty ? resultsCount : queryIDsPendingReset.count
    }

    /// A listed instance's type, as the context menu's duplicate item needs
    /// it: the canonical type name, and whether the instance is a person (of
    /// Person or of one of its extensions).
    private typealias InstanceTypeSummary = (typeName: String, isPerson: Bool)

    /// Each listed instance's type, for the context menu's duplicate item.
    private var instanceTypesByID: [Int64: InstanceTypeSummary] {
        var result: [Int64: InstanceTypeSummary] = [:]
        for section in instanceSections {
            for instance in section.instances {
                result[instance.id] = (section.typeName, section.isPerson)
            }
        }
        return result
    }

    /// The context menu's duplicate item title for an instance of `type`, or
    /// nil when the type can't be duplicated (the Add editor doesn't support
    /// PointMap/BoundaryMap). A person is duplicated WITHOUT their
    /// relationships — see InstanceEditorWindowView.applyPersonDuplicationData
    /// for what the copy carries — and the title says so.
    private func duplicateTitle(base: String, type: InstanceTypeSummary) -> String? {
        switch type.typeName {
        case POINTMAP_TYPE_NAME, BOUNDARYMAP_TYPE_NAME: return nil
        default: return type.isPerson ? "\(base) without relationship links" : base
        }
    }

    // When every selected instance belongs to a single convertible type (not a
    // map), returns that type plus the selected ids; otherwise nil. Drives the
    // "Change Type" context-menu item. (A person converts only between Person
    // and its extensions — the Change Type window offers just those.)
    private func convertibleSelection(_ items: Set<Int64>) -> (typeID: Int64, typeName: String, ids: [Int64])? {
        guard !items.isEmpty else { return nil }
        var matchingSections: [InstanceSearchSection] = []
        for section in instanceSections where section.instances.contains(where: { items.contains($0.id) }) {
            matchingSections.append(section)
        }
        guard matchingSections.count == 1, let section = matchingSections.first else { return nil }
        guard section.typeName != POINTMAP_TYPE_NAME,
              section.typeName != BOUNDARYMAP_TYPE_NAME else { return nil }
        let ids = section.instances.map(\.id).filter { items.contains($0) }
        return (section.typeID, section.typeName, ids)
    }

    /// The type of each instance behind the Queries results (Person built-in
    /// rows sit in their type's section, so they resolve too).
    private var queryInstanceTypesByID: [Int64: InstanceTypeSummary] {
        var result: [Int64: InstanceTypeSummary] = [:]
        for section in querySections {
            for query in section.queries {
                result[query.instanceID] = (section.typeName, section.isPerson)
            }
        }
        return result
    }

    // MARK: - Copy search query

    // Above this many selected rows the copy-search-query item grays out
    // instead of building an unwieldy `id:… OR id:…` expression.
    private static let copySearchQuerySelectionLimit = 100

    /// The "Copy search query for X instances/queries" context-menu item.
    /// `selectionCount` is the number of selected rows (what the label and the
    /// limit go by); `instanceIDs` are the instances the copied query matches —
    /// on the Queries tab several selected queries can share one instance.
    @ViewBuilder
    private func copySearchQueryButton(
        selectionCount: Int,
        noun: String,
        instanceIDs: Set<Int64>
    ) -> some View {
        if selectionCount > Self.copySearchQuerySelectionLimit {
            Button("Copy search query (too many selected)") {}
                .disabled(true)
        } else {
            let nounText = selectionCount == 1 ? noun : (noun == "query" ? "queries" : "\(noun)s")
            Button("Copy search query for \(selectionCount) \(nounText)") {
                let query = instanceIDs.sorted().map { "id:\($0)" }.joined(separator: " OR ")
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(query, forType: .string)
            }
        }
    }

    /// Instance ids behind the selected Queries-tab rows. Resolved through
    /// querySections' QuerySearchResult values (not by parsing the string row
    /// ids), so Person built-ins ("p:…" ids) and map queries resolve too.
    private func queryInstanceIDs(forSelectedQueryIDs items: Set<String>) -> Set<Int64> {
        var ids: Set<Int64> = []
        for section in querySections {
            for query in section.queries where items.contains(query.id) {
                ids.insert(query.instanceID)
            }
        }
        return ids
    }

    // MARK: - Add to / remove from collection

    /// Opens the collection picker for "Add to collection…". Every collection
    /// is listed, unfiltered by the selection's current memberships — adds
    /// skip instances already in the collection. Typed text that names no
    /// collection is offered as "Create collection …" below the list, like the
    /// Person editor's "Create office …": the new collection gets the
    /// instances.
    private func presentAddToCollectionPicker(instanceIDs: Set<Int64>) {
        guard !instanceIDs.isEmpty else { return }
        let collections = (try? appDatabase.fetchCollections()) ?? []
        let count = instanceIDs.count
        let noun = count == 1 ? "Instance" : "Instances"
        collectionPickerController.present(
            from: NSApp.keyWindow,
            title: "Add \(count) \(noun) to…",
            placeholder: "Search collections…",
            emptyText: "No matching collections.",
            items: collections.map { PickerPanelItem(id: $0.id, title: $0.name) },
            createRow: PickerPanelCreateRow(
                title: { "Create collection \u{201C}\($0)\u{201D}" },
                create: { createCollection(named: $0, adding: instanceIDs) }
            )
        ) { collection in
            Task {
                await applyCollectionMembership(
                    instanceIDs: instanceIDs,
                    collectionID: collection.id,
                    adding: true
                )
            }
        }
    }

    /// The picker's "Create collection …" row: creates the collection at once
    /// and adds the instances to it. Returns the reason when the name is
    /// refused (the picker shows it and stays open), nil once the collection
    /// exists. Same name rules as Add Collection on the Collections page.
    private func createCollection(named name: String, adding instanceIDs: Set<Int64>) -> String? {
        if AppDatabase.nameStartsWithDigit(name) {
            return "A collection name cannot start with a digit."
        }
        let collection: Collection
        do {
            collection = try appDatabase.createCollection(name: name)
        } catch {
            return "Failed to create collection."
        }
        Task {
            let didAdd = await applyCollectionMembership(
                instanceIDs: instanceIDs,
                collectionID: collection.id,
                adding: true
            )
            if !didAdd {
                // The add announces its own write; when it fails the new
                // (empty) collection still has to reach the pages listing them.
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                windowState.notifyCollectionsDataChange()
            }
        }
        return nil
    }

    /// The "Remove from collection" submenu: every collection holding at least
    /// one of `instanceIDs`, prefixed "ꪜ" when it holds all of them and "—"
    /// when only some (then two spaces). Choosing one removes every given instance from it
    /// (non-members are no-ops). Disabled when none are in any collection.
    @ViewBuilder
    private func removeFromCollectionSubmenu(instanceIDs: Set<Int64>) -> some View {
        let memberships = (try? appDatabase.fetchCollectionMemberships(forInstanceIDs: instanceIDs)) ?? []
        Menu("Remove from collection") {
            ForEach(memberships) { membership in
                let prefix = membership.memberCount >= instanceIDs.count ? "ꪜ" : "—"
                Button("\(prefix)  \(membership.name)") {
                    Task {
                        await applyCollectionMembership(
                            instanceIDs: instanceIDs,
                            collectionID: membership.id,
                            adding: false
                        )
                    }
                }
            }
        }
        .disabled(memberships.isEmpty)
    }

    /// Returns whether the change was written.
    @MainActor
    @discardableResult
    private func applyCollectionMembership(instanceIDs: Set<Int64>, collectionID: Int64, adding: Bool) async -> Bool {
        do {
            if adding {
                try appDatabase.addInstances(Array(instanceIDs), toCollectionID: collectionID)
            } else {
                try appDatabase.removeInstances(Array(instanceIDs), fromCollectionID: collectionID)
            }
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            windowState.notifyCollectionsDataChange()
            if collectionInAddMode != nil {
                await loadCollectionMembershipIfNeeded()
            }
            // Membership edits can change what a collection:-based search matches.
            await runSearch(for: debouncedSearchQuery)
            errorMessage = nil
            return true
        } catch {
            errorMessage = adding ? "Failed to add to collection." : "Failed to remove from collection."
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            content
                .background { PriorityPickerAnchor(presenter: priorityPicker) }

            if windowState.mode == .queries {
                Divider()
                queriesFooter
            }
        }
        .frame(minWidth: 560, minHeight: 520)
        .background(SearchWindowKeyHandler(
            onBacktab: { cycleMode() },
            onSelectMode: { selectMode($0) },
            onEscape: { dismiss() }
        ))
        .background {
            ShortcutActionsKeyHandler(shortcutSettings: shortcutSettings, action: .findInList) {
                searchFocusCaret = .keep
                searchFocusRequest = UUID()
            }
        }
        .background {
            // Jump to Search Bar (⌘S by default): focus the box from anywhere in
            // the window — the results list included — with the caret after
            // the text, ready to extend the search.
            ShortcutActionsKeyHandler(shortcutSettings: shortcutSettings, handlers: [
                (.searchFocusSearchBar, {
                    searchFocusCaret = .end
                    searchFocusRequest = UUID()
                }),
                // The instance editor's Open Priority Menu key (⌘/ by
                // default) opens the picker for the selection's instances.
                (.editorOpenPriorityMenu, { presentPriorityPickerForSelection() }),
            ])
        }
        .task {
            await resetAndFocusSearch()
        }
        .task(id: debouncedSearchQuery) {
            await runSearch(for: debouncedSearchQuery)
        }
        .onChange(of: searchQuery) { _, newValue in
            windowState.persistedSearchText = newValue
            scheduleDebouncedSearch(for: newValue)
        }
        .onChange(of: windowState.requestNonce) { _, _ in
            Task { await resetAndFocusSearch() }
        }
        .onChange(of: windowState.mode) { _, _ in
            // A picker opened for the previous mode's selection goes with it.
            PriorityPopupController.shared.dismissIfPresented()
            clearSelections()
            Task { await runSearch(for: debouncedSearchQuery) }
        }
        .onChange(of: changeTypeWindowState.conversionNonce) { _, _ in
            Task { await runSearch(for: debouncedSearchQuery) }
        }
        .onChange(of: instanceSections) { _, newSections in
            let ids = Set(newSections.flatMap { $0.instances.map(\.id) })
            selectedInstanceIDs = selectedInstanceIDs.intersection(ids)
        }
        .onChange(of: querySections) { _, newSections in
            let ids = Set(newSections.flatMap { $0.queries.map(\.id) })
            selectedQueryIDs = selectedQueryIDs.intersection(ids)
        }
        .onChange(of: mapElementSections) { _, newSections in
            let ids = Set(newSections.flatMap { $0.elements.map(\.id) })
            selectedMapElementIDs = selectedMapElementIDs.intersection(ids)
        }
        .onChange(of: isAddStackPopoverPresented) { _, isPresented in
            if isPresented { selectedQueryIDs = [] }
        }
        .onDisappear {
            debounceTask?.cancel()
            // The floating picker panel outlives the view subtree unless
            // closed explicitly.
            collectionPickerController.close()
        }
        .onExitCommand {
            dismiss()
        }
        .alert(
            deletionConfirmationTitle,
            isPresented: $isDeletionConfirmationPresented
        ) {
            Button("Delete", role: .destructive) {
                confirmPendingDeletion()
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionConfirmationMessage)
        }
        .alert(
            "Are you sure you want to reset the due dates for \(resetDueDatesCount) \(resetDueDatesCount == 1 ? "query" : "queries")?",
            isPresented: $isResetDueDatesConfirmationPresented
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Reset") {
                Task { await resetDueDates() }
            }
        } message: {
            Text("This action is irreversible.")
        }
        .alert(
            "Are you sure you want to delete \(queryIDsPendingDelete.count) \(queryIDsPendingDelete.count == 1 ? "query" : "queries")?",
            isPresented: $isDeleteQueriesConfirmationPresented
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { await deleteQueries() }
            }
        } message: {
            Text("The selected queries will be disabled, but their associated instances will not be deleted. This action is irreversible.")
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if collectionInAddMode == nil {
                modeSwitcher
            }

            HStack(spacing: 8) {
                SearchQueryTextField(
                    searchFieldPlaceholder,
                    text: $searchQuery,
                    focusRequest: searchFocusRequest,
                    focusCaret: searchFocusCaret,
                    highlightsNoQueries: windowState.mode == .instances,
                    // Points & Boundaries rejects every completable component.
                    autocomplete: windowState.mode == .pointsAndBoundaries ? nil : SearchAutocompleteProvider(appDatabase: appDatabase),
                    onFocusChange: { isFocused in
                        if isFocused { clearSelections() }
                    },
                    onBacktab: { cycleMode() },
                    onMoveDown: { moveFocusToResults() }
                )
                .searchCodeEditorStyle()

                HelpWindowButton(windowID: helpWindowID, tooltip: "Show search syntax help")
            }

            HStack(spacing: 12) {
                Toggle("Case sensitive", isOn: $isCaseSensitive)
                    .toggleStyle(.checkbox)
                    .onChange(of: isCaseSensitive) { _, _ in
                        rerunCurrentSearch()
                    }

                Button {
                    rerunCurrentSearch()
                } label: {
                    Label {
                        ShortcutLabel(title: "Refresh", action: .searchRefresh)
                    } icon: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .shortcut(.searchRefresh, settings: shortcutSettings)
                .help("Run the search again")
            }

            if let collection = collectionInAddMode {
                Text("Adding instances to \(collection.name)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text(resultsCountText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .background(.bar)
    }

    private var searchFieldPlaceholder: String {
        let base: String
        switch windowState.mode {
        case .instances: base = "Search instances"
        case .queries: base = "Search queries"
        case .pointsAndBoundaries: base = "Search points and boundaries"
        }
        return "\(base) (\(shortcutSettings.binding(for: .findInList).displayString))"
    }

    private var modeSwitcher: some View {
        HStack(spacing: 6) {
            Text("Searching:")
                .font(.caption)
                .foregroundStyle(.secondary)

            modeChip(label: "Instances", mode: .instances, color: .blue)
            modeChip(label: "Queries", mode: .queries, color: Color(nsColor: .magenta))
            modeChip(label: "Points & Boundaries", mode: .pointsAndBoundaries, color: .yellow)

            Text("(Shift+Tab, ⌘1–⌘3)")
                .font(.caption)
                .foregroundStyle(.gray)

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func modeChip(label: String, mode: SearchMode, color: Color) -> some View {
        let isSelected = windowState.mode == mode
        Button {
            selectMode(mode)
        } label: {
            Text(label)
                .font(.caption)
                .bold()
                .foregroundStyle(isSelected ? Color.white : color)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isSelected ? color : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let errorMessage {
            Text(errorMessage)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(24)
        } else if resultsCount == 0 {
            Text(emptyStateText)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(24)
        } else {
            switch windowState.mode {
            case .instances: instancesList
            case .queries: queriesList
            case .pointsAndBoundaries: mapElementsList
            }
        }
    }

    private var instancesList: some View {
        List(selection: $selectedInstanceIDs) {
            // Identify sections by name (String), NOT by their Int64 typeID:
            // with a Set<Int64> selection, ⌘A (Select All) otherwise injects the
            // sections' Int64 ids into the selection, inflating the count with
            // phantom ids (any typeID not coinciding with a real instance id).
            ForEach(instanceSections, id: \.typeName) { section in
                Section(section.typeName) {
                    ForEach(section.instances) { instance in
                        InstanceSearchRowView(
                            instance: instance,
                            isSelectableForCollection: collectionInAddMode != nil,
                            isInCollection: instanceIDsInCollection.contains(instance.id),
                            onSelectionChange: { isSelected in
                                Task { await setMembership(isSelected, for: instance.id) }
                            }
                        )
                        .tag(instance.id)
                    }
                }
            }
        }
        .listStyle(.inset)
        .focused($resultsListFocused)
        .contextMenu(forSelectionType: Int64.self) { items in
            if items.count == 1, let instanceID = items.first {
                Button("Edit") {
                    editInstanceWindowState.requestOpen(instanceID: instanceID)
                    openWindow(id: "edit-instance")
                }
            }
            if items.count == 1,
               let instanceID = items.first,
               let type = instanceTypesByID[instanceID],
               let title = duplicateTitle(base: "Duplicate", type: type) {
                Button(title) {
                    addInstanceWindowState.requestOpenForDuplication(sourceInstanceID: instanceID)
                    openWindow(id: "add-instance")
                }
            }
            if items.count == 1, let instanceID = items.first {
                Button("Copy ID") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString("\(instanceID)", forType: .string)
                }
            }
            if !items.isEmpty {
                copySearchQueryButton(
                    selectionCount: items.count,
                    noun: "instance",
                    instanceIDs: items
                )
                Button("Add to collection…") {
                    presentAddToCollectionPicker(instanceIDs: items)
                }
                removeFromCollectionSubmenu(instanceIDs: items)
                // Opens the priority picker (the one the editor's badge drops
                // down) where the menu was — not a submenu of numbers.
                Button("Set Priority…") {
                    presentInstancePriorityPicker(for: items, atPointer: true)
                }
            }
            if let selection = convertibleSelection(items) {
                Button("Change Type") {
                    changeTypeWindowState.requestOpen(instanceIDs: selection.ids, sourceTypeID: selection.typeID)
                    openWindow(id: "change-type")
                }
            }
            if !items.isEmpty {
                Divider()
                Button("Delete", role: .destructive) {
                    promptToDeleteInstances(items)
                }
            }
        } primaryAction: { clickedIDs in
            guard let instanceID = clickedIDs.first else { return }
            editInstanceWindowState.requestOpen(instanceID: instanceID)
            openWindow(id: "edit-instance")
        }
        .onDeleteCommand {
            promptToDeleteInstances(selectedInstanceIDs)
        }
    }

    private var queriesList: some View {
        List(selection: $selectedQueryIDs) {
            ForEach(querySections) { section in
                Section(section.typeName) {
                    ForEach(section.queries) { query in
                        QuerySearchRowView(query: query)
                            .tag(query.id)
                    }
                }
            }
        }
        .listStyle(.inset)
        .focused($resultsListFocused)
        .contextMenu(forSelectionType: String.self) { items in
            // Resolved through querySections like primaryAction, so Person
            // built-in rows ("p:…" ids) get the instance items too.
            if items.count == 1,
               let queryID = items.first,
               let instanceID = queryInstanceIDs(forSelectedQueryIDs: [queryID]).first {
                // Preview needs a query_type row: a standard id is
                // "instance:queryType…"; built-in and map rows have none.
                let idParts = queryID.split(separator: ":")
                if idParts.count >= 2, Int64(idParts[0]) != nil, let queryTypeID = Int64(idParts[1]) {
                    Button("Preview") {
                        queryPreviewWindowState.requestOpen(instanceID: instanceID, queryTypeID: queryTypeID)
                        openWindow(id: "query-preview")
                    }
                }
                Button("Edit Instance") {
                    editInstanceWindowState.requestOpen(instanceID: instanceID)
                    openWindow(id: "edit-instance")
                }
                if let type = queryInstanceTypesByID[instanceID],
                   let title = duplicateTitle(base: "Duplicate instance", type: type) {
                    Button(title) {
                        addInstanceWindowState.requestOpenForDuplication(sourceInstanceID: instanceID)
                        openWindow(id: "add-instance")
                    }
                }
                Divider()
            }
            if !items.isEmpty {
                copySearchQueryButton(
                    selectionCount: items.count,
                    noun: "query",
                    instanceIDs: queryInstanceIDs(forSelectedQueryIDs: items)
                )
                Button("Add to collection…") {
                    presentAddToCollectionPicker(instanceIDs: queryInstanceIDs(forSelectedQueryIDs: items))
                }
                removeFromCollectionSubmenu(instanceIDs: queryInstanceIDs(forSelectedQueryIDs: items))
                Divider()
                // A query's own priority and its instance's are separate
                // settings (the higher one wins in Study), so both are
                // offered; each opens the priority picker where the menu was.
                Button(items.count == 1 ? "Set Query Priority…" : "Set Query Priorities…") {
                    presentQueryPriorityPicker(forQueryIDs: items, atPointer: true)
                }
                Button("Set Instance Priority…") {
                    presentInstancePriorityPicker(
                        for: queryInstanceIDs(forSelectedQueryIDs: items),
                        atPointer: true
                    )
                }
                Divider()
                Button(items.count == 1 ? "Reset Due Date" : "Reset Due Dates") {
                    queryIDsPendingReset = items
                    isResetDueDatesConfirmationPresented = true
                }
                Button(items.count == 1 ? "Delete Query" : "Delete Queries", role: .destructive) {
                    queryIDsPendingDelete = items
                    isDeleteQueriesConfirmationPresented = true
                }
            }
        } primaryAction: { clickedIDs in
            // Resolve through querySections (not by parsing the string row id)
            // so Person built-in rows ("p:…" ids) open their instance too.
            guard let queryID = clickedIDs.first,
                  let instanceID = queryInstanceIDs(forSelectedQueryIDs: [queryID]).first else { return }
            editInstanceWindowState.requestOpen(instanceID: instanceID)
            openWindow(id: "edit-instance")
        }
    }

    private var mapElementsList: some View {
        List(selection: $selectedMapElementIDs) {
            ForEach(mapElementSections) { section in
                Section(section.typeName) {
                    ForEach(section.elements) { element in
                        MapElementSearchRowView(element: element)
                            .tag(element.id)
                    }
                }
            }
        }
        .listStyle(.inset)
        .focused($resultsListFocused)
        .contextMenu(forSelectionType: String.self) { _ in
            // No actions in Points & Boundaries mode.
        } primaryAction: { clickedIDs in
            guard let id = clickedIDs.first, let element = mapElement(forID: id) else { return }
            openMapElementEditor(element)
        }
    }

    private var queriesFooter: some View {
        HStack {
            Button {
                queryIDsPendingReset = selectedQueryIDs
                isResetDueDatesConfirmationPresented = true
            } label: {
                ShortcutLabel(title: "Reset Due Dates", action: .searchResetDueDates)
            }
            .buttonStyle(.bordered)
            .shortcut(.searchResetDueDates, settings: shortcutSettings)

            Spacer()

            Button("Quick Study this search") {
                quickStudyState.request(searchText: searchQuery)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .help("Study the queries in this search without making a new Stack.")

            Button("Add Stack with this search") {
                newStackName = ""
                isAddStackPopoverPresented = true
            }
            .buttonStyle(.borderedProminent)
            .popover(isPresented: $isAddStackPopoverPresented, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Add Stack")
                        .font(.headline)

                    TextField("Stack Name", text: $newStackName)
                        .solidFocusField()
                        .focused($isStackNameFocused)
                        .onSubmit {
                            Task { await addStack() }
                        }

                    HStack {
                        Spacer()

                        Button("Cancel") {
                            isAddStackPopoverPresented = false
                        }

                        Button("Add") {
                            Task { await addStack() }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(newStackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
                .frame(width: 280)
                .onAppear {
                    DispatchQueue.main.async { isStackNameFocused = true }
                }
            }
        }
        .padding(24)
        .background(.bar)
    }

    // MARK: - Mode switching

    private func cycleMode() {
        guard collectionInAddMode == nil else { return }
        windowState.mode = windowState.mode.next
    }

    /// ⌘1/⌘2/⌘3: jump straight to a mode (same add-to-collection lock as cycling).
    private func selectMode(_ mode: SearchMode) {
        guard collectionInAddMode == nil, windowState.mode != mode else { return }
        windowState.mode = mode
    }

    private func clearSelections() {
        selectedInstanceIDs = []
        selectedQueryIDs = []
        selectedMapElementIDs = []
    }

    // Down arrow from the focused search box: highlight the first result and move focus
    // to the results list. No-op (search box keeps focus) when there are no results.
    private func moveFocusToResults() {
        switch windowState.mode {
        case .instances:
            guard let firstID = instanceSections.first?.instances.first?.id else { return }
            selectedInstanceIDs = [firstID]
        case .queries:
            guard let firstID = querySections.first?.queries.first?.id else { return }
            selectedQueryIDs = [firstID]
        case .pointsAndBoundaries:
            guard let firstID = mapElementSections.first?.elements.first?.id else { return }
            selectedMapElementIDs = [firstID]
        }
        resultsListFocused = true
    }

    // MARK: - Search

    @MainActor
    private func resetAndFocusSearch() async {
        debounceTask?.cancel()
        let initialText = windowState.requestedSearchText ?? windowState.persistedSearchText
        searchQuery = initialText
        debouncedSearchQuery = initialText
        searchFocusCaret = .keep
        searchFocusRequest = UUID()
        await loadCollectionMembershipIfNeeded()
        await runSearch(for: initialText)
    }

    private func scheduleDebouncedSearch(for query: String) {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await MainActor.run { debouncedSearchQuery = query }
        }
    }

    /// Re-runs what is in the box right now, skipping any pending debounce
    /// (the Case sensitive toggle and the Refresh button).
    private func rerunCurrentSearch() {
        debounceTask?.cancel()
        debouncedSearchQuery = searchQuery
        Task { await runSearch(for: searchQuery) }
    }

    @MainActor
    private func runSearch(for query: String) async {
        do {
            switch windowState.mode {
            case .instances:
                instanceSections = try appDatabase.searchInstances(query: query, caseSensitive: isCaseSensitive)
            case .queries:
                querySections = try appDatabase.searchQueries(query: query, caseSensitive: isCaseSensitive)
            case .pointsAndBoundaries:
                mapElementSections = try appDatabase.searchMapElements(query: query, caseSensitive: isCaseSensitive)
            }
            errorMessage = nil
        } catch {
            instanceSections = []
            querySections = []
            mapElementSections = []
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Instances mode

    @MainActor
    private func loadCollectionMembershipIfNeeded() async {
        guard let collection = collectionInAddMode else {
            instanceIDsInCollection = []
            return
        }
        do {
            instanceIDsInCollection = try appDatabase.fetchInstanceIDs(inCollectionID: collection.id)
            errorMessage = nil
        } catch {
            instanceIDsInCollection = []
            errorMessage = "Failed to load collection membership."
        }
    }

    @MainActor
    private func setMembership(_ isMember: Bool, for instanceID: Int64) async {
        guard let collection = collectionInAddMode else { return }
        do {
            if isMember {
                try appDatabase.addInstance(instanceID, toCollectionID: collection.id)
                instanceIDsInCollection.insert(instanceID)
                // Joining may raise the instance's priority to the
                // collection's default — Study and Stacks must refresh.
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            } else {
                try appDatabase.removeInstance(instanceID, fromCollectionID: collection.id)
                instanceIDsInCollection.remove(instanceID)
            }
            windowState.notifyCollectionsDataChange()
            errorMessage = nil
        } catch {
            errorMessage = isMember
                ? "Failed to add instance to collection."
                : "Failed to remove instance from collection."
        }
    }

    private func promptToDeleteInstances(_ instanceIDs: Set<Int64>) {
        guard !instanceIDs.isEmpty else { return }
        pendingDeletionInstanceIDs = Array(instanceIDs)
        // Computed once here, not in the alert body — the message runs a DB
        // query, and alert closures re-evaluate on every body render.
        deletionConfirmationMessage = personDeletionConsequencesMessage(
            appDatabase: appDatabase,
            pendingInstanceIDs: pendingDeletionInstanceIDs
        )
        isDeletionConfirmationPresented = true
    }

    @MainActor
    private func deleteInstances(_ instanceIDsToDelete: [Int64]) async {
        guard !instanceIDsToDelete.isEmpty else { return }
        var deletedAny = false
        do {
            let shouldNotifyCollectionChange = collectionInAddMode != nil
            for instanceID in instanceIDsToDelete {
                try appDatabase.deleteInstance(instanceID: instanceID)
                deletedAny = true
            }
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            windowState.notifyCollectionsDataChange()
            if shouldNotifyCollectionChange {
                await loadCollectionMembershipIfNeeded()
            }
            selectedInstanceIDs = []
            pendingDeletionInstanceIDs = []
            isDeletionConfirmationPresented = false
            await runSearch(for: debouncedSearchQuery)
            errorMessage = nil
        } catch {
            // A mid-batch failure still deleted the earlier instances.
            if deletedAny {
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                windowState.notifyCollectionsDataChange()
            }
            pendingDeletionInstanceIDs = []
            isDeletionConfirmationPresented = false
            errorMessage = "Failed to delete instance."
        }
    }

    private func confirmPendingDeletion() {
        let instanceIDsToDelete = pendingDeletionInstanceIDs
        Task { await deleteInstances(instanceIDsToDelete) }
    }

    // MARK: - Queries mode

    /// Builds reset/disable targets from selected query result rows, deriving the
    /// table (standard / point / boundary) from each row's section and the
    /// direction from the row's `isReverse`. When `ids` is nil, targets every
    /// displayed result.
    private func collectQueryTargets(selecting ids: Set<String>?) -> [QueryTarget] {
        querySections.flatMap { section in
            section.queries
                .filter { ids == nil || ids!.contains($0.id) }
                .map { $0.queryTarget(sectionTypeName: section.typeName) }
        }
    }

    @MainActor
    private func addStack() async {
        let trimmedStackName = newStackName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStackName.isEmpty else { return }
        do {
            let stack = try appDatabase.createStack(name: trimmedStackName, search: searchQuery)
            try await stacksPageState.refreshQueryCounts(for: stack, appDatabase: appDatabase)
            windowState.notifyStacksDataChange()
            isAddStackPopoverPresented = false
            dismiss()
        } catch {
            errorMessage = "Failed to add stack."
        }
    }

    @MainActor
    private func resetDueDates() async {
        let targets = collectQueryTargets(selecting: queryIDsPendingReset.isEmpty ? nil : queryIDsPendingReset)
        do {
            try appDatabase.resetQueryDueDates(targets: targets)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            await runSearch(for: debouncedSearchQuery)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to reset due dates."
        }
    }

    /// Sets the stored priority of the selected query rows (instance
    /// priorities are untouched).
    @MainActor
    private func setQueryPriority(_ priority: Int, forQueryIDs ids: Set<String>) {
        let targets = collectQueryTargets(selecting: ids)
        guard !targets.isEmpty else { return }
        do {
            try appDatabase.setQueryPriority(targets: targets, priority: priority)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to set priority."
        }
    }

    /// Opens the priority picker for these instances' own priority: where the
    /// pointer is (a "Set Priority…" menu item) or centered over the results
    /// (the Open Priority Menu shortcut, which also closes it again). Their
    /// shared priority is checked; a pick is applied at once.
    @MainActor
    private func presentInstancePriorityPicker(for instanceIDs: Set<Int64>, atPointer: Bool) {
        guard !instanceIDs.isEmpty else { return }
        priorityPicker.present(
            atPointer: atPointer,
            title: PriorityPickerPresenter.title(count: instanceIDs.count, singular: "Instance", plural: "Instances"),
            currentPriority: appDatabase.fetchSharedInstancePriority(instanceIDs: instanceIDs)
        ) { priority in
            setInstancePriority(priority, for: instanceIDs)
        }
    }

    /// Opens the priority picker for the selected queries' OWN priority: where
    /// the pointer is (the Queries menu's "Set Query Priority…") or centered
    /// over the results (the Open Priority Menu shortcut, which also closes
    /// it again). Their shared priority is checked; a pick is applied at once.
    @MainActor
    private func presentQueryPriorityPicker(forQueryIDs ids: Set<String>, atPointer: Bool) {
        let targets = collectQueryTargets(selecting: ids)
        guard !targets.isEmpty else { return }
        priorityPicker.present(
            atPointer: atPointer,
            title: PriorityPickerPresenter.title(count: targets.count, singular: "Query", plural: "Queries"),
            currentPriority: appDatabase.fetchSharedQueryPriority(targets: targets)
        ) { priority in
            setQueryPriority(priority, forQueryIDs: ids)
        }
    }

    /// The Open Priority Menu shortcut (⌘/ by default): the picker for what
    /// is selected — the selected instances' priority in Instances mode, the
    /// selected queries' OWN priority in Queries mode (their instances'
    /// priority stays on the right-click menu's "Set Instance Priority…").
    /// Nothing happens with no selection, or in Points & Boundaries mode,
    /// whose rows have no priority.
    @MainActor
    private func presentPriorityPickerForSelection() {
        switch windowState.mode {
        case .instances:
            presentInstancePriorityPicker(for: selectedInstanceIDs, atPointer: false)
        case .queries:
            presentQueryPriorityPicker(forQueryIDs: selectedQueryIDs, atPointer: false)
        case .pointsAndBoundaries:
            break
        }
    }

    /// Sets the instances' own priority (their queries' stored priorities are
    /// untouched). Shared by Instances mode and Queries mode.
    @MainActor
    private func setInstancePriority(_ priority: Int, for instanceIDs: Set<Int64>) {
        guard !instanceIDs.isEmpty else { return }
        do {
            try appDatabase.setInstancePriority(instanceIDs: instanceIDs, priority: priority)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to set priority."
        }
    }

    @MainActor
    private func deleteQueries() async {
        let targets = collectQueryTargets(selecting: queryIDsPendingDelete)
        guard !targets.isEmpty else { return }
        do {
            try appDatabase.disableQueries(targets: targets)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            await runSearch(for: debouncedSearchQuery)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to delete queries."
        }
    }

    // MARK: - Points & Boundaries mode

    private func mapElement(forID id: String) -> MapElementSearchResult? {
        for section in mapElementSections {
            if let element = section.elements.first(where: { $0.id == id }) {
                return element
            }
        }
        return nil
    }

    private func openMapElementEditor(_ element: MapElementSearchResult) {
        switch element.kind {
        case .point:
            editInstanceWindowState.requestOpen(instanceID: element.instanceID, autoEditAttachmentID: element.elementID)
        case .boundary:
            editInstanceWindowState.requestOpen(instanceID: element.instanceID)
        }
        openWindow(id: "edit-instance")
    }
}

extension View {
    func searchCodeEditorStyle() -> some View {
        self
            .font(.system(.body, design: .monospaced))
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(height: 34)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            }
    }
}

private struct InstanceSearchRowView: View {
    let instance: InstanceSearchResult
    let isSelectableForCollection: Bool
    let isInCollection: Bool
    let onSelectionChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if isSelectableForCollection {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { isInCollection },
                        set: { onSelectionChange($0) }
                    )
                )
                .toggleStyle(.checkbox)
                .labelsHidden()
            }

            Text(formatFieldDisplayValue(instance.displayValue))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct QuerySearchRowView: View {
    let query: QuerySearchResult

    var body: some View {
        HStack(spacing: 8) {
            Text(formatFieldDisplayValue(query.displayValue))
                .foregroundStyle(.primary)

            Text(query.queryTypeName)
                .foregroundStyle(Color(nsColor: .magenta))

            Spacer(minLength: 0)
        }
    }
}

private struct MapElementSearchRowView: View {
    let element: MapElementSearchResult

    var body: some View {
        HStack(spacing: 8) {
            Text(formatFieldDisplayValue(element.displayValue))
                .foregroundStyle(.primary)

            Text(element.elementName)
                .foregroundStyle(.yellow)

            Spacer(minLength: 0)
        }
    }
}

/// Captures Shift+Tab (cycle search modes), ⌘1/⌘2/⌘3 (jump to Instances /
/// Queries / Points & Boundaries — non-customizable, like the Add Instance
/// window's ⌘1–⌘9; consumed here, so the main window's Go to Tab commands
/// don't also run) and Escape (close the window) at the window level, so
/// they work regardless of whether focus is in the search
/// field or the results list. Escape can't rely on .onExitCommand alone here:
/// the search field's NSTextView consumes Escape (as complete:) before the
/// cancel action reaches SwiftUI. Popovers, alert sheets, and the collection
/// picker panel are separate key windows, so their Escape handling is untouched.
private struct SearchWindowKeyHandler: NSViewRepresentable {
    let onBacktab: () -> Void
    let onSelectMode: (SearchMode) -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onBacktab = onBacktab
        view.onSelectMode = onSelectMode
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onBacktab = onBacktab
        nsView.onSelectMode = onSelectMode
        nsView.onEscape = onEscape
    }

    final class MonitorView: WindowEventMonitorView {
        var onBacktab: (() -> Void)?
        var onSelectMode: ((SearchMode) -> Void)?
        var onEscape: (() -> Void)?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            // Tab keyCode 48 with Shift = Shift+Tab.
            if event.keyCode == 48, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift {
                onBacktab?()
                return nil
            }
            // ⌘1/⌘2/⌘3 by character, so the keypad and any layout's
            // digit row work (the keypad adds .numericPad).
            let modifiers = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.numericPad, .capsLock])
            if modifiers == .command, !event.isARepeat {
                let mode: SearchMode? = switch event.charactersIgnoringModifiers {
                case "1": .instances
                case "2": .queries
                case "3": .pointsAndBoundaries
                default: nil
                }
                if let mode {
                    onSelectMode?(mode)
                    return nil
                }
            }
            if event.isEscapeKey {
                // The priority picker claims Escape first (this monitor runs
                // before the picker's own), then an open completion popup
                // (it runs before the field sees the key, too).
                if PriorityPopupController.shared.dismissIfPresented() { return nil }
                if SearchAutocompleteController.dismissActivePopup() { return nil }
                onEscape?()
                return nil
            }
            return event
        }
    }
}
