//
//  InstancesPageView.swift
//  Memor
//
//  Instances page: sidebar of types, table of instances, and key commands.
//

import AppKit
import SwiftUI

struct InstancesPageView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var addInstanceWindowState: AddInstanceWindowState
    @EnvironmentObject private var editInstanceWindowState: EditInstanceWindowState
    @EnvironmentObject private var navigationState: AppNavigationState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings

    let appDatabase: AppDatabase
    @ObservedObject var pageState: InstancesPageState

    @StateObject private var typePickerController = TypePickerController()
    @StateObject private var officeQueryPickerController = PickerPanelController()
    @State private var selectedTypeID: Int64?
    @State private var types: [FlashcardType] = []
    @State private var pageData: TypeInstancesPageData?
    @State private var errorMessage: String?
    @State private var selectedInstanceIDs = Set<Int64>()
    /// Opens the priority picker over the instances table — from the table's
    /// "Set Priority…" menu item and the Open Priority Menu shortcut.
    @State private var priorityPicker = PriorityPickerPresenter()
    /// The instances table's keyboard focus — set by ↓ in the search box.
    @FocusState private var isInstancesTableFocused: Bool
    @State private var pendingDeletionInstanceIDs: [Int64] = []
    @State private var isDeletionConfirmationPresented = false
    @State private var deletionConfirmationMessage = ""
    @State private var pendingMaxIntervalInstanceIDs: Set<Int64> = []
    @State private var isSetMaxIntervalPresented = false
    @State private var maxIntervalInput: String = ""
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var searchQuery = ""
    @State private var searchFocusRequest: UUID?
    @State private var debouncedSearchQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text(titleText)
                    .font(.largeTitle)
                    .fontWeight(.semibold)

                HelpWindowButton(windowID: "instances-help", tooltip: "Learn what instances are")
            }

            HSplitView {
                typeSidebar
                    .frame(minWidth: 180, idealWidth: 220, maxWidth: 260)

                Group {
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if types.isEmpty {
                        Text("You have no types.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if selectedType != nil, let pageData {
                        VStack(alignment: .leading, spacing: 8) {
                            // Indented to match the Table's built-in leading
                            // content inset, so these align with the row text.
                            Group {
                                HStack(spacing: 8) {
                                    SearchQueryTextField(
                                        "Search instances",
                                        text: $searchQuery,
                                        focusRequest: searchFocusRequest,
                                        autocomplete: SearchAutocompleteProvider(appDatabase: appDatabase),
                                        onMoveDown: { selectFirstInstanceFromSearch() }
                                    )
                                    .searchCodeEditorStyle()

                                    HelpWindowButton(windowID: "instance-search-help", tooltip: "Show search syntax help")
                                }

                                if let searchErrorMessage {
                                    Text(searchErrorMessage)
                                        .font(.subheadline)
                                        .foregroundStyle(.red)
                                }

                                Text(resultsCountText(for: pageData))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.leading, 16)

                            TypeInstancesTableView(
                                pageData: pageData,
                                // Object types and Person (a Person copy carries no
                                // relationship links); not the maps.
                                canDuplicate: selectedType.map { !$0.isBuiltin || $0.isPerson } ?? false,
                                isPersonType: selectedType?.isPerson ?? false,
                                selectedInstanceIDs: $selectedInstanceIDs,
                                tableFocus: $isInstancesTableFocused,
                                onToggleQuery: { instanceID, queryTypeID, isEnabled in
                                    await setQueryEnabled(isEnabled, instanceID: instanceID, queryTypeID: queryTypeID)
                                },
                                onOpenInstance: { instanceID in
                                    openInstanceEditor(instanceID: instanceID)
                                },
                                onApplyQueryChange: { isEnabled, queryTypeID, instanceIDs in
                                    await applyQueryChange(
                                        isEnabled: isEnabled,
                                        queryTypeID: queryTypeID,
                                        instanceIDs: instanceIDs
                                    )
                                },
                                onRequestOfficeQueryChange: { isEnabled, instanceIDs in
                                    presentOfficeQueryPicker(isEnabled: isEnabled, instanceIDs: instanceIDs)
                                },
                                onRequestSetMaxInterval: { instanceIDs in
                                    pendingMaxIntervalInstanceIDs = instanceIDs
                                    maxIntervalInput = ""
                                    isSetMaxIntervalPresented = true
                                },
                                onRequestSetPriority: { instanceIDs in
                                    presentPriorityPicker(for: instanceIDs, atPointer: true)
                                },
                                onDuplicateInstance: { instanceID in
                                    addInstanceWindowState.requestOpenForDuplication(sourceInstanceID: instanceID)
                                    openWindow(id: "add-instance")
                                },
                                onRequestDelete: { instanceIDs in
                                    promptToDeleteInstances(instanceIDs)
                                }
                            )
                            .background { PriorityPickerAnchor(presenter: priorityPicker) }
                        }
                    } else {
                        Text("Select a type.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            InstancesPageKeyCommandHandler(
                isEnabled: !selectedInstanceIDs.isEmpty,
                onCommandL: copySelectedInstanceLink,
                onDelete: promptToDeleteSelectedInstances,
                onCommandT: presentTypePicker,
                onCommandF: focusSearchField
            )
        }
        .background {
            ShortcutActionsKeyHandler(
                shortcutSettings: shortcutSettings,
                handlers: [
                    (.instancesSelectNextType, { moveTypeSelection(by: 1) }),
                    (.instancesSelectPreviousType, { moveTypeSelection(by: -1) }),
                    // ⌘N from this tab pre-selects the selected type, where the
                    // menu command behind the same key does a plain open. The
                    // monitor only matches keys in this page's own window while
                    // the page is mounted — the main window is key and showing
                    // the Instances tab, not Study — and consumes the event, so
                    // the menu command never also runs. A nil selection (no
                    // types) falls back to the plain open.
                    (.openAddInstance, {
                        addInstanceWindowState.requestOpen(preselectedTypeID: selectedTypeID)
                        openWindow(id: "add-instance")
                    }),
                    // The instance editor's Open Priority Menu key (⌘/ by
                    // default) opens the picker for the selected instances
                    // here; nothing happens with none selected.
                    (.editorOpenPriorityMenu, {
                        presentPriorityPicker(for: selectedInstanceIDs, atPointer: false)
                    }),
                ]
            )
        }
        .task {
            selectedTypeID = pageState.selectedTypeID
            await loadTypes()
        }
        .task(id: selectedTypeID) {
            await loadPageData()
        }
        .task(id: debouncedSearchQuery) {
            await loadPageData()
        }
        .onChange(of: selectedTypeID) { _, newValue in
            pageState.selectedTypeID = newValue
            // The search text is kept across type changes; flush a pending
            // debounce so the new type loads with what is in the box now.
            debounceTask?.cancel()
            debouncedSearchQuery = searchQuery
            searchErrorMessage = nil
            if newValue != nil {
                searchFocusRequest = UUID()
            }
        }
        .onChange(of: searchQuery) { _, newValue in
            scheduleDebouncedSearch(for: newValue)
        }
        .onDisappear {
            debounceTask?.cancel()
            // The floating picker panel outlives the view subtree unless
            // closed explicitly.
            officeQueryPickerController.close()
        }
        .onChange(of: editInstanceWindowState.latestSaveNonce) { _, _ in
            Task {
                await loadPageData()
            }
        }
        .onChange(of: addInstanceWindowState.latestAddNonce) { _, _ in
            let isSelectedType = addInstanceWindowState.latestAddedTypeID == selectedTypeID
            Task {
                // Always reload types: the title counts instances of every type.
                await loadTypes()
                if isSelectedType {
                    await loadPageData()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .memorDidChangeDatabase)) { _ in
            Task {
                await loadTypes()
                await loadPageData()
            }
        }
        .overlay(alignment: .topTrailing) {
            if let toastMessage {
                InstancesToastView(message: toastMessage)
                    .padding(.top, 16)
                    .padding(.trailing, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toastMessage)
        .alert(
            deletionConfirmationTitle,
            isPresented: $isDeletionConfirmationPresented
        ) {
            Button("Delete", role: .confirm) {
                confirmPendingDeletion()
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionConfirmationMessage)
        }
        .alert(
            setMaxIntervalAlertTitle,
            isPresented: $isSetMaxIntervalPresented
        ) {
            TextField("", text: $maxIntervalInput)
                .onChange(of: maxIntervalInput) { _, newValue in
                    let digitsOnly = newValue.filter(\.isNumber)
                    if digitsOnly != newValue {
                        maxIntervalInput = digitsOnly
                    }
                }
            Button("Apply") {
                let value = Int64(maxIntervalInput)
                let ids = pendingMaxIntervalInstanceIDs
                Task {
                    await applyMaxInterval(value: value, to: ids)
                }
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave blank for no max interval.")
        }
    }

    // Hand-built rows, not a List: the selected type must read as a filled
    // accent-blue row even though focus lives in the search box (an unfocused
    // List only ever shows the gray selection).
    private var typeSidebar: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(types) { type in
                        InstancesSidebarRowView(
                            type: type,
                            isSelected: type.id == selectedTypeID,
                            onSelect: { selectedTypeID = type.id },
                            onEditType: {
                                navigationState.navigateToTypeDetail(typeID: type.id)
                            },
                            onAddInstance: {
                                addInstanceWindowState.requestOpen(preselectedTypeID: type.id)
                                openWindow(id: "add-instance")
                            },
                            onTogglePin: {
                                Task { await togglePin(for: type) }
                            }
                        )
                        .id(type.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: selectedTypeID) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    // Moves the type selection down (+1) or up (-1) the sidebar, wrapping at
    // both ends (the Select Next/Previous Type shortcuts).
    private func moveTypeSelection(by delta: Int) {
        guard !types.isEmpty else { return }
        guard let current = types.firstIndex(where: { $0.id == selectedTypeID }) else {
            selectedTypeID = types.first?.id
            return
        }
        selectedTypeID = types[((current + delta) % types.count + types.count) % types.count].id
    }

    private var selectedType: FlashcardType? {
        guard let selectedTypeID else { return nil }
        return types.first(where: { $0.id == selectedTypeID })
    }

    private var titleText: String {
        let count = types.reduce(0) { $0 + $1.instanceCount }
        let noun = count == 1 ? "Instance" : "Instances"
        return "\(count) \(noun)"
    }

    private func resultsCountText(for pageData: TypeInstancesPageData) -> String {
        let count = pageData.rows.count
        let noun = count == 1 ? "result" : "results"
        return "\(count) \(noun)"
    }

    @MainActor
    private func loadTypes() async {
        do {
            let loadedTypes = try appDatabase.fetchTypes()
            // Pinned types list first; name order within each group. A type's
            // extensions sit directly underneath it wherever its pin puts it
            // (an extension has no pin of its own).
            let extensionsByParentID = Dictionary(
                grouping: loadedTypes.filter(\.isExtension),
                by: { $0.parentTypeID ?? 0 }
            )
            let ordinaryTypes = loadedTypes.filter { !$0.isExtension }
            types = (ordinaryTypes.filter(\.isPinned) + ordinaryTypes.filter { !$0.isPinned })
                .flatMap { [$0] + (extensionsByParentID[$0.id] ?? []) }
            if let selectedTypeID,
               loadedTypes.contains(where: { $0.id == selectedTypeID }) {
                errorMessage = nil
                return
            }

            selectedTypeID = loadedTypes.first?.id
            errorMessage = nil
        } catch {
            types = []
            selectedTypeID = nil
            pageData = nil
            errorMessage = "Failed to load types."
        }
    }

    @MainActor
    private func togglePin(for type: FlashcardType) async {
        do {
            try appDatabase.setTypePinned(id: type.id, isPinned: !type.isPinned)
            await loadTypes()
        } catch {
            errorMessage = "Failed to update type."
        }
    }

    @MainActor
    private func loadPageData() async {
        guard let selectedTypeID else {
            pageData = nil
            return
        }

        do {
            pageData = try appDatabase.fetchTypeInstancesPageData(
                forTypeID: selectedTypeID,
                searchQuery: debouncedSearchQuery
            )
            selectedInstanceIDs = []
            errorMessage = nil
            searchErrorMessage = nil
        } catch {
            let hasSearchQuery = !debouncedSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            selectedInstanceIDs = []
            if hasSearchQuery {
                searchErrorMessage = error.localizedDescription
            } else {
                pageData = nil
                searchErrorMessage = nil
                errorMessage = "Failed to load instances."
            }
        }
    }

    private func scheduleDebouncedSearch(for query: String) {
        debounceTask?.cancel()

        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                debouncedSearchQuery = query
            }
        }
    }

    @MainActor
    private func applyQueryChange(isEnabled: Bool, queryTypeID: Int64, instanceIDs: Set<Int64>) async {
        guard var pageData else { return }
        let previousRows = pageData.rows

        var changedInstanceIDs: [Int64] = []
        for instanceID in instanceIDs {
            guard let rowIndex = pageData.rows.firstIndex(where: { $0.id == instanceID }) else { continue }
            let alreadyEnabled = pageData.rows[rowIndex].enabledQueryTypeIDs.contains(queryTypeID)
            if isEnabled != alreadyEnabled {
                changedInstanceIDs.append(instanceID)
            }
        }

        guard !changedInstanceIDs.isEmpty else { return }

        for instanceID in changedInstanceIDs {
            guard let rowIndex = pageData.rows.firstIndex(where: { $0.id == instanceID }) else { continue }
            var enabledQueryTypeIDs = pageData.rows[rowIndex].enabledQueryTypeIDs
            if isEnabled {
                enabledQueryTypeIDs.insert(queryTypeID)
            } else {
                enabledQueryTypeIDs.remove(queryTypeID)
            }
            pageData.rows[rowIndex] = TypeInstancesPageRow(
                id: pageData.rows[rowIndex].id,
                displayValue: pageData.rows[rowIndex].displayValue,
                enabledQueryTypeIDs: enabledQueryTypeIDs
            )
        }
        self.pageData = pageData

        do {
            for instanceID in changedInstanceIDs {
                try appDatabase.setQueryEnabled(isEnabled, instanceID: instanceID, queryTypeID: queryTypeID)
            }
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            errorMessage = nil
            let count = changedInstanceIDs.count
            let noun = count == 1 ? "query" : "queries"
            showToast("\(count) \(noun) \(isEnabled ? "enabled" : "disabled")")
        } catch {
            var revertedPageData = pageData
            revertedPageData.rows = previousRows
            self.pageData = revertedPageData
            errorMessage = "Failed to update query."
        }
    }

    /// Opens the priority picker for these instances: where the pointer is
    /// (the table's "Set Priority…" menu item) or centered over the table
    /// (the Open Priority Menu shortcut, which also closes it again). The
    /// instances' shared priority is checked; a pick is applied at once.
    @MainActor
    private func presentPriorityPicker(for instanceIDs: Set<Int64>, atPointer: Bool) {
        guard !instanceIDs.isEmpty else { return }
        priorityPicker.present(
            atPointer: atPointer,
            title: PriorityPickerPresenter.title(count: instanceIDs.count, singular: "Instance", plural: "Instances"),
            currentPriority: appDatabase.fetchSharedInstancePriority(instanceIDs: instanceIDs)
        ) { priority in
            applyInstancePriority(priority, to: instanceIDs)
        }
    }

    /// Sets the selected instances' own priority (their queries' stored
    /// priorities are untouched).
    @MainActor
    private func applyInstancePriority(_ priority: Int, to instanceIDs: Set<Int64>) {
        guard !instanceIDs.isEmpty else { return }
        do {
            try appDatabase.setInstancePriority(instanceIDs: instanceIDs, priority: priority)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            let count = instanceIDs.count
            showToast("Priority \(priority) set on \(count) \(count == 1 ? "instance" : "instances")")
        } catch {
            errorMessage = "Failed to set priority."
        }
    }

    /// Opens the office picker for the context menus' "Office…" items. Every
    /// office is listed; picking one enables/disables its per-office built-in
    /// query on the selected instances that hold it (non-holders are skipped).
    @MainActor
    private func presentOfficeQueryPicker(isEnabled: Bool, instanceIDs: Set<Int64>) {
        guard !instanceIDs.isEmpty else { return }
        let offices = (try? appDatabase.fetchOffices()) ?? []
        let count = instanceIDs.count
        let noun = count == 1 ? "Instance" : "Instances"
        officeQueryPickerController.present(
            from: NSApp.keyWindow,
            title: "\(isEnabled ? "Enable" : "Disable") office query for \(count) \(noun)…",
            placeholder: "Search offices…",
            emptyText: "No matching offices.",
            items: offices.map { PickerPanelItem(id: $0.id, title: $0.displayName) }
        ) { office in
            Task {
                await applyOfficeQueryChange(
                    isEnabled: isEnabled,
                    officeID: office.id,
                    officeName: office.title,
                    instanceIDs: instanceIDs
                )
            }
        }
    }

    @MainActor
    private func applyOfficeQueryChange(
        isEnabled: Bool,
        officeID: Int64,
        officeName: String,
        instanceIDs: Set<Int64>
    ) async {
        do {
            let result = try appDatabase.setPersonOfficeQueryEnabled(
                officeID: officeID,
                instanceIDs: instanceIDs,
                enabled: isEnabled
            )
            errorMessage = nil
            if result.changed > 0 {
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            }
            if result.holders == 0 {
                showToast("No selected instances hold \(officeName)")
            } else {
                let noun = result.changed == 1 ? "query" : "queries"
                showToast("\(result.changed) \(noun) \(isEnabled ? "enabled" : "disabled")")
            }
        } catch {
            errorMessage = "Failed to update query."
        }
    }

    @MainActor
    private func setQueryEnabled(_ isEnabled: Bool, instanceID: Int64, queryTypeID: Int64) async {
        guard var pageData else { return }

        let previousRows = pageData.rows
        guard let rowIndex = pageData.rows.firstIndex(where: { $0.id == instanceID }) else { return }

        var enabledQueryTypeIDs = pageData.rows[rowIndex].enabledQueryTypeIDs
        if isEnabled {
            enabledQueryTypeIDs.insert(queryTypeID)
        } else {
            enabledQueryTypeIDs.remove(queryTypeID)
        }

        pageData.rows[rowIndex] = TypeInstancesPageRow(
            id: pageData.rows[rowIndex].id,
            displayValue: pageData.rows[rowIndex].displayValue,
            enabledQueryTypeIDs: enabledQueryTypeIDs
        )
        self.pageData = pageData

        do {
            try appDatabase.setQueryEnabled(isEnabled, instanceID: instanceID, queryTypeID: queryTypeID)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            errorMessage = nil
        } catch {
            var revertedPageData = pageData
            revertedPageData.rows = previousRows
            self.pageData = revertedPageData
            errorMessage = "Failed to update query."
        }
    }

    /// ↓ in the search box: select the first listed instance and move keyboard
    /// focus to the table, as a click on that row would (so ↑/↓ then move
    /// within the table); nothing when the list is empty. The field consumes
    /// the key either way — an open completion popup takes it first.
    private func selectFirstInstanceFromSearch() {
        guard let firstID = pageData?.rows.first?.id else { return }
        selectedInstanceIDs = [firstID]
        isInstancesTableFocused = true
    }

    private func openInstanceEditor(instanceID: Int64) {
        editInstanceWindowState.requestOpen(instanceID: instanceID)
        openWindow(id: "edit-instance")
    }

    @MainActor
    private func focusSearchField() {
        searchFocusRequest = UUID()
    }

    @MainActor
    private func presentTypePicker() {
        guard !types.isEmpty else { return }
        typePickerController.present(
            types: types,
            currentTypeID: nil,            // nil ⇒ no green text, no checkmark
            from: NSApp.keyWindow
        ) { typeID in
            selectedTypeID = typeID
        }
    }

    @MainActor
    private func copySelectedInstanceLink() {
        guard let instanceID = selectedInstanceIDs.sorted().first else { return }
        let link = #"<a href="id:\#(instanceID)"></a>"#
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
        showToast("Link copied")
    }

    private var deletionConfirmationTitle: String {
        let count = pendingDeletionInstanceIDs.count
        if count == 1 {
            return "Are you sure you want to delete this instance?"
        } else {
            return "Are you sure you want to delete these \(count) instances?"
        }
    }

    private var setMaxIntervalAlertTitle: String {
        let count = pendingMaxIntervalInstanceIDs.count
        if count == 1 {
            return "Set max interval for this instance"
        } else {
            return "Set max interval for these \(count) instances"
        }
    }

    @MainActor
    private func applyMaxInterval(value: Int64?, to instanceIDs: Set<Int64>) async {
        guard !instanceIDs.isEmpty else { return }
        do {
            for instanceID in instanceIDs {
                try appDatabase.setMaxInterval(forInstanceID: instanceID, maxInterval: value)
            }
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to set max interval."
        }
    }

    @MainActor
    private func promptToDeleteSelectedInstances() {
        promptToDeleteInstances(selectedInstanceIDs)
    }

    @MainActor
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
    private func confirmPendingDeletion() {
        let idsToDelete = Set(pendingDeletionInstanceIDs)
        pendingDeletionInstanceIDs = []
        isDeletionConfirmationPresented = false
        var deletedAny = false
        do {
            for instanceID in idsToDelete {
                try appDatabase.deleteInstance(instanceID: instanceID)
                deletedAny = true
            }
            pageData?.rows.removeAll { idsToDelete.contains($0.id) }
            selectedInstanceIDs = []
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
        } catch {
            // A mid-batch failure still deleted the earlier instances.
            if deletedAny {
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            }
            Task {
                await loadPageData()
            }
        }
    }

    @MainActor
    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
}

private struct InstancesSidebarRowView: View {
    @EnvironmentObject private var shortcutSettings: ShortcutSettings
    let type: FlashcardType
    let isSelected: Bool
    let onSelect: () -> Void
    let onEditType: () -> Void
    let onAddInstance: () -> Void
    let onTogglePin: () -> Void

    @State private var isHovered = false
    @State private var isEditButtonHovered = false
    @State private var isAddButtonHovered = false

    // On the filled selection everything reads in white, like a focused
    // sidebar's row.
    private var pinColor: Color {
        if isSelected { return type.isPinned ? .white : .white.opacity(0.5) }
        return type.isPinned ? .primary : Color.secondary.opacity(0.5)
    }

    var body: some View {
        HStack(spacing: 8) {
            if type.isExtension {
                // A type extension sits under its parent, indented, with no
                // pin of its own (it follows its parent's) — the arrow takes
                // the pin's place.
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.7) : Color.secondary)
                    .frame(width: 20, height: 20)
                    .padding(.leading, 14)
            } else {
                // Same pin as the editor's collection rows: always visible,
                // faint until pinned.
                PinToggleButton(color: pinColor, action: onTogglePin)
                    .help(type.isPinned ? "Unpin" : "Pin to the top")
            }

            Image(systemName: type.kindIcon.name)
                .foregroundStyle(isSelected ? Color.white : type.kindIcon.color)

            // Under its parent, an extension goes by its own name.
            Text(type.ownName)
                .help(type.name)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                // While hovered, the part of the name under the buttons is
                // hidden, fading out just before them. Only the drawing
                // changes — the name keeps its full width, so it never
                // rewraps (and the row never grows) on hover.
                .mask {
                    if isHovered {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(
                                colors: [.black, .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: Self.hoverFadeWidth)
                            Color.clear
                                .frame(width: Self.hoverButtonsWidth)
                        }
                    } else {
                        Color.black
                    }
                }
                .overlay(alignment: .trailing) { hoverButtons }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected
                    ? Color.accentColor
                    : (isHovered ? Color.secondary.opacity(0.08) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            isHovered = hovering
            if !hovering {
                isEditButtonHovered = false
                isAddButtonHovered = false
            }
        }
    }

    private static let hoverButtonSpacing: CGFloat = 8
    /// Two 20pt buttons and the gap between them.
    private static let hoverButtonsWidth: CGFloat = 40 + hoverButtonSpacing
    private static let hoverFadeWidth: CGFloat = 24

    // Overlaid on the name's trailing edge rather than laid out beside it.
    // Both take the pin button's 20pt frame.
    @ViewBuilder
    private var hoverButtons: some View {
        if isHovered {
            HStack(spacing: Self.hoverButtonSpacing) {
                Button(action: onEditType) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isEditButtonHovered ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isEditButtonHovered = hovering
                }
                .help("Edit Type")

                Button(action: onAddInstance) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isAddButtonHovered ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isAddButtonHovered = hovering
                }
                .help("Add Instance (\(shortcutSettings.binding(for: .openAddInstance).displayString))")
            }
        }
    }
}

private struct TypeInstancesTableView: View {
    let pageData: TypeInstancesPageData
    let canDuplicate: Bool
    let isPersonType: Bool
    @Binding var selectedInstanceIDs: Set<Int64>
    /// The page's focus state for the table (↓ from the search box sets it).
    var tableFocus: FocusState<Bool>.Binding
    let onToggleQuery: (Int64, Int64, Bool) async -> Void
    let onOpenInstance: (Int64) -> Void
    let onApplyQueryChange: (_ isEnabled: Bool, _ queryTypeID: Int64, _ instanceIDs: Set<Int64>) async -> Void
    let onRequestOfficeQueryChange: (_ isEnabled: Bool, _ instanceIDs: Set<Int64>) -> Void
    let onRequestSetMaxInterval: (Set<Int64>) -> Void
    /// "Set Priority…": the page opens the priority picker for these.
    let onRequestSetPriority: (Set<Int64>) -> Void
    let onDuplicateInstance: (Int64) -> Void
    let onRequestDelete: (Set<Int64>) -> Void

    var body: some View {
        Table(pageData.rows, selection: $selectedInstanceIDs) {
            TableColumn(pageData.displayFieldName) { row in
                Text(formatFieldDisplayValue(row.displayValue))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .width(min: 220, ideal: 280)

            TableColumnForEach(pageData.queryTypes) { queryType in
                TableColumn(queryType.name) { row in
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { row.enabledQueryTypeIDs.contains(queryType.id) },
                            set: { isEnabled in
                                Task {
                                    await onToggleQuery(row.id, queryType.id, isEnabled)
                                }
                            }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .width(min: 80, ideal: 110)
            }
        }
        .focused(tableFocus)
        // Space opens the selected instance like Return (the primaryAction
        // below). onKeyPress fires only while the table has focus, so a space
        // typed in the search box still inserts one; with nothing selected the
        // key is left alone.
        .onKeyPress(.space) {
            guard let instanceID = selectedInstanceIDs.first else { return .ignored }
            onOpenInstance(instanceID)
            return .handled
        }
        .contextMenu(forSelectionType: Int64.self) { items in
            if canDuplicate, items.count == 1, let instanceID = items.first {
                // A Person is duplicated WITHOUT its relationships (see
                // InstanceEditorWindowView.applyPersonDuplicationData).
                Button(isPersonType ? "Duplicate Instance without relationship links" : "Duplicate Instance") {
                    onDuplicateInstance(instanceID)
                }
            }
            if items.count == 1, let instanceID = items.first {
                Button("Copy ID") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString("\(instanceID)", forType: .string)
                }
            }
            if !pageData.queryTypes.isEmpty || isPersonType {
                Menu("Enable Queries") {
                    queryChangeMenuItems(isEnabled: true, items: items)
                }
                Menu("Disable Queries") {
                    queryChangeMenuItems(isEnabled: false, items: items)
                }
            }
            Button("Set Max Interval") {
                onRequestSetMaxInterval(items)
            }
            if !items.isEmpty {
                // Opens the priority picker (the one the editor's badge
                // drops down) where the menu was — not a submenu of numbers.
                Button("Set Priority…") {
                    onRequestSetPriority(items)
                }
            }
            if !items.isEmpty {
                Divider()
                Button("Delete", role: .destructive) {
                    onRequestDelete(items)
                }
            }
        } primaryAction: { selectedInstanceIDs in
            guard let instanceID = selectedInstanceIDs.first else { return }
            onOpenInstance(instanceID)
        }
    }

    /// Shared content of the Enable/Disable Queries submenus: one item per
    /// user query type, plus — for Person — "Office…", which opens the office
    /// picker and applies the change to the selected instances that hold the
    /// picked office.
    @ViewBuilder
    private func queryChangeMenuItems(isEnabled: Bool, items: Set<Int64>) -> some View {
        ForEach(pageData.queryTypes) { queryType in
            Button(queryType.name) {
                Task {
                    await onApplyQueryChange(isEnabled, queryType.id, items)
                }
            }
        }
        if isPersonType {
            if !pageData.queryTypes.isEmpty {
                Divider()
            }
            Button("Office…") {
                onRequestOfficeQueryChange(isEnabled, items)
            }
        }
    }
}

private struct InstancesToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.subheadline)
            .fontWeight(.semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.green)
            .clipShape(Capsule())
            .shadow(radius: 8, y: 3)
    }
}

