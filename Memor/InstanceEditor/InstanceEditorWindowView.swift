//
//  InstanceEditorWindowView.swift
//  Memor
//
//  Core editor body shared by the Add Instance and Edit Instance windows.
//

import AppKit
import Combine
import CoreLocation
import GRDB
import MapKit
import SwiftUI
import UniformTypeIdentifiers

enum InstanceEditorMode {
    case add
    case edit
}

struct InstanceEditorWindowView: View {
    @Environment(\.openWindow) private var openWindow

    @EnvironmentObject private var queryPreviewWindowState: QueryPreviewWindowState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings
    /// Settings › Instances: the BoundaryMap map's "Use satellite map" style.
    @ObservedObject private var editorSettings = EditorSettings.shared

    let appDatabase: AppDatabase
    let mode: InstanceEditorMode
    @ObservedObject var draft: InstanceEditorDraft
    let requestedInstanceID: Int64?
    var requestedAutoEditAttachmentID: Int64? = nil
    let requestNonce: UUID
    // Add mode only: bumped each time the Add Instance window is opened, so the
    // field area scrolls back to the top (the editor view survives window reopen).
    var openNonce: UUID? = nil
    let dismiss: DismissAction
    let onEditSaved: (() -> Void)?
    let onAddSaved: ((Int64) -> Void)?
    let onTypeChanged: ((Int64) -> Void)?

    @State private var types: [FlashcardType] = []
    @State private var isInitialLoadComplete = false
    // Set when the user picks a type via the ⌘T picker, so loadFields can focus
    // the first field editor for Object types once the new fields have rendered.
    @State private var shouldFocusFirstFieldAfterTypePick = false
    @State private var toast: ToastMessage?
    @State private var toastTask: Task<Void, Never>?
    @State private var allCollectionItems: [CollectionChecklistItem] = []
    @State private var collectionSearchQuery = ""
    @State private var collectionsScrollNonce = UUID()
    @State private var priorityMenuOpenRequest: UUID?   // bumped by the Open Priority Menu shortcut
    @State private var addScrollNonce = UUID()   // bumped after an add to reset field scroll
    @State private var highlightedCollectionID: Int64?   // C; nil = none
    @State private var isCollectionSearchFocused = false
    // The Collections header's "+ Add" popover (styled like the Collection
    // detail page's rename popover).
    @State private var isNewCollectionPopoverPresented = false
    @State private var newCollectionName = ""
    @FocusState private var isNewCollectionFieldFocused: Bool
    @StateObject private var focusController = AddInstanceFieldFocusController()
    @StateObject private var hyperlinkSearchController = HyperlinkSearchController()
    @StateObject private var typePickerController = TypePickerController()
    @StateObject private var tableSizePickerController = TableSizePickerController()
    @StateObject private var advancedSettingsController = AdvancedSettingsController()

    // Deletion confirmations for the map query lists
    @State private var pendingPointMapDeletion: Set<Int64> = []
    @State private var isPointMapDeletionConfirmationPresented = false
    @State private var pendingBoundaryMapDeletion: Set<BoundaryMapEntryRef> = []
    @State private var isBoundaryMapDeletionConfirmationPresented = false

    // Confirmation for deleting the whole instance being edited (edit mode only).
    @State private var isInstanceDeletionConfirmationPresented = false
    @State private var instanceDeletionMessage = ""

    // Transient map presentation state (per-mounted-editor; per-instance map data lives on the draft)
    // Points are identified by their library point id throughout the editor
    // (`PointMapEntryDraft.pointID`).
    @State private var pointMapHoveredEntryID: Int64?
    @State private var pointMapMapSelection: Int64?
    @State private var pointMapListSelection: Set<Int64> = []
    @State private var boundaryMapListSelection: Set<BoundaryMapEntryRef> = []
    /// Opens the priority picker for the Points / Boundaries list's selected
    /// rows (its "Set Priority" items); anchored to whichever list is shown.
    @State private var mapListPriorityPicker = PriorityPickerPresenter()
    // The boundary list row whose right-click → Rename… popover is open.
    @State private var boundaryMapRenameTarget: BoundaryMapEntryRef?
    @StateObject private var pointMapPointController = AddPointPopupController()
    /// This editor's NSWindow (from the HostWindowReader in the background),
    /// for presenting the auto-opened Edit Point popup from it once it is key
    /// — and for closing the Edit window (see requestClose / closeAfterCommit).
    @State private var hostWindow: NSWindow?
    /// Edit mode: what a save would have written when the instance was loaded
    /// (nil while nothing is loaded, and once the edit is committed). The
    /// live draft is compared against it to warn before unsaved changes are
    /// closed away — see hasUnsavedEdits.
    @State private var editBaseline: InstanceEditorSaveState?
    /// The point whose Edit Point popup an open request asked for
    /// (`requestedAutoEditAttachmentID`), parked until the window is key — see
    /// presentPendingAutoEditPointIfReady.
    @State private var pendingAutoEditPointID: Int64?
    /// The point the point form was last opened to edit (nil for a new
    /// point's form), so the form can be closed if that point leaves the
    /// list under it — see syncPointMapEntriesWithLibrary.
    @State private var pointMapEditingPointID: Int64?
    /// A Points-list row to scroll into view (the point an open request
    /// named — see selectRequestedPoint). The nonce makes a repeat request
    /// for the same row scroll again.
    @State private var pointMapListScrollRequest: PointMapListScrollRequest?

    private struct PointMapListScrollRequest: Equatable {
        /// The row's ForEach id (the entry's point id).
        let rowID: Int64
        let nonce = UUID()
    }
    /// Identifies the latest settle timer of presentPendingAutoEditPointIfReady;
    /// an older timer that fires finds its nonce stale and stands down.
    @State private var autoEditPointSettleNonce = UUID()
    @StateObject private var movePointsPickerController = PickerPanelController()
    /// The unified Add Point list (presentAddPointPicker).
    @StateObject private var addPointPickerController = PickerPanelController()
    /// The name typed into the Add Point list when "Create point" was chosen:
    /// the new point's form opens with it once the list has closed and this
    /// window is key again — see presentPendingAutoEditPointIfReady.
    @State private var pendingNewPointName: String?
    @State private var isBoundaryPickerPresented = false
    // Keyboard cursor over the Query Types checklist (nil = inactive). Driven
    // by the Highlight Query Types shortcut + arrows/Return, like the
    // Collections checklist's search-field navigation.
    /// The query panel's keyboard highlight (⌘E, then ↑/↓, Return toggles):
    /// "qt:<id>" for a user query type, or a PersonQueryChecklist row id for
    /// a Person's built-in query. nil = highlight off.
    @State private var highlightedQueryRowKey: String?
    @State private var isBoundaryMapPickerPresented = false

    private var selectedType: FlashcardType? {
        guard draft.selectedTypeID != nil else { return nil }
        return types.first(where: { $0.id == draft.selectedTypeID })
    }

    private var isPointMapSelected: Bool {
        guard let selectedType else { return false }
        return selectedType.isBuiltin && selectedType.name == POINTMAP_TYPE_NAME
    }

    private var isBoundaryMapSelected: Bool {
        guard let selectedType else { return false }
        return selectedType.isBuiltin && selectedType.name == BOUNDARYMAP_TYPE_NAME
    }

    private var isPersonSelected: Bool {
        selectedType?.isPerson ?? false
    }

    /// A plain Object type: a real type that is not a built-in Map or Person.
    private var isObjectTypeSelected: Bool {
        selectedType != nil && !isPointMapSelected && !isBoundaryMapSelected && !isPersonSelected
    }

    /// Mirrors the selected type's map-kind and name onto the draft so it can
    /// compute isDirty/tabTitle without access to the window-level `types` list.
    private func syncDraftTypeFlags() {
        draft.selectedTypeIsPointMap = isPointMapSelected
        draft.selectedTypeIsBoundaryMap = isBoundaryMapSelected
        draft.selectedTypeIsPerson = isPersonSelected
        draft.selectedTypeName = selectedType?.name
    }

    private var canSubmit: Bool {
        guard draft.selectedTypeID != nil else { return false }
        if isPointMapSelected {
            return !draft.pointMapTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if isBoundaryMapSelected {
            return !draft.boundaryMapTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasFieldValue = draft.fields.contains { field in
            guard field.fieldType != .sex else { return false }
            let value = draft.fieldValues[field.id] ?? ""
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasFieldValue
    }

    private var submitButtonTitle: String {
        switch mode {
        case .add:
            return "Add"
        case .edit:
            return "Save Changes"
        }
    }

    /// Escape closes a showing map add-popup (boundaries picker or Add Point panel)
    /// in preference to the whole window; only a bare Escape dismisses the editor.
    private func handleEscape() {
        // A priority badge's popup is a never-key panel, so this window's
        // Escape monitor sees the key first: close the popup, not the window.
        if PriorityPopupController.shared.dismissIfPresented() {
            return
        }
        // A person/office picker popover is open (relationship slots,
        // predecessors/successors, Add Office): close it, not the window.
        if PickerPopoverEscapeRegistry.shared.closeTopmost() {
            return
        }
        if isBoundaryPickerPresented {
            isBoundaryPickerPresented = false
            return
        }
        if isBoundaryMapPickerPresented {
            isBoundaryMapPickerPresented = false
            return
        }
        if pointMapPointController.isPresented {
            pointMapPointController.close()
            return
        }
        if movePointsPickerController.isPresented {
            movePointsPickerController.close()
            return
        }
        if addPointPickerController.isPresented {
            addPointPickerController.close()
            return
        }
        requestClose()
    }

    // MARK: - Closing with unsaved edits (Edit mode)

    /// Whether the Edit window holds changes a close would lose: the draft
    /// no longer saves to what it did when the instance was loaded. Always
    /// false in Add mode, whose drafts survive the window (the tab bar has
    /// its own discard prompt).
    private var hasUnsavedEdits: Bool {
        guard mode == .edit, let editBaseline else { return false }
        return draft.saveState != editBaseline
    }

    /// Escape. With unsaved edits the Edit window closes the way its close
    /// button does — through performClose, the path the "Discard unsaved
    /// changes?" dialog (dismissalConfirmationDialog, on the body) hangs on —
    /// so the key asks exactly as the button and ⌘W do. Otherwise it is the
    /// plain dismiss it always was.
    private func requestClose() {
        if hasUnsavedEdits, let hostWindow {
            hostWindow.performClose(nil)
        } else {
            dismiss()
        }
    }

    /// Closes the Edit window once its edit is committed — saved, or the
    /// instance deleted. Nothing is unsaved any more, so this close must not
    /// ask: the baseline is dropped, and the window is closed directly, since
    /// NSWindow.close() never consults the close confirmation (a dismiss
    /// issued in the same turn as the state change could still be judged by
    /// the previous render's "has unsaved changes").
    private func closeAfterCommit() {
        editBaseline = nil
        if let hostWindow {
            hostWindow.close()
        } else {
            dismiss()
        }
    }

    /// Edit mode's baseline, taken once an instance is loaded (and the
    /// draft's type flags are in sync — saveState reads them).
    private func captureEditBaseline() {
        guard mode == .edit else { return }
        editBaseline = draft.loadedInstanceID == nil ? nil : draft.saveState
    }

    /// An open request arrived while this Edit window is already up (a
    /// double-click in Search, Edit Instance in Study or a preview). Loading
    /// it replaces the draft, so unsaved edits are protected first: a request
    /// for the instance ALREADY being edited keeps the edits as they are (the
    /// window just comes forward), and a request for another instance asks
    /// before discarding them — Cancel leaves the current edit in place.
    @MainActor
    private func handleEditOpenRequest() async {
        if hasUnsavedEdits {
            if requestedInstanceID == draft.loadedInstanceID {
                // Still honor a request for one of its points: select it and
                // open its popup.
                if let autoEditAttachmentID = requestedAutoEditAttachmentID {
                    selectRequestedPoint(attachmentID: autoEditAttachmentID)
                }
                return
            }
            guard confirmDiscardingUnsavedEditsForRetarget() else { return }
        }
        await loadInitialData()
    }

    /// Asks whether the unsaved edits may be thrown away so another instance
    /// can load into this window. Return keeps editing.
    private func confirmDiscardingUnsavedEditsForRetarget() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "The instance open in the Edit Instance window has changes that haven't been saved. Opening another instance in it discards them."
        // Return keeps editing (the safe choice); NSAlert also maps Escape to
        // a button titled "Cancel".
        alert.addButton(withTitle: "Cancel")
        let discardButton = alert.addButton(withTitle: "Discard Changes")
        discardButton.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private var keyCommandHandler: some View {
        WindowKeyCommandHandler(
            onEscape: { handleEscape() },
            onCommandReturn: submitInstanceFromCommandReturn,
            onCommandS: handleCommandS,
            onCommandB: { wrapFocusedSelection(openTag: "<b>", closeTag: "</b>") },
            onCommandI: { wrapFocusedSelection(openTag: "<i>", closeTag: "</i>") },
            onCommandO: insertImageOrAudioIntoCurrentField,
            onCommandJ: { wrapFocusedSelection(openTag: "<e>", closeTag: "</e>") },
            onCommandL: copyInstanceLinkToClipboard,
            onCommandT: mode == .add ? { presentTypePicker() } : nil,
            onFocusCollectionSearch: {
                collectionsScrollNonce = UUID()
                focusController.focusCollectionSearch(placingCaretAtEnd: true)
            },
            onOpenPriorityMenu: { priorityMenuOpenRequest = UUID() },
            shortcutSettings: shortcutSettings
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            typePicker
                .padding(.bottom, 12)

            editorPanels
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                if mode == .edit, draft.loadedInstanceID != nil {
                    Button("Delete", role: .destructive) {
                        // Computed once here, not in the alert body — the Person
                        // consequences line runs a DB query.
                        instanceDeletionMessage = computedInstanceDeletionMessage
                        isInstanceDeletionConfirmationPresented = true
                    }
                    .tint(.red)
                }

                if draft.selectedTypeID != nil {
                    Button("Advanced Settings") {
                        presentAdvancedSettings()
                    }
                }

                Spacer()

                Button(submitButtonTitle) {
                    submitInstance()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.top, 6)
            .alert(
                "Are you sure you want to delete this instance?",
                isPresented: $isInstanceDeletionConfirmationPresented
            ) {
                Button("Delete", role: .destructive) {
                    deleteCurrentInstance()
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(instanceDeletionMessage)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .frame(minWidth: 760, minHeight: 420)
        .background { keyCommandHandler }
        .background {
            HostWindowReader(
                onWindow: { window in
                    hostWindow = window
                    presentPendingAutoEditPointIfReady()
                },
                onWindowDidBecomeKey: { presentPendingAutoEditPointIfReady() }
            )
        }
        // Closing the Edit window with unsaved changes asks first — its close
        // button, ⌘W and the Window menu, and Escape (which requestClose
        // routes through the same close). The cancel action keeps the window
        // open and is the default (Return), so a stray key never discards.
        // Never presented in Add mode: hasUnsavedEdits is false there.
        .dismissalConfirmationDialog(
            Text("Discard unsaved changes?"),
            shouldPresent: hasUnsavedEdits
        ) {
            Button("Discard Changes", role: .destructive) {}
            Button("Keep Editing", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("This instance has changes that haven't been saved. Closing the window discards them.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            // The Edit window is closing — after the prompt above, if there
            // was one — so whatever was unsaved is gone. A Window scene's
            // content stays mounted while closed, abandoned draft and all:
            // forget the baseline, or the next open request would find
            // "unsaved edits" in it and keep or ask about them.
            guard mode == .edit,
                  let closingWindow = notification.object as? NSWindow,
                  closingWindow === hostWindow else { return }
            editBaseline = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .memorDidChangeDatabase)) { _ in
            // Points are shared: one listed here may have been edited or
            // deleted elsewhere, and this PointMap's points changed under an
            // open window. (A no-op for every other kind of instance.)
            syncPointMapEntriesWithLibrary()
        }
        .task {
            await loadInitialData()
        }
        .onChange(of: draft.selectedTypeID) { _, newValue in
            guard mode == .add else { return }
            if let newValue {
                onTypeChanged?(newValue)
            }
            syncDraftTypeFlags()
            Task {
                await loadFields(for: newValue)
            }
        }
        .onChange(of: draft.pendingDuplicateSourceInstanceID) { _, newValue in
            // An external duplication request retargeted this already-mounted tab.
            guard mode == .add, let newValue else { return }
            draft.pendingDuplicateSourceInstanceID = nil
            Task {
                await loadInstanceForDuplication(sourceInstanceID: newValue)
                syncDraftTypeFlags()
            }
        }
        .onChange(of: requestNonce) { _, _ in
            // Edit mode only: a new instance was requested into this window. Add
            // mode passes the stable draft ID, so this never fires there.
            guard mode == .edit else { return }
            Task<Void, Never> {
                await handleEditOpenRequest()
            }
        }
        .onExitCommand {
            // A showing map add-popup swallows Escape first; otherwise closes
            // silently — in add mode all tab drafts live on AddInstanceWindowState
            // and are restored when the window reopens.
            handleEscape()
        }
        .onDisappear {
            // Floating panels outlive the editor subtree (tab switch or window
            // close) unless closed explicitly.
            pendingAutoEditPointID = nil
            pendingNewPointName = nil
            pointMapPointController.close()
            movePointsPickerController.close()
            addPointPickerController.close()
            hyperlinkSearchController.close()
            typePickerController.close()
            tableSizePickerController.close()
            advancedSettingsController.close()
        }
        .background {
            EditorPreviewShortcutHandler(
                shortcutSettings: shortcutSettings,
                onPreviewTopQuery: previewTopmostCheckedQueryType
            )
        }
        .background {
            QueryTypeHighlightKeyHandler(
                shortcutSettings: shortcutSettings,
                // A Person always has rows (its built-in checklist), with or
                // without user query types.
                isEnabled: !isPointMapSelected && !isBoundaryMapSelected
                    && (!draft.queryTypes.isEmpty || isPersonSelected),
                isActive: highlightedQueryRowKey != nil,
                onToggleActivation: toggleQueryTypeHighlightActivation,
                onMoveUp: { moveQueryTypeHighlight(by: -1) },
                onMoveDown: { moveQueryTypeHighlight(by: 1) },
                onToggleChecked: toggleHighlightedQueryTypeChecked,
                onDeactivate: { highlightedQueryRowKey = nil }
            )
        }
        .onChange(of: draft.selectedTypeID) { _, _ in
            highlightedQueryRowKey = nil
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
    }

    private var selectedTypeName: String {
        selectedType?.name ?? "No Type Selected"
    }

    private var typePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Type: \(selectedTypeName)")

                    if mode == .add {
                        Button("Change Type (⌘T)") {
                            presentTypePicker()
                        }
                        .controlSize(.small)
                    }

                    if draft.selectedTypeID != nil {
                        Text("Priority:")
                            .padding(.leading, 8)
                        PriorityMenu(
                            priority: $draft.instancePriority,
                            help: "Instance priority (1–10): each of this instance's queries is studied at this priority or its own, whichever is higher. Click, or press \(shortcutSettings.binding(for: .editorOpenPriorityMenu).displayString), to change.",
                            openRequest: priorityMenuOpenRequest
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if mode == .edit, let loadedInstanceID = draft.loadedInstanceID {
                    HStack(spacing: 8) {
                        Text("ID: \(loadedInstanceID)")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)

                        CopyIDButton(id: loadedInstanceID)
                    }
                }
            }

            if !isPointMapSelected && !isBoundaryMapSelected {
                HStack(spacing: 8) {
                    Button {
                        insertImageOrAudioIntoCurrentField()
                    } label: {
                        ShortcutLabel(title: "Insert Image or Audio", action: .editorInsertImage)
                    }
                    .controlSize(.small)

                    Button {
                        presentTablePicker()
                    } label: {
                        Text("Insert Table")
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var editorPanels: some View {
        if isPointMapSelected {
            pointMapEditor
        } else if isBoundaryMapSelected {
            boundaryMapEditor
        } else {
            HStack(alignment: .top, spacing: 12) {
                fieldsSection
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                queryTypesPanel
                    .frame(width: 260)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var pointMapEditor: some View {
        HStack(alignment: .top, spacing: 12) {
            pointMapMapPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            pointMapListPane
                .frame(width: 320)
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .background {
            PointMapShortcutKeyHandler(
                shortcutSettings: shortcutSettings,
                onAddQuery: { presentAddPointPicker() }
            )
        }
    }

    private var pointMapMapPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Name:")
                    .font(.subheadline)
                TextField("", text: $draft.pointMapTitle)
                    .solidFocusField()
            }

            HStack(spacing: 6) {
                Text("Description:")
                    .font(.subheadline)
                TextField("", text: $draft.pointMapDescription)
                    .solidFocusField()
            }

            HStack(alignment: .center, spacing: 8) {
                Text("Boundaries:")
                    .font(.subheadline)
                SelectedBoundariesStrip(
                    boundaries: draft.boundaryPickerState.selectedBoundaries,
                    onRemove: { id in
                        draft.boundaryPickerState.selectedIDs.remove(id)
                        refreshBoundaryGeometries()
                    },
                    onSetColor: { id, color in
                        applyBoundaryColorChange(boundaryID: id, color: color)
                    },
                    onAddTapped: { isBoundaryPickerPresented = true },
                    addButtonLabel: "Add"
                )
                .popover(isPresented: $isBoundaryPickerPresented, arrowEdge: .bottom) {
                    BoundaryPickerPopoverView(
                        state: draft.boundaryPickerState,
                        appDatabase: appDatabase,
                        onManage: {
                            isBoundaryPickerPresented = false
                            openWindow(id: "manage-boundaries")
                        }
                    )
                }
                .onChange(of: draft.boundaryPickerState.selectedIDs) { _, _ in
                    refreshBoundaryGeometries()
                }
            }

            MapReader { proxy in
                ZStack {
                    Map(position: $draft.pointMapCameraPosition, selection: $pointMapMapSelection) {
                        ForEach(pointMapDisplayEntries) { entry in
                            Annotation("", coordinate: CLLocationCoordinate2D(latitude: entry.point.latitude, longitude: entry.point.longitude)) {
                                MapPointMarker(
                                    name: entry.point.name,
                                    size: draft.pointMapPointSize.normalDiameter,
                                    // The Points list's highlighted (selected) rows: red
                                    // with the locator ring, as Study's pulse marks the
                                    // query point.
                                    isHighlighted: pointMapListSelection.contains(entry.pointID),
                                    showsLocatorRing: pointMapListSelection.contains(entry.pointID)
                                ) { hovering in
                                    if hovering {
                                        pointMapHoveredEntryID = entry.pointID
                                        pointMapMapSelection = entry.pointID
                                    } else if pointMapHoveredEntryID == entry.pointID {
                                        pointMapHoveredEntryID = nil
                                        pointMapMapSelection = nil
                                    }
                                }
                            }
                            .tag(entry.pointID)
                        }
                        ForEach(draft.pointMapBoundaryGeometries) { geo in
                            ForEach(Array(geo.geometry.rings.enumerated()), id: \.offset) { _, polygonRings in
                                if let outer = polygonRings.first, outer.count >= 3 {
                                    MapPolygon(coordinates: outer.map(\.clLocation))
                                        .foregroundStyle(.clear)
                                        .stroke(geo.color.swiftUIColor, lineWidth: 1.5)
                                }
                            }
                        }
                    }
                    // .onEnd, not .continuous: per-frame writes to @Published draft
                    // properties re-render the whole editor on every pan/zoom frame,
                    // and no consumer of the region needs frame-rate updates.
                    .onMapCameraChange(frequency: .onEnd) { context in
                        draft.pointMapCurrentRegion = context.region
                        pointMapSyncExplicitFieldsFromRegion()
                    }

                    MapRightClickContextMenu { localPoint in
                        mapContextMenuActions(at: localPoint, proxy: proxy)
                    }

                    MapDoubleClickCatcher { localPoint in
                        pointMapDoubleClickEdit(at: localPoint, proxy: proxy)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            }

            Toggle(isOn: $draft.pointMapShowAllPointsInQuestion) {
                Text("Show all points in the question side of each query")
                    .font(.subheadline)
            }
            .toggleStyle(.checkbox)

            if mode == .edit {
                Toggle(isOn: $draft.pointMapApplyCurrentViewport) {
                    Text("Set each query's default map location and zoom to current")
                        .font(.subheadline)
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private var pointMapListPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                presentAddPointPicker()
            } label: {
                ShortcutLabel(title: "Add Point", action: .editorPointMapAddQuery)
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)

            Divider()

            Group {
                if pointMapDisplayEntries.isEmpty {
                    Text("No points yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollViewReader { proxy in
                    List(selection: $pointMapListSelection) {
                        ForEach(pointMapDisplayEntries) { entry in
                            PointMapEntryRow(
                                name: entry.point.name,
                                forwardEnabled: pointMapSettingBinding(for: entry.pointID, \.forwardEnabled),
                                reverseEnabled: pointMapSettingBinding(for: entry.pointID, \.reverseEnabled),
                                forwardPriority: pointMapSettingBinding(for: entry.pointID, \.forwardPriority),
                                reversePriority: pointMapSettingBinding(for: entry.pointID, \.reversePriority)
                            )
                            .tag(entry.pointID)
                        }
                    }
                    .listStyle(.inset)
                    // A point opened from outside is selected by
                    // selectRequestedPoint; this brings its row into view.
                    // `.task(id:)` (not onChange) so a request made before
                    // the list existed is served when the list appears, and
                    // the short wait lets the rows lay out first.
                    .task(id: pointMapListScrollRequest) {
                        guard let request = pointMapListScrollRequest else { return }
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(request.rowID, anchor: .center)
                        pointMapListScrollRequest = nil
                    }
                    .contextMenu(forSelectionType: Int64.self) { pointIDs in
                        if !pointIDs.isEmpty {
                            Menu("Enable Queries") {
                                Button("Forward") { setPointMapEntries(pointIDs, \.forwardEnabled, to: true) }
                                Button("Reverse") { setPointMapEntries(pointIDs, \.reverseEnabled, to: true) }
                            }
                            Menu("Disable Queries") {
                                Button("Forward") { setPointMapEntries(pointIDs, \.forwardEnabled, to: false) }
                                Button("Reverse") { setPointMapEntries(pointIDs, \.reverseEnabled, to: false) }
                            }
                            // Draft-only like enabling: written on save. Each
                            // item opens the priority picker where the menu was.
                            Menu("Set Priority") {
                                Button("Forward…") { presentPointMapPriorityPicker(pointIDs, isReverse: false) }
                                Button("Reverse…") { presentPointMapPriorityPicker(pointIDs, isReverse: true) }
                            }
                            // Resetting writes SRS state directly to the saved queries,
                            // so it's only meaningful once the instance exists (Edit mode).
                            if mode == .edit {
                                Menu("Reset Queries") {
                                    Button("Forward") { resetPointMapEntriesDueDates(pointIDs, isReverse: false) }
                                    Button("Reverse") { resetPointMapEntriesDueDates(pointIDs, isReverse: true) }
                                }
                                // Moving also writes directly to the DB (the attachments
                                // are re-parented immediately, keeping their queries' SRS state).
                                Button("Move to a different PointMap…") {
                                    presentMovePointsPicker(pointIDs)
                                }
                            }
                            Divider()
                            Button("Remove from PointMap", role: .destructive) {
                                requestRemovePointMapEntries(pointIDs)
                            }
                        }
                    } primaryAction: { pointIDs in
                        if pointIDs.count == 1, let pointID = pointIDs.first {
                            presentEditPointPopup(for: pointID)
                        }
                    }
                    .onDeleteCommand {
                        requestRemovePointMapEntries(pointMapListSelection)
                    }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { PriorityPickerAnchor(presenter: mapListPriorityPicker) }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            }
            .alert(
                pointMapRemovalTitle,
                isPresented: $isPointMapDeletionConfirmationPresented
            ) {
                Button("Remove", role: .destructive) {
                    let pointIDs = pendingPointMapDeletion
                    pendingPointMapDeletion = []
                    removePointMapEntries(pointIDs)
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {
                    pendingPointMapDeletion = []
                }
            } message: {
                Text(pointMapRemovalMessage)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Sort:")
                    .font(.subheadline)
                Picker("", selection: $draft.pointMapSortMode) {
                    ForEach(PointMapSortMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }

            // Every point, in or out of this PointMap — where a point is
            // deleted outright.
            Button("Manage Points\u{2026}") {
                openWindow(id: "manage-points")
            }
            .buttonStyle(.link)
            .font(.subheadline)
        }
    }

    /// The PointMap's points as the list and the map show them: the draft's
    /// entries in the chosen sort order.
    private var pointMapDisplayEntries: [PointMapEntryDraft] {
        switch draft.pointMapSortMode {
        case .creation:
            return draft.pointMapEntries
        case .alphabetical:
            return draft.pointMapEntries.sorted { lhs, rhs in
                lhs.point.name.localizedCaseInsensitiveCompare(rhs.point.name) == .orderedAscending
            }
        }
    }

    private func pointMapSyncExplicitFieldsFromRegion() {
        let region = draft.pointMapCurrentRegion
        draft.pointMapExplicitLat = String(format: "%.6f", region.center.latitude)
        draft.pointMapExplicitLng = String(format: "%.6f", region.center.longitude)
        let latDelta = max(region.span.latitudeDelta, 0.0001)
        let zoom = log2(360.0 / latDelta)
        draft.pointMapExplicitZoom = String(format: "%.2f", zoom)
    }

    private func applyExplicitPointMapViewport() {
        guard let lat = Double(draft.pointMapExplicitLat.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lng = Double(draft.pointMapExplicitLng.trimmingCharacters(in: .whitespacesAndNewlines)),
              let zoom = Double(draft.pointMapExplicitZoom.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            showToast(message: "Invalid viewport values.", style: .error)
            return
        }
        let clampedZoom = max(0.0, min(20.0, zoom))
        let delta = max(0.0001, 360.0 / pow(2.0, clampedZoom))
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
            span: MKCoordinateSpan(latitudeDelta: delta, longitudeDelta: delta)
        )
        draft.pointMapCurrentRegion = region
        draft.pointMapCameraPosition = .region(region)
        // Explicit entry directly updates the map's stored default viewport (what gets
        // saved when "set to current" is unchecked). It must NOT tick the checkbox —
        // that's a separate, user-controlled choice to instead capture the live viewport.
        draft.pointMapLoadedDefaultCenterLat = lat
        draft.pointMapLoadedDefaultCenterLng = lng
        draft.pointMapLoadedDefaultZoom = clampedZoom
    }

    private func resetPointMapState() {
        draft.pointMapTitle = ""
        draft.pointMapDescription = ""
        draft.pointMapEntries = []
        draft.pointMapRemovedEntries = [:]
        draft.pointMapSortMode = .creation
        draft.pointMapShowAllPointsInQuestion = true
        draft.pointMapPointSize = .medium
        draft.pointMapApplyCurrentViewport = false
        draft.pointMapLoadedDefaultCenterLat = nil
        draft.pointMapLoadedDefaultCenterLng = nil
        draft.pointMapLoadedDefaultZoom = nil
        let defaultRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90)
        )
        draft.pointMapCurrentRegion = defaultRegion
        draft.pointMapCameraPosition = .region(defaultRegion)
        pointMapSyncExplicitFieldsFromRegion()
        draft.boundaryPickerState.selectedIDs = []
        draft.boundaryPickerState.reload(appDatabase: appDatabase)
        draft.pointMapBoundaryGeometries = []
    }

    private func loadPointMapInto(instance: PointMapInstanceWithPoints) {
        draft.pointMapTitle = instance.instance.title
        draft.pointMapDescription = instance.instance.description
        // Each saved attachment, with the full point behind it (the instance
        // fetch carries only what a map renders).
        let pointsByID = (try? appDatabase.fetchPoints(ids: instance.points.map(\.pointID))) ?? [:]
        draft.pointMapEntries = instance.points.map { attached in
            PointMapEntryDraft(
                pointID: attached.pointID,
                attachmentID: attached.id,
                point: pointsByID[attached.pointID]?.properties ?? PointProperties(
                    name: attached.name,
                    hint: attached.hint,
                    latitude: attached.latitude,
                    longitude: attached.longitude
                ),
                settings: PointQuerySettings(attached),
                forwardInterval: attached.forwardInterval,
                reverseInterval: attached.reverseInterval
            )
        }
        draft.pointMapRemovedEntries = [:]
        draft.pointMapSortMode = .creation
        draft.pointMapShowAllPointsInQuestion = instance.instance.showAllPointsInQuestion
        draft.pointMapPointSize = instance.instance.pointSize
        draft.pointMapApplyCurrentViewport = false
        draft.pointMapLoadedDefaultCenterLat = instance.instance.defaultCenterLat
        draft.pointMapLoadedDefaultCenterLng = instance.instance.defaultCenterLng
        draft.pointMapLoadedDefaultZoom = instance.instance.defaultZoom
        let delta = max(0.0001, 360.0 / pow(2.0, max(0.0, min(20.0, instance.instance.defaultZoom))))
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: instance.instance.defaultCenterLat, longitude: instance.instance.defaultCenterLng),
            span: MKCoordinateSpan(latitudeDelta: delta, longitudeDelta: delta)
        )
        draft.pointMapCurrentRegion = region
        draft.pointMapCameraPosition = .region(region)
        pointMapSyncExplicitFieldsFromRegion()
        draft.boundaryPickerState.selectedIDs = Set(instance.boundaryIDs)
        draft.boundaryPickerState.reload(appDatabase: appDatabase)
        refreshBoundaryGeometries()
    }

    /// Reloads the overlay geometry for the boundaries checked in the picker
    /// (the draft's selection, in Add and Edit mode alike).
    private func refreshBoundaryGeometries() {
        let ids = draft.boundaryPickerState.selectedIDs
        guard !ids.isEmpty else {
            draft.pointMapBoundaryGeometries = []
            return
        }
        // Reuse the parsing path: fetch each boundary individually. For small
        // selections this is cheap; for large selections we accept the cost.
        var geometries: [BoundaryGeometry] = []
        geometries.reserveCapacity(ids.count)
        for option in draft.boundaryPickerState.options where ids.contains(option.id) {
            if let geo = try? appDatabase.fetchBoundaryGeometry(boundaryID: option.id) {
                geometries.append(BoundaryGeometry(
                    id: option.id,
                    name: option.boundary.name,
                    geometry: geo,
                    color: option.boundary.color
                ))
            }
        }
        draft.pointMapBoundaryGeometries = geometries
    }

    // Writes the boundary's border color to the DB immediately (a boundary's
    // color is a property of the boundary itself, shared across every instance
    // it appears on — not part of this editor's draft), then refreshes both
    // map editors' color sources.
    private func applyBoundaryColorChange(boundaryID: Int64, color: BoundaryColor) {
        do {
            try appDatabase.setBoundaryColor(boundaryID: boundaryID, color: color)
        } catch {
            showToast(message: "Failed to change boundary color.", style: .error)
            return
        }
        draft.boundaryPickerState.reload(appDatabase: appDatabase)
        draft.boundaryMapPickerState.reload(appDatabase: appDatabase)
        refreshBoundaryGeometries()
        refreshBoundaryMapGeometries()
        NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
    }

    /// RenamePopover commit: returns an error to show in place, or nil once
    /// the rename is saved. Like the color, a boundary's name belongs to the
    /// boundary itself (not this draft), so it is written to the DB at once
    /// and every draft copy of it is patched to match.
    private func commitBoundaryRename(boundaryID: Int64, currentName: String, newName: String) -> String? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Name cannot be empty." }
        guard trimmed != currentName else {
            boundaryMapRenameTarget = nil
            return nil
        }
        do {
            try appDatabase.renameBoundary(id: boundaryID, newName: trimmed)
        } catch {
            return "Rename failed: \(error.localizedDescription)"
        }
        boundaryMapRenameTarget = nil
        for index in draft.boundaryMapExistingAttachments.indices
        where draft.boundaryMapExistingAttachments[index].boundaryID == boundaryID {
            draft.boundaryMapExistingAttachments[index].name = trimmed
        }
        for index in draft.boundaryMapNewAttachments.indices
        where draft.boundaryMapNewAttachments[index].boundaryID == boundaryID {
            draft.boundaryMapNewAttachments[index].name = trimmed
        }
        draft.boundaryPickerState.reload(appDatabase: appDatabase)
        draft.boundaryMapPickerState.reload(appDatabase: appDatabase)
        refreshBoundaryGeometries()
        refreshBoundaryMapGeometries()
        NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
        showToast(message: "Renamed to \u{201C}\(trimmed)\u{201D}", style: .success)
        return nil
    }

    private func mapContextMenuActions(at localPoint: CGPoint, proxy: MapProxy) -> [MapMenuAction] {
        let hitRadius: CGFloat = 12
        for entry in pointMapDisplayEntries {
            let entryCoord = CLLocationCoordinate2D(latitude: entry.point.latitude, longitude: entry.point.longitude)
            guard let entryLocal = proxy.convert(entryCoord, to: .local) else { continue }
            let dx = entryLocal.x - localPoint.x
            let dy = entryLocal.y - localPoint.y
            if dx * dx + dy * dy <= hitRadius * hitRadius {
                let pointID = entry.pointID
                var actions: [MapMenuAction] = [
                    MapMenuAction(title: "Edit") { presentEditPointPopup(for: pointID) }
                ]
                // Resetting writes SRS state directly to the saved queries, so it's
                // only meaningful once the instance exists (Edit mode), matching the
                // points list's "Reset Queries" submenu.
                if mode == .edit {
                    actions.append(MapMenuAction(title: "Reset all queries") {
                        resetAllPointMapEntryQueries(pointID)
                    })
                }
                actions.append(MapMenuAction(title: "Remove from PointMap") { removePointMapEntries([pointID]) })
                return actions
            }
        }
        guard let coord = proxy.convert(localPoint, from: .local) else { return [] }
        // No "Add point here": adding always goes through the Add Point list,
        // where an existing point is found before a new one is made. The
        // coordinates can be copied and pasted into a new point's form.
        return [
            MapMenuAction(title: "Copy coordinates") {
                let text = "\(coord.latitude),\(coord.longitude)"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        ]
    }

    // Hit-tests a left double-click against the points and opens the edit popup
    // for the one under the cursor. Returns true when a point was hit (so the
    // catcher can swallow the event and prevent the map's double-click zoom).
    private func pointMapDoubleClickEdit(at localPoint: CGPoint, proxy: MapProxy) -> Bool {
        let hitRadius: CGFloat = 12
        for entry in pointMapDisplayEntries {
            let entryCoord = CLLocationCoordinate2D(latitude: entry.point.latitude, longitude: entry.point.longitude)
            guard let entryLocal = proxy.convert(entryCoord, to: .local) else { continue }
            let dx = entryLocal.x - localPoint.x
            let dy = entryLocal.y - localPoint.y
            if dx * dx + dy * dy <= hitRadius * hitRadius {
                presentEditPointPopup(for: entry.pointID)
                return true
            }
        }
        return false
    }

    /// The one way to add a point to the PointMap (the Add Point button and
    /// its shortcut): a list of EVERY point in the library to type into. The
    /// text filters it, best match first; choosing a row adds that existing
    /// point here. "Create point “text”" is pinned above the list and is the
    /// only way to make a new point — Return lands on it only when nothing
    /// matches, so a point that already exists is found before a second one
    /// is made. A point already in this PointMap is listed grayed out. The
    /// list closes after each choice.
    private func presentAddPointPicker() {
        guard let window = hostWindow ?? NSApp.keyWindow else { return }
        let rows = (try? appDatabase.fetchPointLibraryRows()) ?? []
        let listedIDs = Set(draft.pointMapEntries.map(\.pointID))
        let entries = rows.map { row in
            PointPickerEntry(
                row: row,
                displayName: fieldDisplayPlainText(row.point.properties.name),
                isListed: listedIDs.contains(row.id)
            )
        }
        let propertiesByPointID = Dictionary(
            rows.map { ($0.id, $0.point.properties) },
            uniquingKeysWith: { first, _ in first }
        )
        addPointPickerController.present(
            from: window,
            title: "Add Point",
            placeholder: "Point name\u{2026}",
            emptyText: rows.isEmpty ? "No points yet. Type a name to create one." : "No matching points.",
            itemsProvider: { text in
                PointPickerRanking.ranked(entries, for: text).map { entry in
                    PickerPanelItem(
                        id: entry.pointID,
                        title: entry.displayName.isEmpty ? "(unnamed)" : entry.displayName,
                        detail: entry.detail,
                        isSelectable: !entry.isListed
                    )
                }
            },
            width: 480,
            createRow: PickerPanelCreateRow(
                title: { "Create point \u{201C}\($0)\u{201D}" },
                create: { name in
                    // The list closes itself as this returns; the new point's
                    // form — a panel that closes on losing key status — must
                    // wait until this window is key again.
                    pendingNewPointName = name
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        presentPendingAutoEditPointIfReady()
                    }
                    return nil
                },
                isPinnedToTop: true
            )
        ) { item in
            guard let properties = propertiesByPointID[item.id] else { return }
            addPointMapEntry(pointID: item.id, point: properties)
        }
    }

    /// The form for a point that doesn't exist yet — reached only through the
    /// Add Point list's "Create point" row, with the name typed there.
    /// Submitting it creates the point in the library AT ONCE — it exists
    /// from then on whatever becomes of this PointMap's draft — and lists it
    /// here; its being in this PointMap, like its query settings, is written
    /// by the PointMap's save.
    private func presentAddPointPopup(initialName: String = "", from window: NSWindow? = NSApp.keyWindow) {
        pointMapEditingPointID = nil
        pointMapPointController.present(
            from: window,
            request: PointFormRequest(
                title: "Add Point",
                submitTitle: "Submit",
                name: initialName,
                querySettings: PointQuerySettings()
            )
        ) { result in
            do {
                let pointID = try appDatabase.createPoint(result.properties)
                NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                addPointMapEntry(
                    pointID: pointID,
                    point: result.properties,
                    settings: result.querySettings ?? PointQuerySettings()
                )
                return nil
            } catch {
                return "Couldn't create the point: \(error.localizedDescription)"
            }
        }
    }

    /// Lists a library point in this PointMap's draft. A saved point that was
    /// removed earlier in this session comes back as it was — same attachment,
    /// same intervals — since nothing of it has been deleted yet; a point
    /// already listed is left alone.
    private func addPointMapEntry(pointID: Int64, point: PointProperties, settings: PointQuerySettings = PointQuerySettings()) {
        guard !draft.pointMapEntries.contains(where: { $0.pointID == pointID }) else { return }
        if var restored = draft.pointMapRemovedEntries.removeValue(forKey: pointID) {
            restored.point = point
            draft.pointMapEntries.append(restored)
        } else {
            draft.pointMapEntries.append(PointMapEntryDraft(pointID: pointID, point: point, settings: settings))
        }
        // Show what was just added: its row selected (so the map highlights
        // it too) and scrolled into view.
        pointMapListSelection = [pointID]
        pointMapListScrollRequest = PointMapListScrollRequest(rowID: pointID)
    }

    /// Brings the PointMap draft back in step with the database after a
    /// change made somewhere else (see `PointMapDraftSync`, which holds the
    /// rules): reads what it needs, applies them, and writes back only what
    /// changed. Runs on every `memorDidChangeDatabase` (this editor's own
    /// writes included — it is idempotent) and when an Add tab is mounted
    /// again, since a tab that isn't showing hears no notifications.
    private func syncPointMapEntriesWithLibrary() {
        guard isPointMapSelected, isInitialLoadComplete else { return }

        // Edit mode follows the instance's own attachments too.
        var savedAttachments: [PointMapPoint]?
        if mode == .edit, editBaseline?.pointMap != nil, let instanceID = draft.loadedInstanceID {
            // The instance itself is gone (deleted elsewhere): nothing to
            // follow; leave the window as it is.
            guard let instance = try? appDatabase.fetchPointMapInstance(instanceID: instanceID) else { return }
            savedAttachments = instance.points
        }

        var sync = PointMapDraftSync(
            entries: draft.pointMapEntries,
            removedEntries: draft.pointMapRemovedEntries,
            baselinePoints: editBaseline?.pointMap?.points
        )
        let pointIDs = sync.pointIDsToFetch(savedAttachments: savedAttachments)
        guard !pointIDs.isEmpty,
              let library = try? appDatabase.fetchPoints(ids: Array(pointIDs)) else { return }
        sync.apply(library: library, savedAttachments: savedAttachments)

        // Assign only what changed: this runs for every database change in
        // the app, and each assignment re-renders the editor.
        if sync.entries != draft.pointMapEntries {
            draft.pointMapEntries = sync.entries
        }
        if sync.removedEntries != draft.pointMapRemovedEntries {
            draft.pointMapRemovedEntries = sync.removedEntries
        }
        if let baselinePoints = sync.baselinePoints, baselinePoints != editBaseline?.pointMap?.points {
            editBaseline?.pointMap?.points = baselinePoints
        }
        let listedIDs = Set(sync.entries.map(\.pointID))
        if !pointMapListSelection.isSubset(of: listedIDs) {
            pointMapListSelection.formIntersection(listedIDs)
        }
        // The form may be open on a point that just left the list.
        if pointMapPointController.isPresented,
           let editingPointID = pointMapEditingPointID,
           !listedIDs.contains(editingPointID) {
            pointMapPointController.close()
        }
        if sync.deletedListedCount > 0 {
            let message = sync.deletedListedCount == 1
                ? "1 point was deleted and has left this PointMap."
                : "\(sync.deletedListedCount) points were deleted and have left this PointMap."
            showToast(message: message, style: .success)
        }
    }

    /// Presents the Edit Point popup an open request asked for (a point row
    /// double-clicked in the Search window; Study's and the Query Preview's
    /// Edit Instance on a PointMap query) — only once this window IS key, and
    /// from this window. The popup is a key-taking panel that closes itself on
    /// resigning key, and SwiftUI's openWindow makes a new window key some time
    /// after the view has appeared and loaded (after its first layout, which
    /// for the PointMap editor's map view can outlast any fixed delay): the old
    /// 0.15 s timer presented the popup over the still-key opener, and the
    /// edit window taking key status a moment later killed it — the "flashes
    /// and disappears" report from Study mode (Nov 2026). So the request is
    /// parked in `pendingAutoEditPointID` and this runs from whichever comes
    /// last: the load, the host window's report, or the window becoming key.
    /// A short settle delay keeps the popup clear of the window's own
    /// ordering; another key change meanwhile restarts it (the nonce), and a
    /// check that fails leaves the request parked for the next key change.
    ///
    /// The same wait serves the Add Point list's "Create point": the list is
    /// a key panel that closes as the row is chosen, and the new point's form
    /// (`pendingNewPointName`) opens only once this window has taken key
    /// status back.
    private func presentPendingAutoEditPointIfReady() {
        guard pendingAutoEditPointID != nil || pendingNewPointName != nil,
              let window = hostWindow, window.isKeyWindow else { return }
        let nonce = UUID()
        autoEditPointSettleNonce = nonce
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard autoEditPointSettleNonce == nonce,
                  let window = hostWindow, window.isKeyWindow else { return }
            if let name = pendingNewPointName {
                pendingNewPointName = nil
                pendingAutoEditPointID = nil
                presentAddPointPopup(initialName: name, from: window)
                return
            }
            guard let pointID = pendingAutoEditPointID else { return }
            pendingAutoEditPointID = nil
            // Scroll to the point's row again now that the window is on
            // screen and settled: the request made at load time can reach
            // the list before a newly opened window has laid it out.
            pointMapListScrollRequest = PointMapListScrollRequest(rowID: pointID)
            presentEditPointPopup(for: pointID, from: window)
        }
    }

    /// A point of the loaded PointMap was opened from outside the editor (a
    /// point double-clicked in the Search window; Study's and the Query
    /// Preview's Edit Instance on a PointMap query): it becomes THE selection
    /// of the Points list — which is also what highlights it on the map (red,
    /// with the magenta locator ring) — its row is scrolled into view, and
    /// its Edit Point popup is parked to open once the window is key. Those
    /// callers name the point by its ATTACHMENT (what a query carries); the
    /// editor's own id for it is the library point's. A request for an
    /// attachment this PointMap's list doesn't hold does nothing.
    private func selectRequestedPoint(attachmentID: Int64) {
        guard let pointID = draft.pointMapEntries.first(where: { $0.attachmentID == attachmentID })?.pointID else {
            return
        }
        pointMapListSelection = [pointID]
        pointMapListScrollRequest = PointMapListScrollRequest(rowID: pointID)
        pendingAutoEditPointID = pointID
        presentPendingAutoEditPointIfReady()
    }

    /// `window` positions the popup and must be key, or the popup is dismissed
    /// the moment it opens: the key window for the user's own clicks, the
    /// editor's window for the parked auto-edit request.
    ///
    /// The form's two halves are saved differently. The POINT's fields (name,
    /// hint, coordinates) are written to the library as the form is saved,
    /// and so change on every PointMap showing the point — the form names
    /// the others. This PointMap's query settings go to the draft and wait
    /// for the PointMap's own save.
    private func presentEditPointPopup(for pointID: Int64, from window: NSWindow? = NSApp.keyWindow) {
        guard let entry = draft.pointMapEntries.first(where: { $0.pointID == pointID }) else { return }
        // Reset Due Date writes to a saved attachment's queries; a point this
        // PointMap hasn't saved has none, and passing no intervals hides the
        // buttons.
        let attachmentID = mode == .edit ? entry.attachmentID : nil
        let otherPointMaps = ((try? appDatabase.fetchPointMapUsages(pointID: pointID)) ?? [])
            .filter { $0.instanceID != draft.loadedInstanceID }
            .map { $0.title.isEmpty ? "(untitled)" : $0.title }
        pointMapEditingPointID = pointID
        pointMapPointController.present(
            from: window,
            request: PointFormRequest(
                title: "Edit Point",
                submitTitle: "Save",
                name: entry.point.name,
                hint: entry.point.hint,
                latitude: String(entry.point.latitude),
                longitude: String(entry.point.longitude),
                description: entry.point.description,
                source: entry.point.source,
                querySettings: entry.settings,
                forwardInterval: attachmentID == nil ? nil : entry.forwardInterval,
                reverseInterval: attachmentID == nil ? nil : entry.reverseInterval,
                onResetForward: {
                    guard let attachmentID else { return }
                    try? appDatabase.resetPointMapAttachmentDueDate(attachmentID: attachmentID, isReverse: false)
                    updatePointMapEntry(pointID) { $0.forwardInterval = 0 }
                },
                onResetReverse: {
                    guard let attachmentID else { return }
                    try? appDatabase.resetPointMapAttachmentDueDate(attachmentID: attachmentID, isReverse: true)
                    updatePointMapEntry(pointID) { $0.reverseInterval = 0 }
                },
                alsoInPointMaps: otherPointMaps
            )
        ) { result in
            guard let current = draft.pointMapEntries.first(where: { $0.pointID == pointID }) else { return nil }
            if result.properties != current.point {
                do {
                    try appDatabase.updatePoint(id: pointID, result.properties)
                    NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
                } catch {
                    return "Couldn't save the point: \(error.localizedDescription)"
                }
            }
            updatePointMapEntry(pointID) { entry in
                entry.point = result.properties
                entry.settings = result.querySettings ?? entry.settings
            }
            return nil
        }
    }

    /// Mutates one entry of the draft's point list in place.
    private func updatePointMapEntry(_ pointID: Int64, _ update: (inout PointMapEntryDraft) -> Void) {
        guard let index = draft.pointMapEntries.firstIndex(where: { $0.pointID == pointID }) else { return }
        update(&draft.pointMapEntries[index])
    }

    /// Takes points out of this PointMap's draft. Nothing is deleted: the
    /// points stay in the library, and a saved point's attachment (with its
    /// queries' progress) is only detached when the PointMap is saved — until
    /// then its entry is kept aside, to come back intact if the point is
    /// added again.
    private func removePointMapEntries(_ pointIDs: Set<Int64>) {
        for entry in draft.pointMapEntries where pointIDs.contains(entry.pointID) && entry.attachmentID != nil {
            draft.pointMapRemovedEntries[entry.pointID] = entry
        }
        draft.pointMapEntries.removeAll { pointIDs.contains($0.pointID) }
        pointMapListSelection.subtract(pointIDs)
    }

    private func requestRemovePointMapEntries(_ pointIDs: Set<Int64>) {
        guard !pointIDs.isEmpty else { return }
        pendingPointMapDeletion = pointIDs
        isPointMapDeletionConfirmationPresented = true
    }

    private var pointMapRemovalTitle: String {
        let count = pendingPointMapDeletion.count
        return count == 1
            ? "Remove this point from the PointMap?"
            : "Remove these \(count) points from the PointMap?"
    }

    private var pointMapRemovalMessage: String {
        pendingPointMapDeletion.count == 1
            ? "Its queries in this PointMap are deleted, with their study progress, when you save. The point itself stays in Manage Points."
            : "Their queries in this PointMap are deleted, with their study progress, when you save. The points themselves stay in Manage Points."
    }

    // A two-way binding from a row's control (a direction's checkbox or
    // priority badge) into one of the entry's drafted query settings, all of
    // which are written on save.
    private func pointMapSettingBinding<Value>(
        for pointID: Int64,
        _ keyPath: WritableKeyPath<PointQuerySettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                let settings = draft.pointMapEntries.first(where: { $0.pointID == pointID })?.settings
                return (settings ?? PointQuerySettings())[keyPath: keyPath]
            },
            set: { setPointMapEntries([pointID], keyPath, to: $0) }
        )
    }

    // Sets one drafted query setting across the given points: the list's
    // "Enable Queries" / "Disable Queries" submenus and its priority picker,
    // and a single row's own controls. A priority applies whether or not its
    // direction is enabled, so enabling it afterwards keeps the chosen value.
    private func setPointMapEntries<Value>(
        _ pointIDs: Set<Int64>,
        _ keyPath: WritableKeyPath<PointQuerySettings, Value>,
        to value: Value
    ) {
        for index in draft.pointMapEntries.indices where pointIDs.contains(draft.pointMapEntries[index].pointID) {
            draft.pointMapEntries[index].settings[keyPath: keyPath] = value
        }
    }

    /// Opens the priority picker for one direction of the selected points —
    /// the Points list's "Set Priority ▸ Forward… / Reverse…" — where the menu
    /// was. The points' shared drafted priority is checked.
    private func presentPointMapPriorityPicker(_ pointIDs: Set<Int64>, isReverse: Bool) {
        guard !pointIDs.isEmpty else { return }
        let keyPath: WritableKeyPath<PointQuerySettings, Int> = isReverse ? \.reversePriority : \.forwardPriority
        let priorities = Set(
            draft.pointMapEntries
                .filter { pointIDs.contains($0.pointID) }
                .map { $0.settings[keyPath: keyPath] }
        )
        mapListPriorityPicker.presentAtPointer(
            title: Self.mapQueryPriorityTitle(count: pointIDs.count, isReverse: isReverse, plural: "Points"),
            currentPriority: priorities.count == 1 ? priorities.first : nil
        ) { priority in
            setPointMapEntries(pointIDs, keyPath, to: priority)
        }
    }

    /// The map lists' picker heading: which direction's query priority, and
    /// for how many rows when several — "Forward Priority", "Reverse
    /// Priority of 3 Boundaries".
    private static func mapQueryPriorityTitle(count: Int, isReverse: Bool, plural: String) -> String {
        let direction = isReverse ? "Reverse" : "Forward"
        return count == 1 ? "\(direction) Priority" : "\(direction) Priority of \(count) \(plural)"
    }

    /// The saved attachments (this PointMap's rows, whose queries hold study
    /// progress) of the given points; a point this PointMap hasn't saved has
    /// none.
    private func pointMapAttachmentIDs(of pointIDs: Set<Int64>) -> [Int64] {
        draft.pointMapEntries
            .filter { pointIDs.contains($0.pointID) }
            .compactMap(\.attachmentID)
    }

    /// Zeroes the drafted display copies of intervals the database just reset.
    private func clearPointMapEntryIntervals(_ pointIDs: Set<Int64>, forward: Bool, reverse: Bool) {
        for index in draft.pointMapEntries.indices where pointIDs.contains(draft.pointMapEntries[index].pointID) {
            guard draft.pointMapEntries[index].attachmentID != nil else { continue }
            if forward { draft.pointMapEntries[index].forwardInterval = 0 }
            if reverse { draft.pointMapEntries[index].reverseInterval = 0 }
        }
    }

    // Resets both directions' SRS state for a single point (the map right-click
    // "Reset all queries" item).
    private func resetAllPointMapEntryQueries(_ pointID: Int64) {
        let attachmentIDs = pointMapAttachmentIDs(of: [pointID])
        guard !attachmentIDs.isEmpty else { return }
        do {
            let forward = try appDatabase.resetPointMapAttachmentDueDates(attachmentIDs: attachmentIDs, isReverse: false)
            let reverse = try appDatabase.resetPointMapAttachmentDueDates(attachmentIDs: attachmentIDs, isReverse: true)
            clearPointMapEntryIntervals([pointID], forward: true, reverse: true)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            showToast(message: "Reset due dates for \(forward + reverse) queries", style: .success)
        } catch {
            showToast(message: "Failed to reset due dates.", style: .error)
        }
    }

    // Reset the due dates for one query direction across all selected saved points
    // (Edit mode only — a point the PointMap hasn't saved has no queries yet). Writes
    // straight to the DB and reports how many queries were actually reset via a green toast.
    private func resetPointMapEntriesDueDates(_ pointIDs: Set<Int64>, isReverse: Bool) {
        let attachmentIDs = pointMapAttachmentIDs(of: pointIDs)
        guard !attachmentIDs.isEmpty else { return }
        do {
            let count = try appDatabase.resetPointMapAttachmentDueDates(attachmentIDs: attachmentIDs, isReverse: isReverse)
            clearPointMapEntryIntervals(pointIDs, forward: !isReverse, reverse: isReverse)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            showToast(message: "Reset due dates for \(count) queries", style: .success)
        } catch {
            showToast(message: "Failed to reset due dates.", style: .error)
        }
    }

    // Opens the "Move to a different PointMap…" picker for the selected points
    // (Edit mode only). Snapshots the drafted query settings up front so the
    // move writes what the sidebar shows, unsaved edits included.
    private func presentMovePointsPicker(_ pointIDs: Set<Int64>) {
        guard mode == .edit, !pointIDs.isEmpty else { return }
        let entries = draft.pointMapEntries.filter { pointIDs.contains($0.pointID) }
        guard !entries.isEmpty else { return }
        let maps = (try? appDatabase.fetchPointMapInstanceList()) ?? []
        let pointCount = entries.count
        movePointsPickerController.present(
            from: NSApp.keyWindow,
            title: pointCount == 1 ? "Move 1 Point to…" : "Move \(pointCount) Points to…",
            placeholder: "Search PointMaps…",
            emptyText: "No matching PointMaps.",
            items: maps.map { map in
                PickerPanelItem(
                    id: map.id,
                    title: map.title.isEmpty ? "(untitled)" : map.title,
                    detail: map.id == draft.loadedInstanceID ? "(current)" : nil,
                    isSelectable: map.id != draft.loadedInstanceID
                )
            }
        ) { target in
            movePointMapEntries(entries, to: target)
        }
    }

    // Moves the points to the chosen PointMap immediately (no save needed):
    // a saved point's attachment is re-parented in the DB — its enabled queries
    // keep their SRS state — and a point this PointMap hasn't saved is attached
    // to the target. The moved points then leave this editor's draft, so a
    // later save of the source instance doesn't touch them. A point the target
    // already has stays here and is reported.
    private func movePointMapEntries(_ entries: [PointMapEntryDraft], to target: PickerPanelItem) {
        guard let sourceInstanceID = draft.loadedInstanceID else { return }
        let drafts = entries.map(pointMapAttachmentDraft)
        do {
            let result = try appDatabase.movePointMapPoints(drafts, from: sourceInstanceID, to: target.id)
            let movedIDs = Set(result.movedPointIDs)
            draft.pointMapEntries.removeAll { movedIDs.contains($0.pointID) }
            // The move is already written, so the moved points leaving the
            // draft is not an unsaved change: they leave the baseline too.
            for pointID in movedIDs {
                editBaseline?.pointMap?.points.removeValue(forKey: pointID)
            }
            pointMapListSelection.subtract(movedIDs)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            let moved = movedIDs.count
            let skipped = result.skippedPointIDs.count
            var message = "Moved \(moved) \(moved == 1 ? "point" : "points") to \u{201C}\(target.title)\u{201D}."
            if skipped > 0 {
                message += " \(skipped) \(skipped == 1 ? "is" : "are") already there and stayed here."
            }
            showToast(message: message, style: moved > 0 ? .success : .error)
        } catch {
            showToast(message: "Failed to move points.", style: .error)
        }
    }

    /// An entry as the PointMap's save (and a move) writes it.
    private func pointMapAttachmentDraft(_ entry: PointMapEntryDraft) -> AppDatabase.PointMapAttachmentDraft {
        AppDatabase.PointMapAttachmentDraft(
            pointID: entry.pointID,
            forwardEnabled: entry.settings.forwardEnabled,
            reverseEnabled: entry.settings.reverseEnabled,
            forwardPriority: entry.settings.forwardPriority,
            reversePriority: entry.settings.reversePriority
        )
    }

    // MARK: - BoundaryMap editor

    private var boundaryMapEditor: some View {
        HStack(alignment: .top, spacing: 12) {
            boundaryMapMapPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            boundaryMapListPane
                .frame(width: 320)
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .background {
            PointMapShortcutKeyHandler(
                shortcutSettings: shortcutSettings,
                onAddQuery: { isBoundaryMapPickerPresented = true }
            )
        }
    }

    private var boundaryMapMapPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Name:")
                    .font(.subheadline)
                TextField("", text: $draft.boundaryMapTitle)
                    .solidFocusField()
            }

            HStack(spacing: 6) {
                Text("Description:")
                    .font(.subheadline)
                TextField("", text: $draft.boundaryMapDescription)
                    .solidFocusField()
            }

            MapReader { proxy in
                ZStack {
                    Map(position: $draft.boundaryMapCameraPosition) {
                        // The boundaries selected in the list on the right are
                        // highlighted as Study highlights the queried one — a
                        // purple border around a translucent purple fill
                        // (BoundaryHighlightStyle); the rest keep their own
                        // border color.
                        ForEach(boundaryMapEntriesInDrawOrder, id: \.id) { entry in
                            if let geo = boundaryMapGeometriesByBoundaryID[entry.boundaryID] {
                                let isSelected = boundaryMapListSelection.contains(entry.ref)
                                ForEach(Array(geo.geometry.rings.enumerated()), id: \.offset) { _, polygonRings in
                                    if let outer = polygonRings.first, outer.count >= 3 {
                                        MapPolygon(coordinates: outer.map(\.clLocation))
                                            .foregroundStyle(isSelected
                                                ? Color(nsColor: BoundaryHighlightStyle.fillColor)
                                                : Color.clear)
                                            .stroke(
                                                isSelected
                                                    ? Color(nsColor: BoundaryHighlightStyle.strokeColor)
                                                    : geo.color.swiftUIColor,
                                                lineWidth: 1.5
                                            )
                                    }
                                }
                            }
                        }
                    }
                    // Settings › Instances › BoundaryMap "Use satellite map in
                    // editor": on, the label-free imagery style Study's maps use
                    // (no city dots or names); off, the standard map.
                    .mapStyle(editorSettings.useSatelliteMapInBoundaryMapEditor ? .imagery(elevation: .flat) : .standard)
                    // .onEnd, not .continuous: per-frame writes to @Published draft
                    // properties re-render the whole editor on every pan/zoom frame,
                    // and no consumer of the region needs frame-rate updates.
                    .onMapCameraChange(frequency: .onEnd) { context in
                        draft.boundaryMapCurrentRegion = context.region
                        boundaryMapSyncExplicitFieldsFromRegion()
                    }

                    MapRightClickContextMenu { localPoint in
                        boundaryMapContextMenuActions(at: localPoint, proxy: proxy)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            }

            Toggle(isOn: $draft.boundaryMapShowAllBoundariesInQuestion) {
                Text("Show all boundaries on the question side of each query")
                    .font(.subheadline)
            }
            .toggleStyle(.checkbox)

            if mode == .edit {
                Toggle(isOn: $draft.boundaryMapApplyCurrentViewport) {
                    Text("Set each query's default map location and zoom to current")
                        .font(.subheadline)
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private var boundaryMapListPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                isBoundaryMapPickerPresented = true
            } label: {
                ShortcutLabel(title: "Add Boundary", action: .editorPointMapAddQuery)
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .popover(isPresented: $isBoundaryMapPickerPresented, arrowEdge: .bottom) {
                BoundaryPickerPopoverView(
                    state: draft.boundaryMapPickerState,
                    appDatabase: appDatabase,
                    onManage: {
                        isBoundaryMapPickerPresented = false
                        openWindow(id: "manage-boundaries")
                    }
                )
            }
            .onChange(of: draft.boundaryMapPickerState.selectedIDs) { oldValue, newValue in
                reconcileBoundaryMapPickerSelection(old: oldValue, new: newValue)
            }

            Divider()

            Group {
                if boundaryMapDisplayEntries.isEmpty {
                    Text("No boundaries yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    List(selection: $boundaryMapListSelection) {
                        ForEach(boundaryMapDisplayEntries, id: \.id) { entry in
                            BoundaryMapEntryRow(
                                name: entry.name,
                                color: boundaryMapColorsByBoundaryID[entry.boundaryID] ?? .red,
                                onSetColor: { color in
                                    applyBoundaryColorChange(boundaryID: entry.boundaryID, color: color)
                                },
                                forwardEnabled: boundaryMapForwardBinding(for: entry.ref),
                                reverseEnabled: boundaryMapReverseBinding(for: entry.ref),
                                forwardPriority: boundaryMapPriorityBinding(for: entry.ref, isReverse: false),
                                reversePriority: boundaryMapPriorityBinding(for: entry.ref, isReverse: true)
                            )
                            .tag(entry.ref)
                            .popover(item: scopedPopoverItem($boundaryMapRenameTarget, to: entry.ref), arrowEdge: .bottom) { _ in
                                RenamePopover(
                                    title: "Rename Boundary",
                                    placeholder: "Boundary Name",
                                    initialName: entry.name,
                                    onCommit: { newName in
                                        commitBoundaryRename(
                                            boundaryID: entry.boundaryID,
                                            currentName: entry.name,
                                            newName: newName
                                        )
                                    },
                                    onCancel: { boundaryMapRenameTarget = nil }
                                )
                            }
                        }
                    }
                    .listStyle(.inset)
                    .contextMenu(forSelectionType: BoundaryMapEntryRef.self) { refs in
                        if !refs.isEmpty {
                            // Renaming edits the boundary itself (app-wide,
                            // like its color), so it's a one-row action.
                            if refs.count == 1, let ref = refs.first {
                                Button("Rename…") { boundaryMapRenameTarget = ref }
                                Divider()
                            }
                            Menu("Enable Queries") {
                                Button("Forward") { setBoundaryMapEntriesEnabled(refs, forward: true, reverse: nil) }
                                Button("Reverse") { setBoundaryMapEntriesEnabled(refs, forward: nil, reverse: true) }
                                Button("All") { setBoundaryMapEntriesEnabled(refs, forward: true, reverse: true) }
                            }
                            Menu("Disable Queries") {
                                Button("Forward") { setBoundaryMapEntriesEnabled(refs, forward: false, reverse: nil) }
                                Button("Reverse") { setBoundaryMapEntriesEnabled(refs, forward: nil, reverse: false) }
                                Button("All") { setBoundaryMapEntriesEnabled(refs, forward: false, reverse: false) }
                            }
                            // Draft-only like enabling: written on save. Each
                            // item opens the priority picker where the menu was.
                            Menu("Set Priority") {
                                Button("Forward…") { presentBoundaryMapPriorityPicker(refs, isReverse: false) }
                                Button("Reverse…") { presentBoundaryMapPriorityPicker(refs, isReverse: true) }
                            }
                            // Resetting writes SRS state directly to the saved
                            // attachments, so it's only meaningful once the
                            // instance exists (Edit mode) — like PointMap.
                            if mode == .edit {
                                Menu("Reset Queries") {
                                    Button("Forward") { resetBoundaryMapEntriesDueDates(refs, isReverse: false) }
                                    Button("Reverse") { resetBoundaryMapEntriesDueDates(refs, isReverse: true) }
                                }
                            }
                            Menu("Change Color") {
                                Button("Red") { setBoundaryMapEntriesColor(refs, color: .red) }
                                Button("Blue") { setBoundaryMapEntriesColor(refs, color: .blue) }
                            }
                            Divider()
                            Button("Delete", role: .destructive) {
                                requestDeleteBoundaryMapEntries(refs)
                            }
                        }
                    }
                    .onDeleteCommand {
                        requestDeleteBoundaryMapEntries(boundaryMapListSelection)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { PriorityPickerAnchor(presenter: mapListPriorityPicker) }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            }
            .alert(
                boundaryMapDeletionTitle,
                isPresented: $isBoundaryMapDeletionConfirmationPresented
            ) {
                Button("Delete", role: .destructive) {
                    let refs = pendingBoundaryMapDeletion
                    pendingBoundaryMapDeletion = []
                    deleteBoundaryMapEntries(refs)
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {
                    pendingBoundaryMapDeletion = []
                }
            } message: {
                Text("This action is irreversible.")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Sort:")
                    .font(.subheadline)
                // Two radio-group pickers sharing one binding, so "Color" sits
                // beside "Creation order" instead of on a third row (a single
                // radioGroup picker can only lay out one column or one row).
                Picker("", selection: $draft.boundaryMapSortMode) {
                    ForEach([BoundaryMapSortMode.creation, .color], id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                Picker("", selection: $draft.boundaryMapSortMode) {
                    Text(BoundaryMapSortMode.alphabetical.displayName).tag(BoundaryMapSortMode.alphabetical)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        }
    }

    private struct BoundaryMapDisplayEntry {
        let ref: BoundaryMapEntryRef
        let boundaryID: Int64
        let name: String
        var id: String { ref.id }
    }

    private var boundaryMapDisplayEntries: [BoundaryMapDisplayEntry] {
        var entries: [BoundaryMapDisplayEntry] = []
        for attached in draft.boundaryMapExistingAttachments where !draft.boundaryMapDeletedExistingIDs.contains(attached.id) {
            entries.append(BoundaryMapDisplayEntry(
                ref: .existing(attached.id),
                boundaryID: attached.boundaryID,
                name: attached.name
            ))
        }
        for draft in draft.boundaryMapNewAttachments {
            entries.append(BoundaryMapDisplayEntry(
                ref: .new(draft.localID),
                boundaryID: draft.boundaryID,
                name: draft.name
            ))
        }
        switch draft.boundaryMapSortMode {
        case .creation:
            return entries
        case .alphabetical:
            return entries.sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        case .color:
            // Red boundaries first, then blue, each group alphabetical.
            let colors = boundaryMapColorsByBoundaryID
            return entries.sorted { lhs, rhs in
                let lhsColor = colors[lhs.boundaryID] ?? .red
                let rhsColor = colors[rhs.boundaryID] ?? .red
                if lhsColor != rhsColor { return lhsColor == .red }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    /// The map's draw order: the unselected boundaries, then the ones
    /// selected in the list — drawn last so a highlighted boundary's border
    /// and fill sit on top of its neighbours' borders.
    private var boundaryMapEntriesInDrawOrder: [BoundaryMapDisplayEntry] {
        let entries = boundaryMapDisplayEntries
        guard !boundaryMapListSelection.isEmpty else { return entries }
        return entries.filter { !boundaryMapListSelection.contains($0.ref) }
            + entries.filter { boundaryMapListSelection.contains($0.ref) }
    }

    private var boundaryMapGeometriesByBoundaryID: [Int64: BoundaryGeometry] {
        var map: [Int64: BoundaryGeometry] = [:]
        for geo in draft.boundaryMapGeometries {
            map[geo.id] = geo
        }
        return map
    }

    // Colors come from the picker's option list (always reloaded on editor
    // load/reset), not the attachment drafts — a boundary's color is shared
    // app-wide, not per-instance state.
    private var boundaryMapColorsByBoundaryID: [Int64: BoundaryColor] {
        var map: [Int64: BoundaryColor] = [:]
        for option in draft.boundaryMapPickerState.options {
            map[option.id] = option.boundary.color
        }
        return map
    }

    private func setBoundaryMapEntriesColor(_ refs: Set<BoundaryMapEntryRef>, color: BoundaryColor) {
        let boundaryIDs = Set(
            boundaryMapDisplayEntries
                .filter { refs.contains($0.ref) }
                .map(\.boundaryID)
        )
        for boundaryID in boundaryIDs {
            applyBoundaryColorChange(boundaryID: boundaryID, color: color)
        }
    }

    private func boundaryMapSyncExplicitFieldsFromRegion() {
        let region = draft.boundaryMapCurrentRegion
        draft.boundaryMapExplicitLat = String(format: "%.6f", region.center.latitude)
        draft.boundaryMapExplicitLng = String(format: "%.6f", region.center.longitude)
        let latDelta = max(region.span.latitudeDelta, 0.0001)
        let zoom = log2(360.0 / latDelta)
        draft.boundaryMapExplicitZoom = String(format: "%.2f", zoom)
    }

    private func applyExplicitBoundaryMapViewport() {
        guard let lat = Double(draft.boundaryMapExplicitLat.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lng = Double(draft.boundaryMapExplicitLng.trimmingCharacters(in: .whitespacesAndNewlines)),
              let zoom = Double(draft.boundaryMapExplicitZoom.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            showToast(message: "Invalid viewport values.", style: .error)
            return
        }
        let clampedZoom = max(0.0, min(20.0, zoom))
        let delta = max(0.0001, 360.0 / pow(2.0, clampedZoom))
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
            span: MKCoordinateSpan(latitudeDelta: delta, longitudeDelta: delta)
        )
        draft.boundaryMapCurrentRegion = region
        draft.boundaryMapCameraPosition = .region(region)
        // Explicit entry is a deliberate intent to set the default viewport, so commit it
        // on save (the editor checkbox ticks on to reflect this).
        draft.boundaryMapApplyCurrentViewport = true
    }

    private func resetBoundaryMapState() {
        draft.boundaryMapTitle = ""
        draft.boundaryMapDescription = ""
        draft.boundaryMapExistingAttachments = []
        draft.boundaryMapNewAttachments = []
        draft.boundaryMapDeletedExistingIDs = []
        draft.boundaryMapSortMode = .creation
        draft.boundaryMapShowAllBoundariesInQuestion = true
        draft.boundaryMapApplyCurrentViewport = false
        draft.boundaryMapLoadedDefaultCenterLat = nil
        draft.boundaryMapLoadedDefaultCenterLng = nil
        draft.boundaryMapLoadedDefaultZoom = nil
        let defaultRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90)
        )
        draft.boundaryMapCurrentRegion = defaultRegion
        draft.boundaryMapCameraPosition = .region(defaultRegion)
        boundaryMapSyncExplicitFieldsFromRegion()
        draft.boundaryMapPickerState.selectedIDs = []
        draft.boundaryMapPickerState.reload(appDatabase: appDatabase)
        draft.boundaryMapGeometries = []
    }

    private func loadBoundaryMapInto(instance: BoundaryMapInstanceWithBoundaries) {
        draft.boundaryMapTitle = instance.instance.title
        draft.boundaryMapDescription = instance.instance.description
        draft.boundaryMapExistingAttachments = instance.attachments
        draft.boundaryMapNewAttachments = []
        draft.boundaryMapDeletedExistingIDs = []
        draft.boundaryMapSortMode = .creation
        draft.boundaryMapShowAllBoundariesInQuestion = instance.instance.showAllBoundariesInQuestion
        draft.boundaryMapApplyCurrentViewport = false
        draft.boundaryMapLoadedDefaultCenterLat = instance.instance.defaultCenterLat
        draft.boundaryMapLoadedDefaultCenterLng = instance.instance.defaultCenterLng
        draft.boundaryMapLoadedDefaultZoom = instance.instance.defaultZoom
        let delta = max(0.0001, 360.0 / pow(2.0, max(0.0, min(20.0, instance.instance.defaultZoom))))
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: instance.instance.defaultCenterLat, longitude: instance.instance.defaultCenterLng),
            span: MKCoordinateSpan(latitudeDelta: delta, longitudeDelta: delta)
        )
        draft.boundaryMapCurrentRegion = region
        draft.boundaryMapCameraPosition = .region(region)
        boundaryMapSyncExplicitFieldsFromRegion()
        draft.boundaryMapPickerState.selectedIDs = Set(instance.attachments.map(\.boundaryID))
        draft.boundaryMapPickerState.reload(appDatabase: appDatabase)
        refreshBoundaryMapGeometries()
    }

    private func reconcileBoundaryMapPickerSelection(old: Set<Int64>, new: Set<Int64>) {
        let added = new.subtracting(old)
        let removed = old.subtracting(new)

        // boundaryID → attachment id for EVERY existing attachment, staged
        // deletions included (re-checking one below un-stages it).
        let existingIDs: [Int64: Int64] = draft.boundaryMapExistingAttachments.reduce(into: [:]) { acc, attached in
            acc[attached.boundaryID] = attached.id
        }

        for boundaryID in removed {
            if let attachmentID = existingIDs[boundaryID] {
                draft.boundaryMapDeletedExistingIDs.insert(attachmentID)
            } else {
                draft.boundaryMapNewAttachments.removeAll { $0.boundaryID == boundaryID }
            }
        }

        // Picker order, not Set order: a bulk Enable appends its new
        // attachments in the order the picker lists them.
        let pickerOrder = draft.boundaryMapPickerState.options.map(\.id)
        let orderedAdded = pickerOrder.filter(added.contains)
            + added.subtracting(pickerOrder).sorted()
        for boundaryID in orderedAdded {
            if let attachmentID = existingIDs[boundaryID] {
                // User re-toggled an existing attachment back on — un-stage its deletion.
                draft.boundaryMapDeletedExistingIDs.remove(attachmentID)
            } else {
                guard !draft.boundaryMapNewAttachments.contains(where: { $0.boundaryID == boundaryID }) else { continue }
                let name = draft.boundaryMapPickerState.options.first(where: { $0.id == boundaryID })?.boundary.name ?? ""
                draft.boundaryMapNewAttachments.append(BoundaryMapAttachmentDraft(
                    localID: UUID(),
                    boundaryID: boundaryID,
                    name: name
                ))
            }
        }

        refreshBoundaryMapGeometries()
    }

    private func refreshBoundaryMapGeometries() {
        let displayedBoundaryIDs = Set(boundaryMapDisplayEntries.map(\.boundaryID))
        guard !displayedBoundaryIDs.isEmpty else {
            draft.boundaryMapGeometries = []
            return
        }
        var geometries: [BoundaryGeometry] = []
        geometries.reserveCapacity(displayedBoundaryIDs.count)
        for option in draft.boundaryMapPickerState.options where displayedBoundaryIDs.contains(option.id) {
            if let geo = try? appDatabase.fetchBoundaryGeometry(boundaryID: option.id) {
                geometries.append(BoundaryGeometry(
                    id: option.id,
                    name: option.boundary.name,
                    geometry: geo,
                    color: option.boundary.color
                ))
            }
        }
        draft.boundaryMapGeometries = geometries
    }

    private func boundaryMapContextMenuActions(at localPoint: CGPoint, proxy: MapProxy) -> [MapMenuAction] {
        guard let coord = proxy.convert(localPoint, from: .local) else { return [] }
        for entry in boundaryMapDisplayEntries.reversed() {
            guard let geometry = boundaryMapGeometriesByBoundaryID[entry.boundaryID] else { continue }
            if boundaryContains(coordinate: coord, geometry: geometry.geometry) {
                let ref = entry.ref
                return [MapMenuAction(title: "Delete") { removeBoundaryMapEntry(ref) }]
            }
        }
        return []
    }

    private func removeBoundaryMapEntry(_ ref: BoundaryMapEntryRef) {
        switch ref {
        case .existing(let id):
            guard let attached = draft.boundaryMapExistingAttachments.first(where: { $0.id == id }) else { return }
            draft.boundaryMapDeletedExistingIDs.insert(id)
            draft.boundaryMapPickerState.selectedIDs.remove(attached.boundaryID)
        case .new(let localID):
            guard let attachmentDraft = draft.boundaryMapNewAttachments.first(where: { $0.localID == localID }) else { return }
            draft.boundaryMapNewAttachments.removeAll { $0.localID == localID }
            draft.boundaryMapPickerState.selectedIDs.remove(attachmentDraft.boundaryID)
        }
        refreshBoundaryMapGeometries()
    }

    private func deleteBoundaryMapEntries(_ refs: Set<BoundaryMapEntryRef>) {
        for ref in refs {
            removeBoundaryMapEntry(ref)
        }
        boundaryMapListSelection.subtract(refs)
    }

    private func requestDeleteBoundaryMapEntries(_ refs: Set<BoundaryMapEntryRef>) {
        guard !refs.isEmpty else { return }
        pendingBoundaryMapDeletion = refs
        isBoundaryMapDeletionConfirmationPresented = true
    }

    private var boundaryMapDeletionTitle: String {
        let count = pendingBoundaryMapDeletion.count
        return count == 1
            ? "Are you sure you want to delete this boundary?"
            : "Are you sure you want to delete these \(count) boundaries?"
    }

    // Two-way bindings from a row's checkboxes into the backing attachment arrays.
    private func boundaryMapForwardBinding(for ref: BoundaryMapEntryRef) -> Binding<Bool> {
        Binding(
            get: { boundaryMapEntryFlags(for: ref).forward },
            set: { setBoundaryMapEntryFlags(for: ref, forward: $0, reverse: nil) }
        )
    }

    private func boundaryMapReverseBinding(for ref: BoundaryMapEntryRef) -> Binding<Bool> {
        Binding(
            get: { boundaryMapEntryFlags(for: ref).reverse },
            set: { setBoundaryMapEntryFlags(for: ref, forward: nil, reverse: $0) }
        )
    }

    private func boundaryMapEntryFlags(for ref: BoundaryMapEntryRef) -> (forward: Bool, reverse: Bool) {
        switch ref {
        case .existing(let id):
            guard let attached = draft.boundaryMapExistingAttachments.first(where: { $0.id == id }) else { return (true, false) }
            return (attached.forwardEnabled, attached.reverseEnabled)
        case .new(let localID):
            guard let draft = draft.boundaryMapNewAttachments.first(where: { $0.localID == localID }) else { return (true, false) }
            return (draft.forwardEnabled, draft.reverseEnabled)
        }
    }

    private func setBoundaryMapEntriesEnabled(_ refs: Set<BoundaryMapEntryRef>, forward: Bool?, reverse: Bool?) {
        for ref in refs {
            setBoundaryMapEntryFlags(for: ref, forward: forward, reverse: reverse)
        }
    }

    // A boundary direction's drafted query priority (written on save).
    private func boundaryMapPriorityBinding(for ref: BoundaryMapEntryRef, isReverse: Bool) -> Binding<Int> {
        Binding(
            get: {
                switch ref {
                case .existing(let id):
                    guard let attached = draft.boundaryMapExistingAttachments.first(where: { $0.id == id }) else { return QUERY_PRIORITY_DEFAULT }
                    return isReverse ? attached.reversePriority : attached.forwardPriority
                case .new(let localID):
                    guard let entry = draft.boundaryMapNewAttachments.first(where: { $0.localID == localID }) else { return QUERY_PRIORITY_DEFAULT }
                    return isReverse ? entry.reversePriority : entry.forwardPriority
                }
            },
            set: { setBoundaryMapEntriesPriority([ref], isReverse: isReverse, priority: $0) }
        )
    }

    /// Opens the priority picker for one direction of the selected
    /// boundaries — the list's "Set Priority ▸ Forward… / Reverse…" — where
    /// the menu was; mirrors the PointMap list.
    private func presentBoundaryMapPriorityPicker(_ refs: Set<BoundaryMapEntryRef>, isReverse: Bool) {
        guard !refs.isEmpty else { return }
        let priorities = Set(refs.compactMap { ref -> Int? in
            switch ref {
            case .existing(let id):
                guard let attached = draft.boundaryMapExistingAttachments.first(where: { $0.id == id }) else { return nil }
                return isReverse ? attached.reversePriority : attached.forwardPriority
            case .new(let localID):
                guard let attachment = draft.boundaryMapNewAttachments.first(where: { $0.localID == localID }) else { return nil }
                return isReverse ? attachment.reversePriority : attachment.forwardPriority
            }
        })
        mapListPriorityPicker.presentAtPointer(
            title: Self.mapQueryPriorityTitle(count: refs.count, isReverse: isReverse, plural: "Boundaries"),
            currentPriority: priorities.count == 1 ? priorities.first : nil
        ) { priority in
            setBoundaryMapEntriesPriority(refs, isReverse: isReverse, priority: priority)
        }
    }

    // Bulk-sets one direction's drafted priority (the pick made in the
    // boundaries list's priority picker), enabled or not — mirrors the
    // PointMap list.
    private func setBoundaryMapEntriesPriority(_ refs: Set<BoundaryMapEntryRef>, isReverse: Bool, priority: Int) {
        for ref in refs {
            switch ref {
            case .existing(let id):
                guard let index = draft.boundaryMapExistingAttachments.firstIndex(where: { $0.id == id }) else { continue }
                if isReverse {
                    draft.boundaryMapExistingAttachments[index].reversePriority = priority
                } else {
                    draft.boundaryMapExistingAttachments[index].forwardPriority = priority
                }
            case .new(let localID):
                guard let index = draft.boundaryMapNewAttachments.firstIndex(where: { $0.localID == localID }) else { continue }
                if isReverse {
                    draft.boundaryMapNewAttachments[index].reversePriority = priority
                } else {
                    draft.boundaryMapNewAttachments[index].forwardPriority = priority
                }
            }
        }
    }

    // Reset the due dates for one query direction across all selected saved
    // attachments (Edit mode only — new attachments have no persisted queries
    // yet). Writes straight to the DB and reports how many queries were
    // actually reset via a green toast, mirroring the PointMap list.
    private func resetBoundaryMapEntriesDueDates(_ refs: Set<BoundaryMapEntryRef>, isReverse: Bool) {
        let attachmentIDs = refs.compactMap { ref -> Int64? in
            if case .existing(let id) = ref { return id }
            return nil
        }
        guard !attachmentIDs.isEmpty else { return }
        do {
            let count = try appDatabase.resetBoundaryMapAttachmentDueDates(attachmentIDs: attachmentIDs, isReverse: isReverse)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            showToast(message: "Reset due dates for \(count) queries", style: .success)
        } catch {
            showToast(message: "Failed to reset due dates.", style: .error)
        }
    }

    private func setBoundaryMapEntryFlags(for ref: BoundaryMapEntryRef, forward: Bool?, reverse: Bool?) {
        switch ref {
        case .existing(let id):
            guard let index = draft.boundaryMapExistingAttachments.firstIndex(where: { $0.id == id }) else { return }
            if let forward { draft.boundaryMapExistingAttachments[index].forwardEnabled = forward }
            if let reverse { draft.boundaryMapExistingAttachments[index].reverseEnabled = reverse }
        case .new(let localID):
            guard let index = draft.boundaryMapNewAttachments.firstIndex(where: { $0.localID == localID }) else { return }
            if let forward { draft.boundaryMapNewAttachments[index].forwardEnabled = forward }
            if let reverse { draft.boundaryMapNewAttachments[index].reverseEnabled = reverse }
        }
    }

    private var fieldsSection: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear
                        .frame(height: 0)
                        .id("fieldsSectionTop")

                    if draft.selectedTypeID == nil {
                        // Render nothing while the initial load is still resolving a
                        // type, so the empty-state text doesn't flash on new tabs.
                        if isInitialLoadComplete {
                            Text("No types are available.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if draft.fields.isEmpty, draft.loadedTypeID != draft.selectedTypeID {
                        // Fields for the newly selected type are still loading.
                    } else if draft.fields.isEmpty {
                        Text("This type has no fields.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        fieldEditors
                    }

                    if isPersonSelected {
                        PersonSlotsEditor(appDatabase: appDatabase, draft: draft)
                        PersonOfficesEditor(
                            appDatabase: appDatabase,
                            draft: draft,
                            focusController: focusController,
                            onSubmit: submitInstance,
                            onRequestHyperlink: { textView in
                                hyperlinkSearchController.present(
                                    appDatabase: appDatabase,
                                    from: textView
                                )
                            }
                        )
                    }

                    if draft.selectedTypeID != nil {
                        collectionChecklistSection
                            .id("collectionsSection")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .onChange(of: collectionsScrollNonce) { _, _ in
                DispatchQueue.main.async {
                    proxy.scrollTo("collectionsSection", anchor: .bottom)
                }
            }
            .onChange(of: requestNonce) { _, _ in
                guard mode == .edit else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo("fieldsSectionTop", anchor: .top)
                }
            }
            .onChange(of: openNonce) { _, _ in
                // Add mode: the window was (re)opened — reset the scroll to the top.
                DispatchQueue.main.async {
                    proxy.scrollTo("fieldsSectionTop", anchor: .top)
                }
            }
            .onChange(of: addScrollNonce) { _, _ in
                // Add mode: an instance was just added — reset the scroll to the top.
                DispatchQueue.main.async {
                    proxy.scrollTo("fieldsSectionTop", anchor: .top)
                }
            }
            .onChange(of: draft.pendingDuplicateSourceInstanceID) { _, newValue in
                guard mode == .add, newValue != nil else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo("fieldsSectionTop", anchor: .top)
                }
            }
        }
    }

    private var queryTypesPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Query Types")
                .font(.headline)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if draft.selectedTypeID == nil {
                            Text("No types are available.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if draft.queryTypes.isEmpty && !isPersonSelected {
                            Text("This type has no query types.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            if !draft.queryTypes.isEmpty {
                                queryTypeCheckboxList
                            }
                            if isPersonSelected {
                                PersonQueryChecklist(
                                    draft: draft,
                                    mode: mode,
                                    highlightedRowID: highlightedQueryRowKey,
                                    onPreview: { kind, partnerEntryID, officeEntryID in
                                        openPersonQueryPreview(kind: kind, partnerEntryID: partnerEntryID, officeEntryID: officeEntryID)
                                    },
                                    onResetDueDate: { kind, partnerEntryID, officeEntryID in
                                        resetPersonQueryDueDate(kind: kind, partnerEntryID: partnerEntryID, officeEntryID: officeEntryID)
                                    }
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .onChange(of: highlightedQueryRowKey) { _, key in
                    guard let key else { return }
                    proxy.scrollTo("query-type-row-\(key)", anchor: nil)
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }

    private var fieldEditors: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwiftUI.ForEach(draft.fields) { field in
                if field.fieldType == .sex {
                    InstanceSexFieldEditor(
                        fieldName: field.name,
                        value: binding(for: field.id)
                    )
                } else if field.fieldType == .boolean {
                    InstanceBooleanFieldEditor(
                        fieldName: field.name,
                        value: binding(for: field.id),
                        isSticky: draft.stickyFieldIDs.contains(field.id),
                        showStickyToggle: mode == .add,
                        onToggleSticky: {
                            if let selectedTypeID = draft.selectedTypeID {
                                toggleSticky(typeID: selectedTypeID, fieldID: field.id)
                            }
                        }
                    )
                } else {
                    InstanceFieldEditor(
                        fieldName: field.name,
                        text: binding(for: field.id),
                        focusController: focusController,
                        fieldID: field.id,
                        isSticky: draft.stickyFieldIDs.contains(field.id),
                        showStickyToggle: mode == .add,
                        isCollapsed: draft.collapsedFieldIDs.contains(field.id),
                        onToggleSticky: {
                            if let selectedTypeID = draft.selectedTypeID {
                                toggleSticky(typeID: selectedTypeID, fieldID: field.id)
                            }
                        },
                        onToggleCollapsed: {
                            if let selectedTypeID = draft.selectedTypeID {
                                toggleCollapsed(typeID: selectedTypeID, fieldID: field.id)
                            }
                        },
                        onSubmit: submitInstance,
                        onRequestHyperlink: { textView in
                            hyperlinkSearchController.present(
                                appDatabase: appDatabase,
                                from: textView
                            )
                        },
                        onMoveToNextField: {
                            focusNextField(after: field.id)
                        },
                        onMoveToPreviousField: {
                            focusPreviousField(before: field.id)
                        },
                        dedupesTrailingLineBreak: true
                    )
                }
            }
        }
    }

    // The checklist's display order — also the order the keyboard highlight
    // walks through: by id, and for an instance of a type extension the
    // inherited (parent's) query types first, then the extension's own.
    private var displayedQueryTypes: [QueryType] {
        let selectedTypeID = draft.selectedTypeID
        return draft.queryTypes.sorted { lhs, rhs in
            let lhsIsOwn = lhs.typeID == selectedTypeID
            let rhsIsOwn = rhs.typeID == selectedTypeID
            if lhsIsOwn != rhsIsOwn { return !lhsIsOwn }
            return lhs.id < rhs.id
        }
    }

    // A user query type's drafted priority (written on save while checked).
    private func queryPriorityBinding(for queryTypeID: Int64) -> Binding<Int> {
        Binding(
            get: { draft.queryPrioritiesByQueryTypeID[queryTypeID] ?? QUERY_PRIORITY_DEFAULT },
            set: { draft.queryPrioritiesByQueryTypeID[queryTypeID] = $0 }
        )
    }

    private func setQueryTypeChecked(_ queryType: QueryType, isSelected: Bool) {
        if isSelected {
            draft.selectedQueryTypeIDs.insert(queryType.id)
            if mode == .edit {
                draft.queryIntervalsByQueryTypeID[queryType.id] = 0
            }
        } else {
            draft.selectedQueryTypeIDs.remove(queryType.id)
            draft.queryIntervalsByQueryTypeID.removeValue(forKey: queryType.id)
        }
        if mode == .add, let typeID = draft.selectedTypeID {
            try? appDatabase.setTypeQueryDefault(
                typeID: typeID,
                queryTypeID: queryType.id,
                isEnabled: isSelected
            )
        }
    }

    // MARK: - Query type keyboard highlight

    /// The highlightable rows in display order: the user query types
    /// ("qt:<id>"), then — for a Person — the built-in checklist's rows
    /// (relationship kinds with the per-partner "Children with" rows, then the
    /// offices and All Offices), keyed by the checklist's own row ids.
    private var queryHighlightRowKeys: [String] {
        var keys = displayedQueryTypes.map { "qt:\($0.id)" }
        if isPersonSelected {
            keys += PersonQueryChecklist.rowIDs(draft: draft)
        }
        return keys
    }

    private func toggleQueryTypeHighlightActivation() {
        if highlightedQueryRowKey != nil {
            highlightedQueryRowKey = nil
        } else {
            highlightedQueryRowKey = queryHighlightRowKeys.first
        }
    }

    private func moveQueryTypeHighlight(by delta: Int) {
        let keys = queryHighlightRowKeys
        guard !keys.isEmpty else { return }
        guard let current = highlightedQueryRowKey,
              let index = keys.firstIndex(of: current) else {
            highlightedQueryRowKey = keys.first
            return
        }
        // Wrap around at both ends.
        highlightedQueryRowKey = keys[(index + delta + keys.count) % keys.count]
    }

    private func toggleHighlightedQueryTypeChecked() {
        guard let key = highlightedQueryRowKey else { return }
        if key.hasPrefix("qt:") {
            guard let id = Int64(key.dropFirst(3)),
                  let queryType = draft.queryTypes.first(where: { $0.id == id }) else { return }
            setQueryTypeChecked(queryType, isSelected: !draft.selectedQueryTypeIDs.contains(id))
        } else if isPersonSelected {
            PersonQueryChecklist.toggleEnabled(rowID: key, draft: draft, mode: mode)
        }
    }

    private var queryTypeCheckboxList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(displayedQueryTypes) { queryType in
                HStack(spacing: 12) {
                    Toggle(
                        queryType.name,
                        isOn: Binding(
                            get: { draft.selectedQueryTypeIDs.contains(queryType.id) },
                            set: { isSelected in
                                setQueryTypeChecked(queryType, isSelected: isSelected)
                            }
                        )
                    )
                    .toggleStyle(.checkbox)

                    Button {
                        openPreview(queryTypeID: queryType.id)
                    } label: {
                        Image(systemName: "eye")
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                    .help("Preview")

                    if draft.selectedQueryTypeIDs.contains(queryType.id) {
                        PriorityMenu(
                            priority: queryPriorityBinding(for: queryType.id),
                            effectivePriority: draft.instancePriority
                        )
                    }

                    if mode == .edit, let loadedInstanceID = draft.loadedInstanceID {
                        if let interval = draft.queryIntervalsByQueryTypeID[queryType.id] {
                            if interval == 0 {
                                Text("New")
                                    .font(.subheadline)
                                    .foregroundStyle(Color.blue)
                            } else {
                                Text(formatStudyInterval(interval))
                                    .font(.subheadline)
                                    .foregroundStyle(interval < 86_400 ? Color.red : Color.green)

                                Button {
                                    resetQueryDueDate(instanceID: loadedInstanceID, queryTypeID: queryType.id)
                                } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                        .foregroundStyle(.gray)
                                }
                                .buttonStyle(.plain)
                                .help("Reset Due Date")
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .overlay {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke("qt:\(queryType.id)" == highlightedQueryRowKey ? Color.blue : Color.clear, lineWidth: 1)
                }
                .id("query-type-row-qt:\(queryType.id)")
            }
        }
    }

    private var filteredCollectionItems: [CollectionChecklistItem] {
        let trimmedQuery = collectionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching: [CollectionChecklistItem]
        if trimmedQuery.isEmpty {
            matching = allCollectionItems
        } else {
            matching = allCollectionItems.filter {
                $0.name.localizedCaseInsensitiveContains(trimmedQuery)
            }
        }
        // Pinned collections sort to the top, even when a search is active. The search still
        // filters everything (a pinned collection that doesn't match is hidden); among the
        // matches, pinned ones come first. Stable partition preserves order within each group.
        let pinned = matching.filter(\.isPinned)
        let unpinned = matching.filter { !$0.isPinned }
        return pinned + unpinned
    }

    // Moves the highlighted collection ("C") up/down the visible list, wrapping around
    // from the top to the bottom and vice versa.
    private func moveHighlight(by delta: Int) {
        let items = filteredCollectionItems
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == highlightedCollectionID } ?? 0
        let next = ((current + delta) % items.count + items.count) % items.count
        highlightedCollectionID = items[next].id
    }

    /// Keeps the highlight ("C") consistent with the visible list: while the
    /// search field is focused, a non-empty list always has one highlighted
    /// row — the current one if it is still visible, else the first — and an
    /// empty list (or an unfocused field) has none. Run on every change to the
    /// query, the items, or the focus, so results reappearing after a
    /// zero-match filter, or a reload while focused, never leave the list
    /// highlight-less.
    private func reconcileCollectionHighlight() {
        guard isCollectionSearchFocused else {
            highlightedCollectionID = nil
            return
        }
        let items = filteredCollectionItems
        if let id = highlightedCollectionID, items.contains(where: { $0.id == id }) { return }
        highlightedCollectionID = items.first?.id
    }

    // Toggles whether the highlighted collection is selected, without changing focus.
    private func toggleHighlightedCollection() {
        guard let id = highlightedCollectionID else { return }
        if draft.selectedCollectionIDs.contains(id) {
            draft.selectedCollectionIDs.remove(id)
        } else {
            checkCollection(id)
        }
    }

    /// Checks a collection for the draft — every checking path goes through
    /// here. Joining raises the draft's instance priority to the collection's
    /// default priority when that is higher; unchecking never touches it.
    /// (Saving writes the draft priority; setInstanceCollections applies no
    /// raise of its own, so a priority lowered after checking stays lowered.)
    private func checkCollection(_ collectionID: Int64) {
        guard draft.selectedCollectionIDs.insert(collectionID).inserted else { return }
        // Read fresh, not from allCollectionItems: the Add window outlives
        // edits made on the Collections page.
        guard let defaultPriority = try? appDatabase.fetchCollectionDefaultPriority(collectionID: collectionID),
              defaultPriority > draft.instancePriority else { return }
        draft.instancePriority = defaultPriority
        let name = allCollectionItems.first(where: { $0.id == collectionID })?.name ?? "collection"
        showToast(
            message: "Priority raised to \(defaultPriority) (\u{201C}\(name)\u{201D} default).",
            style: .success
        )
    }

    private var collectionChecklistSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Collections")
                    .font(.headline)

                if !draft.selectedCollectionIDs.isEmpty {
                    Text("(\(draft.selectedCollectionIDs.count) selected)")
                        .font(.headline)
                        .foregroundStyle(.blue)
                }

                Spacer(minLength: 0)

                Button {
                    newCollectionName = ""
                    isNewCollectionPopoverPresented = true
                } label: {
                    Label("Add", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $isNewCollectionPopoverPresented, arrowEdge: .bottom) {
                    newCollectionPopover
                }
            }

            CollectionSearchTextField(
                text: $collectionSearchQuery,
                focusController: focusController,
                onTab: { focusNextField(after: nil) },
                onBackTab: { focusPreviousField(before: nil) },
                onMoveUp: { moveHighlight(by: -1) },
                onMoveDown: { moveHighlight(by: 1) },
                onToggleHighlighted: { toggleHighlightedCollection() },
                onFocusGained: {
                    isCollectionSearchFocused = true
                    reconcileCollectionHighlight()
                },
                onFocusLost: {
                    isCollectionSearchFocused = false
                    reconcileCollectionHighlight()
                }
            )
            .frame(height: 22)

            if allCollectionItems.isEmpty {
                Text("No collections.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            } else if filteredCollectionItems.isEmpty {
                Text("No matching collections.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(filteredCollectionItems) { item in
                                CollectionChecklistRow(
                                    item: item,
                                    isChecked: draft.selectedCollectionIDs.contains(item.id),
                                    isHighlighted: item.id == highlightedCollectionID,
                                    onToggleCheck: { isChecked in
                                        if isChecked {
                                            checkCollection(item.id)
                                        } else {
                                            draft.selectedCollectionIDs.remove(item.id)
                                        }
                                    },
                                    onTogglePin: {
                                        togglePin(for: item)
                                    }
                                )
                                .id(item.id)
                            }
                        }
                        .background(ScrollBubbleBlocker())
                    }
                    .frame(maxHeight: 260)
                    .onChange(of: highlightedCollectionID) { _, newValue in
                        guard let newValue else { return }
                        DispatchQueue.main.async {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
        .onChange(of: collectionSearchQuery) { _, _ in
            reconcileCollectionHighlight()
        }
        .onChange(of: allCollectionItems) { _, _ in
            reconcileCollectionHighlight()
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }

    private func presentAdvancedSettings() {
        let kind: AdvancedSettingsKind = isPointMapSelected
            ? .pointMap
            : (isBoundaryMapSelected ? .boundaryMap : .standard)
        advancedSettingsController.present(
            from: NSApp.keyWindow,
            draft: draft,
            kind: kind,
            onApplyPointMapViewport: applyExplicitPointMapViewport,
            onApplyBoundaryMapViewport: applyExplicitBoundaryMapViewport
        )
    }

    private var newCollectionPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Collection")
                .font(.headline)

            TextField("Collection Name", text: $newCollectionName)
                .solidFocusField()
                .focused($isNewCollectionFieldFocused)
                .onSubmit {
                    createCollectionFromPopover()
                }

            if AppDatabase.nameStartsWithDigit(newCollectionName) {
                Text("A collection name cannot start with a digit.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    isNewCollectionPopoverPresented = false
                }

                Button("Add") {
                    createCollectionFromPopover()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || AppDatabase.nameStartsWithDigit(newCollectionName)
                )
            }
        }
        .padding(16)
        .frame(width: 280)
        .onAppear {
            DispatchQueue.main.async {
                isNewCollectionFieldFocused = true
            }
        }
    }

    // Creates the collection immediately, then checks it for this instance's
    // draft (persisted with the rest of the draft on save, like any checkbox).
    private func createCollectionFromPopover() {
        let trimmed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !AppDatabase.nameStartsWithDigit(trimmed) else { return }
        do {
            let collection = try appDatabase.createCollection(name: trimmed)
            isNewCollectionPopoverPresented = false
            collectionSearchQuery = ""
            loadCollectionItems()
            checkCollection(collection.id)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
        } catch {
            showToast(message: "Failed to add collection.", style: .error)
        }
    }

    private func togglePin(for item: CollectionChecklistItem) {
        guard let selectedTypeID = draft.selectedTypeID else { return }
        let newPinned = !item.isPinned
        do {
            try appDatabase.setPinnedCollection(typeID: selectedTypeID, collectionID: item.id, isPinned: newPinned)
            if let index = allCollectionItems.firstIndex(where: { $0.id == item.id }) {
                allCollectionItems[index] = CollectionChecklistItem(
                    id: item.id,
                    name: item.name,
                    isPinned: newPinned
                )
            }
        } catch {
            showToast(message: "Failed to update pin.", style: .error)
        }
    }

    @MainActor
    private func loadCollectionItems() {
        guard let selectedTypeID = draft.selectedTypeID else {
            allCollectionItems = []
            return
        }
        do {
            allCollectionItems = try appDatabase.fetchCollectionChecklistItems(forTypeID: selectedTypeID)
        } catch {
            allCollectionItems = []
        }
    }

    @MainActor
    private func loadInitialData() async {
        defer {
            isInitialLoadComplete = true
            // A restored Add tab's PointMap draft was out of sight — and out
            // of earshot of database changes — while another tab showed.
            syncPointMapEntriesWithLibrary()
        }
        do {
            types = try appDatabase.fetchTypesOrderedByID()
            if mode == .edit, let requestedInstanceID {
                await loadInstance(instanceID: requestedInstanceID)
            } else if mode == .add, let pendingDuplicateSourceInstanceID = draft.pendingDuplicateSourceInstanceID {
                draft.pendingDuplicateSourceInstanceID = nil
                await loadInstanceForDuplication(sourceInstanceID: pendingDuplicateSourceInstanceID)
            } else if mode == .add, let typeID = draft.selectedTypeID,
                      types.contains(where: { $0.id == typeID }) {
                // Restored tab: value-preserving reload of the type's metadata
                // (fields/queryTypes/sticky), keeping the draft's contents.
                await loadFields(for: typeID)
            } else {
                await applyRequestedTypeSelection()
            }
            syncDraftTypeFlags()
            // Edit mode: from here on, a draft that would save differently
            // has unsaved changes.
            captureEditBaseline()
        } catch {
            showToast(message: "Failed to load types.", style: .error)
            types = []
            draft.selectedTypeID = nil
            draft.loadedTypeID = nil
            draft.loadedInstanceID = nil
            draft.fields = []
            draft.queryTypes = []
            draft.selectedQueryTypeIDs = []
            draft.fieldValues = [:]
        }
    }

    @MainActor
    private func loadInstanceForDuplication(sourceInstanceID: Int64) async {
        do {
            // A request can retarget a tab mounted before the source's type
            // existed (a type or extension created since): refresh the list,
            // or the lookups below — is it a person? — would miss it.
            types = try appDatabase.fetchTypesOrderedByID()
            let editorData = try appDatabase.fetchInstanceEditorData(instanceID: sourceInstanceID)
            draft.fields = try appDatabase.fetchFieldsForDisplay(forTypeID: editorData.typeID)
            draft.queryTypes = try appDatabase.fetchQueryTypes(forTypeID: editorData.typeID)
            draft.stickyFieldIDs = try appDatabase.fetchStickyFieldIDs(forTypeID: editorData.typeID)
            draft.collapsedFieldIDs = try appDatabase.fetchCollapsedFieldIDs(forTypeID: editorData.typeID)
            draft.selectedQueryTypeIDs = editorData.enabledQueryTypeIDs
            draft.fieldValues = Dictionary(
                uniqueKeysWithValues: draft.fields.map { field in
                    (field.id, editorData.fieldValuesByFieldID[field.id] ?? "")
                }
            )
            draft.selectedCollectionIDs = try appDatabase.fetchCollectionIDs(forInstanceID: sourceInstanceID)
            draft.queryIntervalsByQueryTypeID = [:]
            // Priorities are intent, not study progress: the duplicate keeps
            // them (the SRS state above starts fresh).
            draft.queryPrioritiesByQueryTypeID = try appDatabase.fetchQueryPriorities(forInstanceID: sourceInstanceID)
            draft.instancePriority = try appDatabase.fetchInstancePriority(instanceID: sourceInstanceID)
            // A duplicate never inherits the tab's Person state (loadFields
            // below sees the type as already loaded, so it won't reset it);
            // a Person source then gets the parts of its own that copy.
            draft.resetPersonState()
            if types.first(where: { $0.id == editorData.typeID })?.isPerson == true {
                applyPersonDuplicationData(try appDatabase.fetchPersonEditorData(instanceID: sourceInstanceID))
            }
            collectionSearchQuery = ""
            draft.maxIntervalText = ""
            draft.loadedTypeID = editorData.typeID
            draft.loadedInstanceID = nil
            draft.selectedTypeID = editorData.typeID
            loadCollectionItems()
            focusController.reset(with: navigableFieldIDs)
            focusController.focusField(navigableFieldIDs.first)
        } catch {
            print("Failed to load instance for duplication: \(error)")
            await applyRequestedTypeSelection()
            showToast(message: "Failed to load instance to duplicate.", style: .error)
        }
    }

    @MainActor
    private func applyRequestedTypeSelection() async {
        guard !types.isEmpty else {
            draft.selectedTypeID = nil
            draft.loadedTypeID = nil
            draft.loadedInstanceID = nil
            draft.fields = []
            draft.queryTypes = []
            draft.selectedQueryTypeIDs = []
            draft.fieldValues = [:]
            return
        }

        let resolvedTypeID = if let initialTypeID = draft.initialTypeID,
                                types.contains(where: { $0.id == initialTypeID }) {
            initialTypeID
        } else {
            types[0].id
        }

        if draft.selectedTypeID != resolvedTypeID {
            draft.selectedTypeID = resolvedTypeID
        } else {
            await loadFields(for: resolvedTypeID)
        }
    }

    @MainActor
    private func loadFields(for typeID: Int64?) async {
        guard let typeID else {
            draft.fields = []
            draft.loadedTypeID = nil
            draft.loadedInstanceID = nil
            draft.queryTypes = []
            draft.selectedQueryTypeIDs = []
            draft.queryPrioritiesByQueryTypeID = [:]
            draft.fieldValues = [:]
            allCollectionItems = []
            draft.selectedCollectionIDs = []
            collectionSearchQuery = ""
            draft.stickyFieldIDs = []
            draft.collapsedFieldIDs = []
            draft.maxIntervalText = ""
            return
        }

        do {
            let didChangeType = draft.loadedTypeID != typeID
            if didChangeType {
                // Same as loadInstance: resign any focused partner/office card
                // field before resetPersonState() below empties the arrays
                // behind it (see endEditing() — belt-and-braces now that card
                // fields use id-keyed bindings).
                focusController.endEditing()
            }
            draft.fields = try appDatabase.fetchFieldsForDisplay(forTypeID: typeID)
            draft.queryTypes = try appDatabase.fetchQueryTypes(forTypeID: typeID)
            draft.stickyFieldIDs = try appDatabase.fetchStickyFieldIDs(forTypeID: typeID)
            draft.collapsedFieldIDs = try appDatabase.fetchCollapsedFieldIDs(forTypeID: typeID)
            if didChangeType {
                // Between Person and its extensions the drafted relationships
                // and offices still apply — the instance stays a person.
                let wasPerson = types.first(where: { $0.id == draft.loadedTypeID })?.isPerson == true
                let isPerson = types.first(where: { $0.id == typeID })?.isPerson == true
                if !(wasPerson && isPerson) {
                    draft.resetPersonState()
                }
                let availableQueryTypeIDs = draft.queryTypes.map(\.id)
                draft.selectedQueryTypeIDs = (try? appDatabase.resolveTypeQueryDefaultSelection(
                    forTypeID: typeID,
                    availableQueryTypeIDs: availableQueryTypeIDs
                )) ?? Set(availableQueryTypeIDs)
                // Query types are per type; the instance priority is not, so
                // it carries across a type change.
                draft.queryPrioritiesByQueryTypeID = [:]
                draft.selectedCollectionIDs = []
                collectionSearchQuery = ""
                draft.maxIntervalText = ""
                if let selectedType = types.first(where: { $0.id == typeID }),
                   selectedType.isBuiltin, selectedType.name == POINTMAP_TYPE_NAME {
                    resetPointMapState()
                }
                if let selectedType = types.first(where: { $0.id == typeID }),
                   selectedType.isBuiltin, selectedType.name == BOUNDARYMAP_TYPE_NAME {
                    resetBoundaryMapState()
                }
            } else {
                draft.selectedQueryTypeIDs = draft.selectedQueryTypeIDs.intersection(Set(draft.queryTypes.map(\.id)))
            }
            draft.fieldValues = Dictionary(
                uniqueKeysWithValues: draft.fields.map { field in
                    (field.id, draft.fieldValues[field.id] ?? "")
                }
            )
            draft.loadedTypeID = typeID
            draft.loadedInstanceID = nil
            focusController.reset(with: navigableFieldIDs)
            focusController.focusField(navigableFieldIDs.first)
            loadCollectionItems()

            // When the type was just chosen via the ⌘T picker, re-issue focus for
            // Object types after this render cycle. The picker panel's close causes
            // the editor window to restore its previous first responder, which would
            // otherwise win the race against the focus requested just above.
            if shouldFocusFirstFieldAfterTypePick {
                shouldFocusFirstFieldAfterTypePick = false
                if isObjectTypeSelected, let firstFieldID = navigableFieldIDs.first {
                    DispatchQueue.main.async {
                        focusController.focusField(firstFieldID)
                    }
                }
            }
        } catch {
            shouldFocusFirstFieldAfterTypePick = false
            draft.fields = []
            draft.loadedTypeID = nil
            draft.loadedInstanceID = nil
            draft.queryTypes = []
            draft.selectedQueryTypeIDs = []
            draft.fieldValues = [:]
            allCollectionItems = []
            draft.selectedCollectionIDs = []
            draft.stickyFieldIDs = []
            draft.collapsedFieldIDs = []
            focusController.reset(with: [])
            focusController.focusField(nil)
            showToast(message: "Failed to load fields.", style: .error)
        }
    }

    @MainActor
    private func loadInstance(instanceID: Int64) async {
        // Resign the focused control before the draft is repointed at another
        // instance and the partner/office arrays are wholesale replaced (see
        // endEditing() — belt-and-braces now that card fields use id-keyed
        // bindings).
        focusController.endEditing()
        // A new load supersedes any parked point form request.
        pendingAutoEditPointID = nil
        pendingNewPointName = nil
        // No baseline while the draft is being repointed (loadInitialData
        // takes the new one once the load and the type flags are done).
        editBaseline = nil
        do {
            if let pointMap = try appDatabase.fetchPointMapInstance(instanceID: instanceID),
               let pointMapTypeID = types.first(where: { $0.isBuiltin && $0.name == POINTMAP_TYPE_NAME })?.id {
                draft.fields = []
                draft.queryTypes = []
                draft.selectedTypeID = pointMapTypeID
                draft.loadedTypeID = pointMapTypeID
                draft.loadedInstanceID = instanceID
                draft.selectedQueryTypeIDs = []
                draft.queryPrioritiesByQueryTypeID = [:]
                draft.instancePriority = try appDatabase.fetchInstancePriority(instanceID: instanceID)
                draft.fieldValues = [:]
                draft.selectedCollectionIDs = try appDatabase.fetchCollectionIDs(forInstanceID: instanceID)
                draft.stickyFieldIDs = []
                draft.collapsedFieldIDs = []
                collectionSearchQuery = ""
                draft.maxIntervalText = ""
                loadCollectionItems()
                focusController.reset(with: [])
                focusController.focusField(nil)
                loadPointMapInto(instance: pointMap)
                // A freshly loaded map starts with nothing selected (the
                // window's content outlives a close, so a selection from the
                // previous instance could linger) — unless the request named
                // one of its points, which is then selected and opened.
                pointMapListSelection = []
                pointMapListScrollRequest = nil
                if let autoEditAttachmentID = requestedAutoEditAttachmentID {
                    selectRequestedPoint(attachmentID: autoEditAttachmentID)
                }
                return
            }

            if let boundaryMap = try appDatabase.fetchBoundaryMapInstance(instanceID: instanceID),
               let boundaryMapTypeID = types.first(where: { $0.isBuiltin && $0.name == BOUNDARYMAP_TYPE_NAME })?.id {
                draft.fields = []
                draft.queryTypes = []
                draft.selectedTypeID = boundaryMapTypeID
                draft.loadedTypeID = boundaryMapTypeID
                draft.loadedInstanceID = instanceID
                draft.selectedQueryTypeIDs = []
                draft.queryPrioritiesByQueryTypeID = [:]
                draft.instancePriority = try appDatabase.fetchInstancePriority(instanceID: instanceID)
                draft.fieldValues = [:]
                draft.selectedCollectionIDs = try appDatabase.fetchCollectionIDs(forInstanceID: instanceID)
                draft.stickyFieldIDs = []
                draft.collapsedFieldIDs = []
                collectionSearchQuery = ""
                draft.maxIntervalText = ""
                loadCollectionItems()
                focusController.reset(with: [])
                focusController.focusField(nil)
                loadBoundaryMapInto(instance: boundaryMap)
                return
            }

            let editorData = try appDatabase.fetchInstanceEditorData(instanceID: instanceID)
            draft.fields = try appDatabase.fetchFieldsForDisplay(forTypeID: editorData.typeID)
            draft.queryTypes = try appDatabase.fetchQueryTypes(forTypeID: editorData.typeID)
            if types.first(where: { $0.id == editorData.typeID })?.isPerson == true {
                applyPersonEditorData(try appDatabase.fetchPersonEditorData(instanceID: instanceID))
            } else {
                draft.resetPersonState()
            }
            draft.selectedTypeID = editorData.typeID
            draft.loadedTypeID = editorData.typeID
            draft.loadedInstanceID = instanceID
            draft.selectedQueryTypeIDs = editorData.enabledQueryTypeIDs
            draft.fieldValues = Dictionary(
                uniqueKeysWithValues: draft.fields.map { field in
                    (field.id, editorData.fieldValuesByFieldID[field.id] ?? "")
                }
            )
            draft.selectedCollectionIDs = try appDatabase.fetchCollectionIDs(forInstanceID: instanceID)
            draft.stickyFieldIDs = try appDatabase.fetchStickyFieldIDs(forTypeID: editorData.typeID)
            draft.collapsedFieldIDs = try appDatabase.fetchCollapsedFieldIDs(forTypeID: editorData.typeID)
            draft.queryIntervalsByQueryTypeID = try appDatabase.fetchQueryIntervals(forInstanceID: instanceID)
            draft.queryPrioritiesByQueryTypeID = try appDatabase.fetchQueryPriorities(forInstanceID: instanceID)
            draft.instancePriority = try appDatabase.fetchInstancePriority(instanceID: instanceID)
            collectionSearchQuery = ""
            draft.maxIntervalText = editorData.maxInterval.map(String.init) ?? ""
            loadCollectionItems()
            focusController.reset(with: navigableFieldIDs)
            focusController.focusField(navigableFieldIDs.first)
        } catch {
            print("Failed to load instance editor data: \(error)")
            draft.fields = []
            draft.loadedTypeID = nil
            draft.loadedInstanceID = nil
            draft.queryTypes = []
            draft.selectedQueryTypeIDs = []
            draft.fieldValues = [:]
            allCollectionItems = []
            draft.selectedCollectionIDs = []
            draft.stickyFieldIDs = []
            draft.collapsedFieldIDs = []
            draft.queryIntervalsByQueryTypeID = [:]
            draft.queryPrioritiesByQueryTypeID = [:]
            draft.instancePriority = QUERY_PRIORITY_DEFAULT
            focusController.reset(with: [])
            focusController.focusField(nil)
            showToast(message: "Failed to load instance.", style: .error)
        }
    }

    /// Writes the draft's priorities after a save: the checked user query
    /// types' own priorities (the default for untouched ones) and the
    /// instance's own priority. Map/Person built-in query priorities ride
    /// their own save payloads.
    private func saveDraftPriorities(instanceID: Int64) throws {
        let queryPriorities = Dictionary(uniqueKeysWithValues: draft.selectedQueryTypeIDs.map { queryTypeID in
            (queryTypeID, draft.queryPrioritiesByQueryTypeID[queryTypeID] ?? QUERY_PRIORITY_DEFAULT)
        })
        try appDatabase.setQueryPriorities(instanceID: instanceID, prioritiesByQueryTypeID: queryPriorities)
        try appDatabase.setInstancePriority(instanceIDs: [instanceID], priority: draft.instancePriority)
    }

    @MainActor
    private func submitCurrentInstance() async {
        guard let selectedTypeID = draft.selectedTypeID else { return }

        if isPointMapSelected {
            await submitPointMapInstance(typeID: selectedTypeID)
            return
        }

        if isBoundaryMapSelected {
            await submitBoundaryMapInstance(typeID: selectedTypeID)
            return
        }

        if isPersonSelected {
            await submitPersonInstance(typeID: selectedTypeID)
            return
        }

        let parsedMaxInterval: Int64? = Int64(draft.maxIntervalText)

        do {
            switch mode {
            case .add:
                let instanceID = try appDatabase.makeInstance(
                    forTypeID: selectedTypeID,
                    fieldValuesByFieldID: draft.fieldValues,
                    queryTypeIDs: draft.selectedQueryTypeIDs
                )
                try saveDraftPriorities(instanceID: instanceID)
                if !draft.selectedCollectionIDs.isEmpty {
                    try appDatabase.setInstanceCollections(
                        instanceID: instanceID,
                        collectionIDs: draft.selectedCollectionIDs
                    )
                }
                if parsedMaxInterval != nil {
                    try appDatabase.setMaxInterval(
                        forInstanceID: instanceID,
                        maxInterval: parsedMaxInterval
                    )
                }
                onAddSaved?(selectedTypeID)
                draft.fieldValues = Dictionary(
                    uniqueKeysWithValues: draft.fields.map { field in
                        let preserved = draft.stickyFieldIDs.contains(field.id) ? draft.fieldValues[field.id] ?? "" : ""
                        return (field.id, preserved)
                    }
                )
                // navigableFieldIDs, not draft.fields: focusing a collapsed
                // (unmounted) first field would desync activeFieldID and arm a
                // pending focus that fires on a later expand.
                focusController.focusField(navigableFieldIDs.first)
                addScrollNonce = UUID()
                showToast(message: "Instance added successfully.", style: .success)
            case .edit:
                guard let loadedInstanceID = draft.loadedInstanceID else { return }
                try appDatabase.updateInstance(
                    instanceID: loadedInstanceID,
                    fieldValuesByFieldID: draft.fieldValues,
                    queryTypeIDs: draft.selectedQueryTypeIDs
                )
                try saveDraftPriorities(instanceID: loadedInstanceID)
                try appDatabase.setInstanceCollections(
                    instanceID: loadedInstanceID,
                    collectionIDs: draft.selectedCollectionIDs
                )
                try appDatabase.setMaxInterval(
                    forInstanceID: loadedInstanceID,
                    maxInterval: parsedMaxInterval
                )
                onEditSaved?()
                closeAfterCommit()
            }
        } catch {
            switch mode {
            case .add:
                showToast(message: "Failed to add instance.", style: .error)
            case .edit:
                showToast(message: "Failed to save changes.", style: .error)
            }
        }
    }

    @MainActor
    private func submitPointMapInstance(typeID: Int64) async {
        let title = draft.pointMapTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = draft.pointMapDescription
        let region = draft.pointMapCurrentRegion
        let latDelta = max(region.span.latitudeDelta, 0.0001)
        let zoom = log2(360.0 / latDelta)
        // Which library points the PointMap has, in list order, each with this
        // PointMap's query settings. The points' own fields were written when
        // they were edited.
        let drafts = draft.pointMapEntries.map(pointMapAttachmentDraft)

        let boundaryIDs = Array(draft.boundaryPickerState.selectedIDs)
        do {
            switch mode {
            case .add:
                let instanceID = try appDatabase.makePointMapInstance(
                    title: title,
                    description: description,
                    defaultCenterLat: region.center.latitude,
                    defaultCenterLng: region.center.longitude,
                    defaultZoom: zoom,
                    showAllPointsInQuestion: draft.pointMapShowAllPointsInQuestion,
                    pointSize: draft.pointMapPointSize,
                    points: drafts,
                    boundaryIDs: boundaryIDs
                )
                try saveDraftPriorities(instanceID: instanceID)
                if !draft.selectedCollectionIDs.isEmpty {
                    try appDatabase.setInstanceCollections(
                        instanceID: instanceID,
                        collectionIDs: draft.selectedCollectionIDs
                    )
                }
                onAddSaved?(typeID)
                resetPointMapState()
                showToast(message: "PointMap added successfully.", style: .success)
            case .edit:
                guard let loadedInstanceID = draft.loadedInstanceID else { return }
                let saveLat: Double
                let saveLng: Double
                let saveZoom: Double
                if draft.pointMapApplyCurrentViewport {
                    saveLat = region.center.latitude
                    saveLng = region.center.longitude
                    saveZoom = zoom
                } else {
                    saveLat = draft.pointMapLoadedDefaultCenterLat ?? region.center.latitude
                    saveLng = draft.pointMapLoadedDefaultCenterLng ?? region.center.longitude
                    saveZoom = draft.pointMapLoadedDefaultZoom ?? zoom
                }
                try appDatabase.updatePointMapInstance(
                    instanceID: loadedInstanceID,
                    title: title,
                    description: description,
                    defaultCenterLat: saveLat,
                    defaultCenterLng: saveLng,
                    defaultZoom: saveZoom,
                    showAllPointsInQuestion: draft.pointMapShowAllPointsInQuestion,
                    pointSize: draft.pointMapPointSize,
                    points: drafts,
                    // Only what was removed here is detached: a point attached
                    // from elsewhere while this window was open is not this
                    // save's to drop.
                    removedPointIDs: Set(draft.pointMapRemovedEntries.keys),
                    boundaryIDs: boundaryIDs
                )
                try saveDraftPriorities(instanceID: loadedInstanceID)
                try appDatabase.setInstanceCollections(
                    instanceID: loadedInstanceID,
                    collectionIDs: draft.selectedCollectionIDs
                )
                onEditSaved?()
                closeAfterCommit()
            }
        } catch {
            switch mode {
            case .add:
                showToast(message: "Failed to add PointMap.", style: .error)
            case .edit:
                showToast(message: "Failed to save changes.", style: .error)
            }
        }
    }

    @MainActor
    private func submitBoundaryMapInstance(typeID: Int64) async {
        let title = draft.boundaryMapTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = draft.boundaryMapDescription
        let region = draft.boundaryMapCurrentRegion
        let latDelta = max(region.span.latitudeDelta, 0.0001)
        let zoom = log2(360.0 / latDelta)
        let newBoundaries = draft.boundaryMapNewAttachments.map { draft in
            AppDatabase.BoundaryMapBoundaryDraft(
                boundaryID: draft.boundaryID,
                forwardEnabled: draft.forwardEnabled,
                reverseEnabled: draft.reverseEnabled,
                forwardPriority: draft.forwardPriority,
                reversePriority: draft.reversePriority
            )
        }

        do {
            switch mode {
            case .add:
                let instanceID = try appDatabase.makeBoundaryMapInstance(
                    title: title,
                    description: description,
                    defaultCenterLat: region.center.latitude,
                    defaultCenterLng: region.center.longitude,
                    defaultZoom: zoom,
                    showAllBoundariesInQuestion: draft.boundaryMapShowAllBoundariesInQuestion,
                    boundaries: newBoundaries
                )
                try saveDraftPriorities(instanceID: instanceID)
                if !draft.selectedCollectionIDs.isEmpty {
                    try appDatabase.setInstanceCollections(
                        instanceID: instanceID,
                        collectionIDs: draft.selectedCollectionIDs
                    )
                }
                onAddSaved?(typeID)
                resetBoundaryMapState()
                showToast(message: "BoundaryMap added successfully.", style: .success)
            case .edit:
                guard let loadedInstanceID = draft.loadedInstanceID else { return }
                let saveLat: Double
                let saveLng: Double
                let saveZoom: Double
                if draft.boundaryMapApplyCurrentViewport {
                    saveLat = region.center.latitude
                    saveLng = region.center.longitude
                    saveZoom = zoom
                } else {
                    saveLat = draft.boundaryMapLoadedDefaultCenterLat ?? region.center.latitude
                    saveLng = draft.boundaryMapLoadedDefaultCenterLng ?? region.center.longitude
                    saveZoom = draft.boundaryMapLoadedDefaultZoom ?? zoom
                }
                let keptExistingAttachments = draft.boundaryMapExistingAttachments
                    .filter { !draft.boundaryMapDeletedExistingIDs.contains($0.id) }
                try appDatabase.updateBoundaryMapInstance(
                    instanceID: loadedInstanceID,
                    title: title,
                    description: description,
                    defaultCenterLat: saveLat,
                    defaultCenterLng: saveLng,
                    defaultZoom: saveZoom,
                    showAllBoundariesInQuestion: draft.boundaryMapShowAllBoundariesInQuestion,
                    existingAttachments: keptExistingAttachments,
                    newBoundaries: newBoundaries
                )
                try saveDraftPriorities(instanceID: loadedInstanceID)
                try appDatabase.setInstanceCollections(
                    instanceID: loadedInstanceID,
                    collectionIDs: draft.selectedCollectionIDs
                )
                onEditSaved?()
                closeAfterCommit()
            }
        } catch {
            switch mode {
            case .add:
                showToast(message: "Failed to add BoundaryMap.", style: .error)
            case .edit:
                showToast(message: "Failed to save changes.", style: .error)
            }
        }
    }

    private func binding(for fieldID: Int64) -> Binding<String> {
        Binding(
            get: { draft.fieldValues[fieldID, default: ""] },
            set: { draft.fieldValues[fieldID] = $0 }
        )
    }

    private func submitInstance() {
        guard canSubmit else { return }

        Task {
            await submitCurrentInstance()
        }
    }

    /// ⌘Return. An open "Rename Boundary" popover (the BoundaryMap list's
    /// right-click → Rename…) has its rename committed FIRST: the window's key
    /// monitor sees the chord before the popover's field editor can (as with
    /// Escape — see PickerPopoverEscapeRegistry), so without this the window
    /// saved and closed around the popover and the typed name was lost. A
    /// rejected name stays up with its in-place error and the submit waits.
    private func submitInstanceFromCommandReturn() {
        if RenamePopoverSubmitRegistry.shared.commitTopmost() == .rejected {
            return
        }
        submitInstance()
    }

    private func handleCommandS() {
        if mode == .edit {
            submitInstance()
            return
        }
        guard let selectedTypeID = draft.selectedTypeID,
              let fieldID = focusController.activeFieldID ?? focusController.lastFocusedFieldID,
              // The Person office cards' text views register synthetic
              // (negative) field ids; sticky is a real-field concept and
              // toggling it here would write a bogus sticky row.
              draft.fields.contains(where: { $0.id == fieldID }) else { return }
        toggleSticky(typeID: selectedTypeID, fieldID: fieldID)
    }

    private func copyInstanceLinkToClipboard() {
        guard let loadedInstanceID = draft.loadedInstanceID else { return }
        let link = #"<a href="id:\#(loadedInstanceID)"></a>"#
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
        showToast(message: "Link copied", style: .success)
    }

    /// Everything in the draft that affects how its queries render, for the
    /// Query Preview window (see InstanceDraftPreviewSnapshot). Field values
    /// are normalized the way saving stores them (Sex → Male/Female, booleans
    /// → 0/1), so the preview matches the saved instance.
    private func draftPreviewSnapshot() -> InstanceDraftPreviewSnapshot? {
        guard let typeID = draft.selectedTypeID else { return nil }
        if mode == .edit && draft.loadedInstanceID == nil { return nil }
        return InstanceDraftPreviewSnapshot(
            typeID: typeID,
            instanceID: mode == .edit ? draft.loadedInstanceID : nil,
            fieldValuesByName: Dictionary(uniqueKeysWithValues: draft.fields.map { field in
                (field.name, AppDatabase.normalizedFieldValue(draft.fieldValues[field.id] ?? "", kind: field.fieldType))
            }),
            collectionIDs: draft.selectedCollectionIDs,
            personRelations: isPersonSelected ? draft.buildPersonRelationsDraft() : nil
        )
    }

    /// Opens the Query Preview window on one of the draft's queries, rendered
    /// from the editor's current state (both modes).
    private func openDraftPreview(_ target: InstanceDraftPreviewTarget) {
        guard let snapshot = draftPreviewSnapshot() else { return }
        queryPreviewWindowState.requestOpenDraft(snapshot, target: target)
        openWindow(id: "query-preview")
    }

    private func openPreview(queryTypeID: Int64) {
        openDraftPreview(.queryType(queryTypeID))
    }

    /// Returns false when the key isn't this action's to take: the map editors
    /// have no query types to preview, and their Add Point / Add Boundary
    /// shortcut shares the default ⌘P.
    private func previewTopmostCheckedQueryType() -> Bool {
        guard !isPointMapSelected, !isBoundaryMapSelected else { return false }
        if let topmost = displayedQueryTypes.first(where: { draft.selectedQueryTypeIDs.contains($0.id) }) {
            openPreview(queryTypeID: topmost.id)
        }
        return true
    }

    private func wrapFocusedSelection(openTag: String, closeTag: String) {
        _ = focusController.wrapFocusedSelection(openTag: openTag, closeTag: closeTag)
    }

    private func presentTypePicker() {
        guard mode == .add, !types.isEmpty else { return }
        let currentWindow = NSApp.keyWindow
        typePickerController.present(
            types: types,
            currentTypeID: draft.selectedTypeID,
            from: currentWindow
        ) { [self] typeID in
            shouldFocusFirstFieldAfterTypePick = true
            draft.selectedTypeID = typeID
        }
    }

    @MainActor
    private func insertImageOrAudioIntoCurrentField() {
        guard draft.selectedTypeID != nil else {
            showToast(message: "Select a type before inserting a file.", style: .error)
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Choose Image or Audio"
        panel.message = "Select an image or MP3 audio file to insert."
        panel.prompt = "Insert (\(shortcutSettings.binding(for: .editorInsertImage).displayString))"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = Self.insertableFileTypes

        guard panel.runModal() == .OK, let fileURL = panel.url else { return }

        do {
            // Same bookmark path as images: image_file is keyed by path, not image-specific.
            try appDatabase.grantImageFileAccess(fileURL: fileURL)
        } catch {
            print("Failed to store file access: \(error)")
            showToast(message: "Failed to access the selected file.", style: .error)
            return
        }

        guard focusController.insertTextAtFocusedField(Self.mediaTag(for: fileURL)) else {
            showToast(message: "Select a field before inserting a file.", style: .error)
            return
        }
    }

    /// Content types the Insert Image or Audio picker accepts. Audio is MP3-only for now; widen
    /// THIS list to admit more formats — `mediaTag(for:)` keys off UTType conformance, and
    /// serving (MIME from the extension) and bookmarks are format-agnostic.
    private static let insertableFileTypes: [UTType] = [.image, .mp3]

    /// `<img>` for images, `<audio controls>` for anything conforming to public.audio. Both carry
    /// the raw file:// URL that rewriteLocalFileResourceURLs (Shared/QueryHTMLView.swift) redirects
    /// to the local-file scheme at render time — its regex is tag-agnostic. The closing tag and
    /// EMPTY body on <audio> are load-bearing: <audio> is a container element (an unclosed one
    /// swallows the rest of the page as fallback content), and formatFieldDisplayValue keeps inner
    /// text when stripping tags, so any body text would leak into Instances/Search labels.
    private static func mediaTag(for fileURL: URL) -> String {
        let contentType = (try? fileURL.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: fileURL.pathExtension)
        if contentType?.conforms(to: .audio) == true {
            return #"<audio controls src="\#(fileURL.absoluteString)"></audio>"#
        }
        return #"<img src="\#(fileURL.absoluteString)">"#
    }

    @MainActor
    private func presentTablePicker() {
        tableSizePickerController.present(
            initialRows: TableInsertSizeStore.shared.lastRows,
            initialCols: TableInsertSizeStore.shared.lastCols,
            from: NSApp.keyWindow
        ) { [self] rows, cols in
            insertTableIntoCurrentField(rows: rows, cols: cols)
        }
    }

    @MainActor
    private func insertTableIntoCurrentField(rows: Int, cols: Int) {
        let rowsHTML = (1...rows).map { r in
            "<tr>" + (1...cols).map { c in "<td>CELL\(r)_\(c)</td>" }.joined() + "</tr>"
        }.joined(separator: "\n")
        let tableHTML = "<table>\n" + rowsHTML + "\n</table>"

        guard focusController.insertAtEndOfFocusedLine(tableHTML, selecting: "CELL1_1") else {
            showToast(message: "Select a field before inserting a table.", style: .error)
            return
        }

        TableInsertSizeStore.shared.lastRows = rows
        TableInsertSizeStore.shared.lastCols = cols
    }

    private func toggleSticky(typeID: Int64, fieldID: Int64) {
        let newSticky = !draft.stickyFieldIDs.contains(fieldID)
        do {
            try appDatabase.setStickyField(typeID: typeID, fieldID: fieldID, isSticky: newSticky)
            if newSticky {
                draft.stickyFieldIDs.insert(fieldID)
            } else {
                draft.stickyFieldIDs.remove(fieldID)
            }
        } catch {
            showToast(message: "Failed to update sticky field.", style: .error)
        }
    }

    private func toggleCollapsed(typeID: Int64, fieldID: Int64) {
        let newCollapsed = !draft.collapsedFieldIDs.contains(fieldID)
        do {
            try appDatabase.setCollapsedField(typeID: typeID, fieldID: fieldID, isCollapsed: newCollapsed)
            if newCollapsed {
                let hadFocus = focusController.activeFieldID == fieldID
                draft.collapsedFieldIDs.insert(fieldID)
                // Collapsing the focused field unmounts its text view, which
                // would strand first responder on the window and take Tab out
                // of the field cycle — hand focus to the next expanded field
                // (falling through to the collection search, like Tab does)
                // BEFORE the render pass removes the view.
                if hadFocus {
                    let ids = navigableFieldIDs
                    let followingID = draft.fields
                        .drop(while: { $0.id != fieldID })
                        .dropFirst()
                        .first(where: { ids.contains($0.id) })?
                        .id
                    if let followingID {
                        focusController.focusField(followingID)
                    } else {
                        focusController.focusCollectionSearch()
                    }
                }
            } else {
                draft.collapsedFieldIDs.remove(fieldID)
            }
        } catch {
            showToast(message: "Failed to update collapsed field.", style: .error)
        }
    }

    // Tab navigation only visits text fields — boolean fields are checkboxes, not
    // NSTextViews, so they aren't part of the focus chain. Collapsed fields have
    // no mounted text view, so they're skipped too.
    private var navigableFieldIDs: [Int64] {
        draft.fields
            .filter { $0.fieldType == .text && !draft.collapsedFieldIDs.contains($0.id) }
            .map(\.id)
    }

    private func focusNextField(after fieldID: Int64?) {
        let ids = navigableFieldIDs
        guard !ids.isEmpty else { return }

        guard let fieldID, let currentIndex = ids.firstIndex(of: fieldID) else {
            focusController.focusField(ids.first)
            return
        }

        let nextIndex = ids.index(after: currentIndex)
        if nextIndex < ids.endIndex {
            focusController.focusField(ids[nextIndex])
        } else {
            focusController.focusCollectionSearch()
        }
    }

    private func focusPreviousField(before fieldID: Int64?) {
        let ids = navigableFieldIDs
        guard !ids.isEmpty else { return }

        guard let fieldID, let currentIndex = ids.firstIndex(of: fieldID) else {
            focusController.focusField(ids.last)
            return
        }

        if currentIndex > ids.startIndex {
            focusController.focusField(ids[ids.index(before: currentIndex)])
        } else {
            focusController.focusCollectionSearch()
        }
    }

    @MainActor
    private func resetQueryDueDate(instanceID: Int64, queryTypeID: Int64) {
        do {
            try appDatabase.resetQueryDueDates(
                instanceIDAndQueryTypeIDPairs: [(instanceID: instanceID, queryTypeID: queryTypeID)]
            )
            draft.queryIntervalsByQueryTypeID[queryTypeID] = 0
        } catch {
            print("Failed to reset query due date: \(error)")
            showToast(message: "Failed to reset query due date.", style: .error)
        }
    }

    /// Delete-confirmation body; for a connected Person it also spells out the
    /// relationship/succession consequences.
    private var computedInstanceDeletionMessage: String {
        var message = "This action is irreversible."
        if isPersonSelected, let instanceID = draft.loadedInstanceID,
           let connections = try? appDatabase.hasPersonConnections(instanceID: instanceID),
           connections > 0 {
            message += " This person is linked to \(connections) other \(connections == 1 ? "person" : "people"): relationship and office succession references become plain names."
        }
        return message
    }

    @MainActor
    private func deleteCurrentInstance() {
        guard let loadedInstanceID = draft.loadedInstanceID else { return }
        do {
            try appDatabase.deleteInstance(instanceID: loadedInstanceID)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            // Close the entire Edit Instance window. Deferred to the next runloop tick so
            // the confirmation alert finishes tearing down first — dismissing the window
            // while its alert is still the active modal would otherwise be dropped.
            // The instance is gone, so its unsaved edits are moot: the
            // baseline is dropped now and the close never asks about them.
            editBaseline = nil
            DispatchQueue.main.async {
                closeAfterCommit()
            }
        } catch {
            showToast(message: "Failed to delete instance.", style: .error)
        }
    }

    /// Maps the draft's per-partner rows to the saved partnership ids so
    /// preview/reset can target "Children with" queries. nil for unsaved cards.
    private func personPartnershipID(forEntryID entryID: UUID?) -> Int64? {
        guard let entryID else { return nil }
        return draft.personPartners.first(where: { $0.id == entryID })?.partnershipID
    }

    /// The persisted office id for an office checklist row, or nil when NO
    /// card of that office has been saved yet (no holding row anywhere means
    /// no per-office query exists to preview/reset). The query is per office,
    /// so an unsaved second stint of an already-saved office still resolves.
    private func personSavedOfficeID(forEntryID officeEntryID: UUID?) -> Int64? {
        guard let officeEntryID,
              let entry = draft.personOffices.first(where: { $0.id == officeEntryID }),
              draft.personOffices.contains(where: { $0.officeID == entry.officeID && $0.holdingID != nil })
        else { return nil }
        return entry.officeID
    }

    /// Preview a built-in Person query from the editor's CURRENT draft (both
    /// modes), so unsaved relationship/office/field edits render — including
    /// queries of not-yet-saved partners and offices.
    private func openPersonQueryPreview(kind: PersonQueryKind, partnerEntryID: UUID?, officeEntryID: UUID?) {
        // buildPersonRelationsDraft maps personPartners/personOffices in
        // order, so an entry's index addresses the same item in the payload.
        var partnerIndex: Int?
        if kind == .childrenWith {
            guard let index = draft.personPartners.firstIndex(where: { $0.id == partnerEntryID }) else { return }
            partnerIndex = index
        }
        var officeIndex: Int?
        if kind == .office {
            guard let index = draft.personOffices.firstIndex(where: { $0.id == officeEntryID }) else { return }
            officeIndex = index
        }
        openDraftPreview(.personBuiltin(kind: kind, partnerIndex: partnerIndex, officeIndex: officeIndex))
    }

    @MainActor
    private func resetPersonQueryDueDate(kind: PersonQueryKind, partnerEntryID: UUID?, officeEntryID: UUID?) {
        guard let loadedInstanceID = draft.loadedInstanceID else { return }
        if kind == .childrenWith, personPartnershipID(forEntryID: partnerEntryID) == nil { return }
        if kind == .office, personSavedOfficeID(forEntryID: officeEntryID) == nil { return }
        do {
            try appDatabase.resetQueryDueDates(targets: [QueryTarget(
                instanceID: loadedInstanceID,
                queryTypeID: 0,
                isReverse: false,
                kind: .person,
                personKind: kind,
                personPartnershipID: personPartnershipID(forEntryID: partnerEntryID),
                personOfficeID: personSavedOfficeID(forEntryID: officeEntryID)
            )])
            if let officeEntryID,
               let entry = draft.personOffices.first(where: { $0.id == officeEntryID }) {
                // The interval display is mirrored on every card of the
                // office (the query is per office, not per stint).
                for index in draft.personOffices.indices where draft.personOffices[index].officeID == entry.officeID {
                    draft.personOffices[index].officeQueryInterval = 0
                }
            } else if let partnerEntryID,
               let index = draft.personPartners.firstIndex(where: { $0.id == partnerEntryID }) {
                draft.personPartners[index].childrenQueryInterval = 0
            } else {
                draft.personQueryIntervalsByKind[kind] = 0
            }
        } catch {
            showToast(message: "Failed to reset query due date.", style: .error)
        }
    }

    @MainActor
    private func applyPersonEditorData(_ data: PersonEditorData) {
        draft.personMother = data.relations.mother
        draft.personFather = data.relations.father
        draft.personAdoptiveMother = data.relations.adoptiveMother
        draft.personAdoptiveFather = data.relations.adoptiveFather
        draft.personPartners = data.relations.partners.map { partner in
            var entry = PersonPartnerDraftEntry(
                partnershipID: partner.partnershipID,
                partner: partner.partner,
                isMarried: partner.isMarried,
                startText: partner.startText,
                endText: partner.endText,
                children: partner.children.map { PersonChildEntry(rowID: $0.rowID, child: $0.child) },
                isChildrenQueryEnabled: partner.isChildrenQueryEnabled
            )
            if partner.isChildrenQueryEnabled, let partnershipID = partner.partnershipID,
               let info = try? appDatabase.fetchPersonBuiltinQueryInfos(instanceID: data.instanceID)
                   .first(where: { $0.kind == .childrenWith && $0.partnershipID == partnershipID }) {
                entry.childrenQueryInterval = info.interval
                entry.childrenQueryPriority = info.priority ?? QUERY_PRIORITY_DEFAULT
            }
            return entry
        }
        draft.personUngroupedChildren = data.relations.ungroupedChildren.map {
            PersonChildEntry(rowID: $0.rowID, child: $0.child)
        }
        draft.personOffices = data.relations.offices.map { office in
            var entry = PersonOfficeDraftEntry(
                holdingID: office.personOfficeID,
                officeID: office.officeID,
                officeName: data.officeNamesByID[office.officeID] ?? "#\(office.officeID)",
                whenBeganText: office.whenBegan,
                whenEndedText: office.whenEnded,
                noteText: office.note,
                predecessors: office.predecessors,
                successors: office.successors,
                isOfficeQueryEnabled: office.isQueryEnabled
            )
            if office.isQueryEnabled,
               let info = data.builtinQueries.first(where: { $0.kind == .office && $0.officeID == office.officeID }) {
                entry.officeQueryInterval = info.interval
                entry.officeQueryPriority = info.priority ?? QUERY_PRIORITY_DEFAULT
            }
            return entry
        }
        // Per-office rows must NOT leak into the standalone kind set — it is
        // passed to savePersonInstance(builtinEnabledKinds:), where a stray
        // .office member would be meaningless (office enablement rides the
        // offices payload). .allOffices IS standalone and stays.
        draft.personEnabledQueryKinds = Set(
            data.builtinQueries.filter { $0.enabled && $0.kind != .office }.map(\.kind)
        )
        draft.personQueryIntervalsByKind = Dictionary(
            uniqueKeysWithValues: data.builtinQueries.compactMap { info in
                guard info.enabled, info.partnershipID == nil, info.kind != .office else { return nil }
                return (info.kind, info.interval ?? 0)
            }
        )
        draft.personQueryPrioritiesByKind = Dictionary(
            uniqueKeysWithValues: data.builtinQueries.compactMap { info in
                guard info.enabled, info.partnershipID == nil, info.kind != .office else { return nil }
                return (info.kind, info.priority ?? QUERY_PRIORITY_DEFAULT)
            }
        )
        draft.personDisplayNamesByID = data.displayNamesByInstanceID
        draft.personSexesByID = data.sexesByInstanceID
        draft.personTimePeriodsByID = data.timePeriodsByInstanceID
        draft.personStintLabelsByHoldingID = data.officeStintLabelsByHoldingID
    }

    /// The Person half of a duplicate ("Duplicate without relationship
    /// links"). Relationships never copy — no parents, partners, children or
    /// predecessor/successor links — but the office stints do, as NEW stints
    /// (office, dates, note) with their per-office query enablement and
    /// priority, as do the standalone built-in kinds' enablement and
    /// priorities (never children_with: there are no partners). SRS starts
    /// fresh, so no intervals; the referenced-people maps stay empty.
    private func applyPersonDuplicationData(_ data: PersonEditorData) {
        draft.personOffices = data.relations.offices.map { office in
            var entry = PersonOfficeDraftEntry(
                holdingID: nil,
                officeID: office.officeID,
                officeName: data.officeNamesByID[office.officeID] ?? "#\(office.officeID)",
                whenBeganText: office.whenBegan,
                whenEndedText: office.whenEnded,
                noteText: office.note,
                isOfficeQueryEnabled: office.isQueryEnabled
            )
            if office.isQueryEnabled,
               let info = data.builtinQueries.first(where: { $0.kind == .office && $0.officeID == office.officeID }) {
                entry.officeQueryPriority = info.priority ?? QUERY_PRIORITY_DEFAULT
            }
            return entry
        }
        draft.personEnabledQueryKinds = Set(
            data.builtinQueries
                .filter { $0.enabled && $0.kind != .office && $0.kind != .childrenWith }
                .map(\.kind)
        )
        draft.personQueryPrioritiesByKind = Dictionary(
            uniqueKeysWithValues: data.builtinQueries.compactMap { info in
                guard info.enabled, info.partnershipID == nil, info.kind != .office else { return nil }
                return (info.kind, info.priority ?? QUERY_PRIORITY_DEFAULT)
            }
        )
    }

    @MainActor
    private func submitPersonInstance(typeID: Int64) async {
        let parsedMaxInterval: Int64? = Int64(draft.maxIntervalText)

        do {
            // `typeID` matters for a NEW person: Person itself, or the Person
            // extension picked in the editor (an existing person keeps theirs).
            let result = try appDatabase.savePersonInstance(
                instanceID: mode == .edit ? draft.loadedInstanceID : nil,
                typeID: typeID,
                fieldValuesByFieldID: draft.fieldValues,
                queryTypeIDs: draft.selectedQueryTypeIDs,
                relations: draft.buildPersonRelationsDraft(),
                builtinEnabledKinds: draft.personEnabledQueryKinds,
                builtinQueryPriorities: Dictionary(uniqueKeysWithValues: draft.personEnabledQueryKinds.map { kind in
                    (kind, draft.personQueryPrioritiesByKind[kind] ?? QUERY_PRIORITY_DEFAULT)
                })
            )
            try saveDraftPriorities(instanceID: result.instanceID)
            if !draft.selectedCollectionIDs.isEmpty || mode == .edit {
                try appDatabase.setInstanceCollections(
                    instanceID: result.instanceID,
                    collectionIDs: draft.selectedCollectionIDs
                )
            }
            if parsedMaxInterval != nil || mode == .edit {
                try appDatabase.setMaxInterval(
                    forInstanceID: result.instanceID,
                    maxInterval: parsedMaxInterval
                )
            }

            let resetSuffix = result.resetQueryCount > 0
                ? " \(result.resetQueryCount) \(result.resetQueryCount == 1 ? "query" : "queries") reset."
                : ""

            switch mode {
            case .add:
                onAddSaved?(typeID)
                // Resign a focused partner/office card field before
                // resetPersonState() empties the arrays behind it (see
                // endEditing() — belt-and-braces now that card fields use
                // id-keyed bindings).
                focusController.endEditing()
                draft.fieldValues = Dictionary(
                    uniqueKeysWithValues: draft.fields.map { field in
                        let preserved = draft.stickyFieldIDs.contains(field.id) ? draft.fieldValues[field.id] ?? "" : ""
                        return (field.id, preserved)
                    }
                )
                draft.resetPersonState()
                // navigableFieldIDs, not draft.fields: with the Name field
                // collapsed, focusing it would leave NOTHING focused after the
                // endEditing() above (the collapsed field mounts no text view).
                focusController.focusField(navigableFieldIDs.first)
                addScrollNonce = UUID()
                showToast(message: "Person added successfully.\(resetSuffix)", style: .success)
            case .edit:
                onEditSaved?()
                if result.resetQueryCount > 0 {
                    // The window stays interactive until the deferred dismiss
                    // below, and office stints are matched to drafts strictly
                    // by person_office row id (nil = new) — refresh the draft
                    // from the saved state so a second ⌘S inside that window
                    // is idempotent (this session's new cards learn their row
                    // ids) instead of INSERTing duplicate stints and edges.
                    if let refreshed = try? appDatabase.fetchPersonEditorData(instanceID: result.instanceID) {
                        applyPersonEditorData(refreshed)
                    }
                    // Everything is saved: the refreshed draft is the new
                    // baseline, so closing the window by hand during the
                    // toast doesn't ask about changes that no longer exist.
                    captureEditBaseline()
                    // Leave the toast on screen long enough to read the count.
                    showToast(message: "Changes saved.\(resetSuffix)", style: .success)
                    let savedInstanceID = result.instanceID
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        // Only this edit's window: if it was closed and
                        // another instance opened in it meanwhile, that edit
                        // must not be closed (unasked) from under the user.
                        guard draft.loadedInstanceID == savedInstanceID else { return }
                        closeAfterCommit()
                    }
                } else {
                    closeAfterCommit()
                }
            }
        } catch let error as PersonSaveError {
            presentPersonConflictAlert(error)
        } catch {
            let message = (error as? DatabaseError)?.message ?? "Failed to save."
            showToast(message: message, style: .error)
        }
    }

    /// The BLOCKING contradiction popup: one bullet per affected instance/field.
    @MainActor
    private func presentPersonConflictAlert(_ error: PersonSaveError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Cannot save — contradictory relationships"
        let bullets = error.conflicts.map { conflict in
            let idSuffix = conflict.instanceID.map { " (ID \($0))" } ?? ""
            return "• \(conflict.displayName)\(idSuffix): \(conflict.kind.description)"
        }.joined(separator: "\n")
        alert.informativeText = "Saving would contradict existing relationship data:\n\n\(bullets)\n\nNo changes were saved."
        alert.addButton(withTitle: "OK")
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @MainActor
    private func showToast(message: String, style: ToastStyle) {
        toastTask?.cancel()
        toast = ToastMessage(message: message, style: style)

        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}

private struct EditorPreviewShortcutHandler: NSViewRepresentable {
    let shortcutSettings: ShortcutSettings
    /// Returns whether it took the key (false passes the event on).
    let onPreviewTopQuery: () -> Bool

    func makeNSView(context: Context) -> KeyHandlingView {
        let view = KeyHandlingView()
        view.shortcutSettings = shortcutSettings
        view.onPreviewTopQuery = onPreviewTopQuery
        return view
    }

    func updateNSView(_ nsView: KeyHandlingView, context: Context) {
        nsView.shortcutSettings = shortcutSettings
        nsView.onPreviewTopQuery = onPreviewTopQuery
    }

    final class KeyHandlingView: WindowEventMonitorView {
        var shortcutSettings: ShortcutSettings?
        var onPreviewTopQuery: (() -> Bool)?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            guard let settings = shortcutSettings else { return event }

            if settings.binding(for: .editorPreviewTopQueryType).matches(event),
               onPreviewTopQuery?() == true {
                return nil
            }

            return event
        }
    }
}

// Drives the Query Types checklist's keyboard highlight: the customizable
// Highlight Query Types shortcut toggles it (blurring any focused field so the
// arrows are free), up/down move it with wraparound, and plain Return toggles
// the highlighted checkbox (consumed, so the window's default button doesn't
// fire). The highlight yields whenever a text editor takes focus back — the
// next arrow/Return deactivates it and passes the key through — and a click
// anywhere deactivates it too.
private struct QueryTypeHighlightKeyHandler: NSViewRepresentable {
    let shortcutSettings: ShortcutSettings
    let isEnabled: Bool
    let isActive: Bool
    let onToggleActivation: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onToggleChecked: () -> Void
    let onDeactivate: () -> Void

    func makeNSView(context: Context) -> KeyHandlingView {
        let view = KeyHandlingView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: KeyHandlingView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: KeyHandlingView) {
        view.shortcutSettings = shortcutSettings
        view.isEnabled = isEnabled
        view.isActive = isActive
        view.onToggleActivation = onToggleActivation
        view.onMoveUp = onMoveUp
        view.onMoveDown = onMoveDown
        view.onToggleChecked = onToggleChecked
        view.onDeactivate = onDeactivate
    }

    final class KeyHandlingView: WindowEventMonitorView {
        var shortcutSettings: ShortcutSettings?
        var isEnabled = false
        var isActive = false
        var onToggleActivation: (() -> Void)?
        var onMoveUp: (() -> Void)?
        var onMoveDown: (() -> Void)?
        var onToggleChecked: (() -> Void)?
        var onDeactivate: (() -> Void)?

        override class var monitoredEvents: NSEvent.EventTypeMask { [.keyDown, .leftMouseDown] }

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            if event.type == .leftMouseDown {
                if isActive {
                    onDeactivate?()
                }
                return event
            }

            // A priority badge's popup owns ↑/↓/Return/Escape and the digits while it shows.
            if PriorityPopupController.shared.isPresented { return event }

            guard let settings = shortcutSettings else { return event }

            if isEnabled, settings.binding(for: .editorHighlightQueryTypes).matches(event) {
                if !isActive {
                    // Free the arrows/Return from any focused field.
                    window?.makeFirstResponder(nil)
                }
                onToggleActivation?()
                return nil
            }

            guard isActive else { return event }

            // A text editor took focus back (click or Tab) — let it keep
            // its keys and drop the highlight.
            if window?.firstResponder is NSTextView {
                onDeactivate?()
                return event
            }

            // Arrow (and keypad) keys carry the .function/.numericPad
            // flags on every press — strip them so "no modifiers" means
            // no ⌘/⌥/⌃/⇧ held.
            let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.function, .numericPad])
            switch event.keyCode {
            case 126 where modifierFlags.isEmpty: // up arrow
                onMoveUp?()
                return nil
            case 125 where modifierFlags.isEmpty: // down arrow
                onMoveDown?()
                return nil
            case 36, 76: // return / keypad enter
                guard modifierFlags.isEmpty else { return event }
                onToggleChecked?()
                return nil
            default:
                return event
            }
        }
    }
}

private struct PointMapShortcutKeyHandler: NSViewRepresentable {
    let shortcutSettings: ShortcutSettings
    let onAddQuery: () -> Void

    func makeNSView(context: Context) -> KeyHandlingView {
        let view = KeyHandlingView()
        view.shortcutSettings = shortcutSettings
        view.onAddQuery = onAddQuery
        return view
    }

    func updateNSView(_ nsView: KeyHandlingView, context: Context) {
        nsView.shortcutSettings = shortcutSettings
        nsView.onAddQuery = onAddQuery
    }

    final class KeyHandlingView: WindowEventMonitorView {
        var shortcutSettings: ShortcutSettings?
        var onAddQuery: (() -> Void)?

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            guard let settings = shortcutSettings else { return event }

            // A binding without ⌘/⌃ (the old default was a bare A) is
            // ordinary typing while a text view has focus.
            let binding = settings.binding(for: .editorPointMapAddQuery)
            let isChord = !binding.swiftUIModifiers.isDisjoint(with: [.command, .control])
            if !isChord, event.window?.firstResponder is NSText {
                return event
            }

            if binding.matches(event) {
                onAddQuery?()
                return nil
            }

            return event
        }
    }
}