private struct InstancesPageKeyCommandHandler: NSViewRepresentable {
    let isEnabled: Bool
    let onCommandL: () -> Void
    let onDelete: () -> Void
    let onCommandT: () -> Void
    let onCommandF: () -> Void

    func makeNSView(context: Context) -> KeyCommandHandlingView {
        let view = KeyCommandHandlingView()
        view.isEnabled = isEnabled
        view.onCommandL = onCommandL
        view.onDelete = onDelete
        view.onCommandT = onCommandT
        view.onCommandF = onCommandF
        return view
    }

    func updateNSView(_ nsView: KeyCommandHandlingView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.onCommandL = onCommandL
        nsView.onDelete = onDelete
        nsView.onCommandT = onCommandT
        nsView.onCommandF = onCommandF
    }

    final class KeyCommandHandlingView: WindowEventMonitorView {
        var isEnabled = false
        var onCommandL: (() -> Void)?
        var onDelete: (() -> Void)?
        var onCommandT: (() -> Void)?
        var onCommandF: (() -> Void)?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            // ⌘T opens the type picker regardless of instance selection.
            if event.isCommandChord("t") {
                onCommandT?()
                return nil
            }

            // ⌘F focuses the search box regardless of instance selection.
            if event.isCommandChord("f") {
                onCommandF?()
                return nil
            }

            guard isEnabled else {
                return event
            }

            if event.isCommandChord("l") {
                onCommandL?()
                return nil
            }

            // Not while the priority picker is up: this monitor sees keys
            // before the picker's, and Delete there must not delete rows.
            if isDelete(event), !PriorityPopupController.shared.isPresented {
                onDelete?()
                return nil
            }

            return event
        }

        private func isDelete(_ event: NSEvent) -> Bool {
            let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifierFlags.isEmpty else { return false }
            return event.keyCode == 51 || event.keyCode == 117
        }
    }
}

