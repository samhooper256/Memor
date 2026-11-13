//
//  TypeDetailPageView.swift
//  Memor
//
//  Detail pane for a single type: fields section, query-type editors, preview, and CSS editor.
//

import AppKit
import GRDB
import SwiftUI

struct TypeDetailPageView: View {
    let type: FlashcardType
    let appDatabase: AppDatabase
    let onBack: () -> Void
    /// Opens another type's detail page in place of this one: an extension's
    /// parent, or one of a parent's extensions.
    let onOpenType: (Int64) -> Void

    @EnvironmentObject private var manageOfficesWindowState: ManageOfficesWindowState
    @Environment(\.openWindow) private var openWindow

    @FocusState private var isAddFieldNameFocused: Bool
    @FocusState private var isRenameTypeNameFocused: Bool
    @FocusState private var isRenameQueryTypeNameFocused: Bool
    @State private var activeEditor: FocusedEditor? = .html
    @State private var fields: [TypeField] = []
    @State private var queryTypes: [QueryType] = []
    @State private var selectedQueryTypeID: Int64?
    @State private var selectedQueryHTML = ""
    @State private var selectedTypeCSS = ""
    @State private var selectedHTMLContentMode: HTMLContentMode = .query
    @State private var pendingHTMLSaveQueryTypeID: Int64?
    @State private var pendingHTMLSaveMode: HTMLContentMode = .query
    @State private var pendingHTMLSaveText: String = ""
    @State private var hasPendingHTMLSave: Bool = false
    @State private var htmlSaveTask: Task<Void, Never>?
    @State private var hasPendingCSSSave: Bool = false
    @State private var cssSaveTask: Task<Void, Never>?
    @State private var isSyncingEditorState: Bool = false
    @State private var editorSplitRatio: CGFloat = 0.5
    @State private var errorMessage: String?
    @State private var previewHTML = ""
    @State private var previewErrorMessage: String?
    // The preview hosts a WKWebView, whose synchronous creation (~hundreds of ms
    // the first time) would otherwise block the navigation into this page. Mount
    // it one runloop after the page's first paint so the transition feels instant.
    @State private var isPreviewMounted = false
    @State private var isAddFieldPopoverPresented = false
    @State private var newFieldName = ""
    @State private var newFieldType: FieldKind = .text
    @State private var fieldPendingDeletion: TypeField?
    @State private var fieldPendingRename: TypeField?
    @State private var renamedFieldName = ""
    @State private var displayedTypeName = ""
    @State private var description: String = ""
    @State private var descriptionSaveTask: Task<Void, Never>?
    @State private var isRenameTypePopoverPresented = false
    @State private var renamedTypeName = ""
    @State private var renameTypeError: String?
    @State private var isRenameQueryTypePopoverPresented = false
    @State private var renamedQueryTypeName = ""
    @State private var isAddQueryTypePopoverPresented = false
    @State private var newQueryTypeName = ""
    @State private var isDuplicateQueryTypePopoverPresented = false
    @State private var duplicateQueryTypeName = ""
    @State private var queryTypePendingDeletion: QueryType?

    // Person only
    @State private var personResetOnConnectionChange = false
    @State private var isPersonResetInfoPopoverPresented = false
    @State private var isPersonOfficesElementInfoPopoverPresented = false
    @State private var isInstanceIDInfoPopoverPresented = false
    @State private var isOfficeQueryDetailsInfoPopoverPresented = false
    @State private var isOfficeQueryFooterInfoPopoverPresented = false
    /// Live copy of the customizable built-in-query "details" HTML (Person only).
    @State private var personBuiltinQueryHTML = ""
    /// Live copy of the per-office question template HTML (Person only).
    @State private var personOfficeQueryHTML = ""
    /// Live copy of the office query footer HTML (Person only).
    @State private var personOfficeQueryFooterHTML = ""

    /// Sentinel `selectedQueryTypeID`s for the synthetic, non-deleteable
    /// "Built-in Relationship Queries" / "Built-in Office Query Details" /
    /// "Built-in Office Query Answer Footer" entries (Person only). Real
    /// query-type ids are positive.
    private static let builtinQueriesSelectionID: Int64 = -1
    private static let builtinOfficeQueriesSelectionID: Int64 = -2
    private static let builtinOfficeQueryFooterSelectionID: Int64 = -3

    // MARK: Type extensions
    //
    // On a type extension's page, `fields` and `queryTypes` hold the PARENT's
    // (inherited) entries too — an entry's `typeID` says whose it is. The
    // inherited ones are shown read-only; only the extension's own can be
    // added, edited, reordered or deleted here. The CSS editor holds the
    // extension's own CSS, which renders after the parent's.

    /// The parent's name, for an extension's page ("" until loaded).
    @State private var parentTypeName = ""
    /// The parent's CSS, which the preview applies before the extension's.
    @State private var parentTypeCSS = ""
    /// A parent type's extensions, linked from its page.
    @State private var extensions: [FlashcardType] = []
    @State private var isAddExtensionPopoverPresented = false
    /// The name a rename edits: the type's own (an extension's part after
    /// the period).
    @State private var displayedOwnName = ""

    /// The type's own fields — all of them, for an ordinary type.
    private var ownFields: [TypeField] {
        fields.filter { $0.typeID == type.id }
    }

    /// An extension's inherited (parent's) fields; none for an ordinary type.
    private var inheritedFields: [TypeField] {
        fields.filter { $0.typeID != type.id }
    }

    /// Whether the selected query type belongs to the parent — shown, but
    /// not editable here.
    private var isSelectedQueryTypeInherited: Bool {
        selectedQueryType.map { $0.typeID != type.id } ?? false
    }

    private var selectedQueryType: QueryType? {
        guard let selectedQueryTypeID else { return nil }
        return queryTypes.first(where: { $0.id == selectedQueryTypeID })
    }

    /// Whether the synthetic "Built-in Relationship Queries" entry is selected.
    private var isBuiltinQueriesSelected: Bool {
        type.isBuiltinPerson && selectedQueryTypeID == Self.builtinQueriesSelectionID
    }

    /// Whether the synthetic "Built-in Office Query Details" entry is selected.
    private var isBuiltinOfficeQueriesSelected: Bool {
        type.isBuiltinPerson && selectedQueryTypeID == Self.builtinOfficeQueriesSelectionID
    }

    /// Whether the synthetic "Built-in Office Query Answer Footer" entry is selected.
    private var isBuiltinOfficeQueryFooterSelected: Bool {
        type.isBuiltinPerson && selectedQueryTypeID == Self.builtinOfficeQueryFooterSelectionID
    }

    /// Any synthetic built-in entry (all are Question-only, non-renameable).
    private var isAnyBuiltinSelected: Bool {
        isBuiltinQueriesSelected || isBuiltinOfficeQueriesSelected || isBuiltinOfficeQueryFooterSelected
    }

    /// The query-types toolbar + editor show whenever there's something to edit:
    /// any user query type, or (on Person) always, thanks to the built-in entries.
    private var showsQueryTypesSection: Bool {
        type.isBuiltinPerson || !displayedQueryTypes.isEmpty
    }

    /// By id — on an extension's page the inherited query types first, then
    /// its own.
    private var displayedQueryTypes: [QueryType] {
        queryTypes.sorted { lhs, rhs in
            let lhsIsOwn = lhs.typeID == type.id
            let rhsIsOwn = rhs.typeID == type.id
            if lhsIsOwn != rhsIsOwn { return !lhsIsOwn }
            return lhs.id < rhs.id
        }
    }

    /// The query type selected when the page opens or the selection is lost:
    /// the type's first own one, else the first inherited one, else (Person)
    /// the built-in entry.
    private var defaultQueryTypeSelectionID: Int64? {
        displayedQueryTypes.first(where: { $0.typeID == type.id })?.id
            ?? displayedQueryTypes.first?.id
            ?? (type.isBuiltinPerson ? Self.builtinQueriesSelectionID : nil)
    }

    var body: some View {
        if type.isBuiltin && !type.isPerson {
            builtinTypeBody
        } else {
            // Person is built-in but partially editable: user fields and query
            // types are fully editable, the protected fields and the type name
            // are locked, and Person-specific sections appear below the fields.
            editableTypeBody
        }
    }

    // Trailing "ID: N" + copy button shared by both header variants, matching
    // the Collections detail header.
    @ViewBuilder
    private var typeIDBadge: some View {
        Spacer(minLength: 0)

        Text("ID: \(type.id)")
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)

        CopyIDButton(id: type.id)
    }

    private var builtinTypeBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button(action: onBack) {
                    Label(AppTab.types.title, systemImage: "chevron.left")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])

                HStack(spacing: 12) {
                    Text(type.name)
                        .font(.largeTitle)
                        .fontWeight(.semibold)
                        .textSelection(.enabled)

                    typeIDBadge
                }
                .frame(maxWidth: .infinity)

                Text("Built-in type — not editable")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var editableTypeBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button(action: onBack) {
                    Label(AppTab.types.title, systemImage: "chevron.left")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])

                HStack(spacing: 12) {
                    Text(displayedTypeName.isEmpty ? type.name : displayedTypeName)
                        .font(.largeTitle)
                        .fontWeight(.semibold)
                        .textSelection(.enabled)

                    if type.isBuiltinPerson {
                        Text("(built-in)")
                            .font(.title3)
                            .foregroundStyle(.secondary)

                        Button {
                            manageOfficesWindowState.requestOpen()
                            openWindow(id: "manage-offices")
                        } label: {
                            Label("Edit Offices", systemImage: "building.columns")
                        }
                        .buttonStyle(.bordered)
                    }

                    if !type.isBuiltinPerson {
                    Button {
                        // An extension's rename edits its own name — the part
                        // after the period.
                        renamedTypeName = displayedOwnName.isEmpty ? type.ownName : displayedOwnName
                        renameTypeError = nil
                        activeEditor = nil
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        isRenameTypePopoverPresented = true
                    } label: {
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $isRenameTypePopoverPresented, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(type.isExtension ? "Edit Extension Name" : "Edit Type Name")
                                .font(.headline)

                            TextField(type.isExtension ? "Extension Name" : "Type Name", text: $renamedTypeName)
                                .solidFocusField()
                                .focused($isRenameTypeNameFocused)
                                .onSubmit {
                                    Task {
                                        await renameType()
                                    }
                                }

                            if let renameTypeError {
                                Text(renameTypeError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            HStack {
                                Spacer()

                                Button("Cancel") {
                                    isRenameTypePopoverPresented = false
                                }

                                Button("Save") {
                                    Task {
                                        await renameType()
                                    }
                                }
                                .keyboardShortcut(.defaultAction)
                                .disabled(renamedTypeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(16)
                        .frame(width: 280)
                        .onAppear {
                            DispatchQueue.main.async {
                                isRenameTypeNameFocused = true
                            }
                        }
                    }
                    }

                    typeIDBadge
                }
                .frame(maxWidth: .infinity)

                extensionLinksRow

                DescriptionEditor(text: $description)
                    .onChange(of: description) { _, newValue in
                        descriptionSaveTask?.cancel()
                        descriptionSaveTask = Task {
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            guard !Task.isCancelled else { return }
                            try? appDatabase.updateTypeDescription(typeID: type.id, description: newValue)
                        }
                    }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                } else {
                    Text("Fields")
                        .font(.title3)
                        .fontWeight(.semibold)

                    VStack(alignment: .leading, spacing: 6) {
                    if type.isExtension {
                        // The parent's fields: every instance of the
                        // extension has them, but they are edited on the
                        // parent's page.
                        Text("Inherited from \(parentTypeName)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        InheritedFieldsListView(fields: inheritedFields)

                        Text("Added by this extension")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)

                        if ownFields.isEmpty {
                            Text("No fields of its own yet.")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !ownFields.isEmpty {
                    FieldsSectionView(
                        fields: ownFields,
                        onEditField: { field in
                            renamedFieldName = field.name
                            fieldPendingRename = field
                        },
                        onDeleteField: { field in
                            fieldPendingDeletion = field
                        },
                        onReorder: { orderedIDs in
                            Task { await reorderFields(orderedIDs: orderedIDs) }
                        }
                    )
                    }

                    RenameFieldPopoverAnchor(
                        fieldPendingRename: $fieldPendingRename,
                        renamedFieldName: $renamedFieldName,
                        isFieldNameFocused: $isAddFieldNameFocused,
                        onSubmit: { field in
                            Task {
                                await renameField(field)
                            }
                        },
                        onCancel: {
                            fieldPendingRename = nil
                        }
                    )

                    Button("Add Field") {
                        newFieldName = ""
                        isAddFieldPopoverPresented = true
                    }
                    .popover(isPresented: $isAddFieldPopoverPresented, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Add Field")
                                .font(.headline)

                            TextField("Field Name", text: $newFieldName)
                                .solidFocusField()
                                .focused($isAddFieldNameFocused)
                                .onSubmit {
                                    Task {
                                        await addField()
                                    }
                                }

                            Text("You can rename this later.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Picker("Field Type", selection: $newFieldType) {
                                Text("Text").tag(FieldKind.text)
                                Text("Boolean").tag(FieldKind.boolean)
                            }
                            .pickerStyle(.radioGroup)

                            Text("Field type can't be changed later.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack {
                                Spacer()

                                Button("Cancel") {
                                    isAddFieldPopoverPresented = false
                                }

                                Button("Add") {
                                    Task {
                                        await addField()
                                    }
                                }
                                .keyboardShortcut(.defaultAction)
                                .disabled(newFieldName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(16)
                        .frame(width: 280)
                        .onAppear {
                            isAddFieldNameFocused = true
                        }
                    }
                    }

                    if type.isBuiltinPerson {
                        personBuiltinQueriesSection
                        personOfficeQueriesSection
                    }

                    Text("Query Types")
                        .font(.title3)
                        .fontWeight(.semibold)

                    queryTypesToolbar

                    queryEditorAndPreview
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onExitCommand(perform: onBack)
        .task {
            await loadTypeDetails()
            // First paint (page chrome + editors) is done; now bring in the
            // WebView-backed preview without having blocked the navigation.
            isPreviewMounted = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .memorDidChangeDatabase)) { _ in
            reloadCodeAfterExternalChange()
        }
        .onChange(of: selectedQueryTypeID) { _, newValue in
            flushPendingHTMLSave()
            syncSelectedQueryTypeEditorState(selectedQueryTypeID: newValue)
        }
        .onChange(of: selectedHTMLContentMode) { _, _ in
            flushPendingHTMLSave()
            syncSelectedQueryTypeEditorState(selectedQueryTypeID: selectedQueryTypeID)
        }
        .onChange(of: selectedQueryHTML) { _, _ in
            refreshPreviewCanvas()
            guard !isSyncingEditorState else { return }
            scheduleHTMLAutoSave()
        }
        .onChange(of: selectedTypeCSS) { _, _ in
            refreshPreviewCanvas()
            guard !isSyncingEditorState else { return }
            scheduleCSSAutoSave()
        }
        .onDisappear {
            flushPendingHTMLSave()
            flushPendingCSSSave()
        }
        .modifier(TypeDetailAlertsModifier(
            fieldPendingDeletion: $fieldPendingDeletion,
            queryTypePendingDeletion: $queryTypePendingDeletion,
            onDeleteField: { field in Task { await deleteField(field) } },
            onDeleteQueryType: { queryType in Task { await deleteQueryType(queryType) } }
        ))
        .onChange(of: isRenameQueryTypePopoverPresented) { _, isPresented in
            guard isPresented else { return }
            activeEditor = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: isRenameTypePopoverPresented) { _, isPresented in
            guard isPresented else { return }
            activeEditor = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: isAddQueryTypePopoverPresented) { _, isPresented in
            guard isPresented else { return }
            activeEditor = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: isDuplicateQueryTypePopoverPresented) { _, isPresented in
            guard isPresented else { return }
            activeEditor = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    /// Under the title: an extension's link to its parent, or a parent's
    /// links to its extensions (nothing for a type without relatives).
    @ViewBuilder
    private var extensionLinksRow: some View {
        if type.isExtension {
            HStack(spacing: 6) {
                Text("Extension of")
                    .foregroundStyle(.secondary)

                if let parentTypeID = type.parentTypeID {
                    Button(parentTypeName.isEmpty ? "its parent type" : parentTypeName) {
                        onOpenType(parentTypeID)
                    }
                    .buttonStyle(.link)
                }

                Text("— its instances have all the fields and query types of \(parentTypeName.isEmpty ? "its parent type" : parentTypeName), plus the ones added here.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        } else if type.canHaveExtensions {
            // The extensions flow as links, with Add Extension after them.
            FlowLayout(spacing: 8) {
                if !extensions.isEmpty {
                    Text(extensions.count == 1 ? "Extension:" : "Extensions:")
                        .foregroundStyle(.secondary)
                }

                ForEach(extensions) { typeExtension in
                    Button(typeExtension.ownName) {
                        onOpenType(typeExtension.id)
                    }
                    .buttonStyle(.link)
                    .help("Open \(typeExtension.name)")
                }

                Button("Add Extension") {
                    activeEditor = nil
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    isAddExtensionPopoverPresented = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Add an extended version of \(displayedTypeName.isEmpty ? type.name : displayedTypeName): all of its fields and query types, plus its own")
                .popover(isPresented: $isAddExtensionPopoverPresented, arrowEdge: .bottom) {
                    RenamePopover(
                        title: "Add Extension of \u{201C}\(displayedTypeName.isEmpty ? type.name : displayedTypeName)\u{201D}",
                        placeholder: "Extension Name",
                        initialName: "",
                        commitTitle: "Create",
                        onCommit: { name in addExtension(named: name) },
                        onCancel: { isAddExtensionPopoverPresented = false }
                    )
                }
            }
            .font(.callout)
        }
    }

    /// Creates an extension of this type and opens its page. Returns the
    /// error to show in the popover (a taken name, a period, a leading
    /// digit), or nil once created.
    @MainActor
    private func addExtension(named name: String) -> String? {
        do {
            let created = try appDatabase.createTypeExtension(parentTypeID: type.id, name: name)
            isAddExtensionPopoverPresented = false
            onOpenType(created.id)
            return nil
        } catch {
            return (error as? DatabaseError)?.message ?? "Failed to add the extension."
        }
    }

    private var personBuiltinQueriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Built-in Relationship Queries")
                .font(.title3)
                .fontWeight(.semibold)

            builtinQueryRowsCard(personBuiltinQueryRows)

            Text("Enabled per person in the instance editor. Answers are computed from the person's relationships and rendered with this type's CSS.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Toggle(
                    "Reset affected queries when connections change",
                    isOn: Binding(
                        get: { personResetOnConnectionChange },
                        set: { isOn in
                            personResetOnConnectionChange = isOn
                            try? appDatabase.setPersonResetQueriesOnConnectionChange(isOn)
                        }
                    )
                )
                .toggleStyle(.checkbox)

                Button {
                    isPersonResetInfoPopoverPresented = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $isPersonResetInfoPopoverPresented, arrowEdge: .bottom) {
                    Text("Whenever a Person's relationship to another Person instance changes, every enabled built-in query that asks about that relationship — on this person or anyone the change propagates to — is reset to new. A green toast reports how many queries were reset after each save.")
                        .font(.callout)
                        .frame(width: 320, alignment: .leading)
                        .padding(12)
                }
                .help("What does this do?")
            }
        }
    }

    private var personBuiltinQueryRows: [(String, String)] {
        [
            ("Mother", "Who is this person's mother?"),
            ("Father", "Who is this person's father?"),
            ("Parents", "Who are this person's parents?"),
            ("Adoptive Mother", "Who is this person's adoptive mother?"),
            ("Adoptive Father", "Who is this person's adoptive father?"),
            ("Partners", "Who are this person's partners, and when?"),
            ("Children","Who are this person's children, grouped by partner?"),
            ("Children with {partner}", "One query per listed partner."),
            ("Full Siblings", "Who shares both parents with this person?"),
        ]
    }

    /// The rounded list of (name, description) rows in the Person page's two
    /// built-in query sections.
    private func builtinQueryRowsCard(_ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.0)
                    Text(row.1)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if index < rows.count - 1 {
                    Divider()
                }
            }
        }
        .background(Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }

    private var personOfficeQueriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Built-in Office Queries")
                .font(.title3)
                .fontWeight(.semibold)

            builtinQueryRowsCard(personOfficeQueryRows)

            Text("Offices are managed via Edit Offices and assigned per person in the instance editor. The question HTML (Built-in Office Query Details, under Query Types) supports the {{@Office}}, {{@WhenBegan}}, {{@WhenEnded}}, and {{@Note}} tokens; the Built-in Office Query Answer Footer is injected below each answer's office list; answers are computed from the person's holdings and succession links.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var personOfficeQueryRows: [(String, String)] {
        [
            ("Office: {office}", "One query per office the person holds, however many separate terms; the answer shows one predecessors/person/successors row per term."),
            ("All Offices", "Which offices has this person held?"),
        ]
    }

    private var queryTypesToolbar: some View {
        HStack(spacing: 12) {
                        // The nil check keeps the Picker unmounted for the first frames of a
                        // Person page, before loadTypeDetails() sets the selection — a Picker
                        // whose optional selection is nil (no matching tag) logs a SwiftUI
                        // "Invalid Configuration" fault. Post-load, nil implies the section
                        // is hidden anyway (deletion falls back to the built-in sentinel).
                        if showsQueryTypesSection, selectedQueryTypeID != nil {
                            Picker("Edit Query Type:", selection: $selectedQueryTypeID) {
                                if type.isBuiltinPerson {
                                    Text("Built-in Relationship Queries")
                                        .tag(Optional(Self.builtinQueriesSelectionID))
                                    Text("Built-in Office Query Details")
                                        .tag(Optional(Self.builtinOfficeQueriesSelectionID))
                                    Text("Built-in Office Query Answer Footer")
                                        .tag(Optional(Self.builtinOfficeQueryFooterSelectionID))
                                }
                                ForEach(displayedQueryTypes) { queryType in
                                    // An extension's page lists the parent's
                                    // query types too, marked as inherited.
                                    Text(queryType.typeID == type.id
                                         ? queryType.name
                                         : "\(queryType.name) (from \(parentTypeName))")
                                        .tag(Optional(queryType.id))
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        if !displayedQueryTypes.isEmpty {
                            Button("Rename") {
                                guard let selectedQueryType else { return }
                                renamedQueryTypeName = selectedQueryType.name
                                activeEditor = nil
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                isRenameQueryTypePopoverPresented = true
                            }
                            .buttonStyle(.bordered)
                            .foregroundStyle(.secondary)
                            .disabled(selectedQueryType == nil || isSelectedQueryTypeInherited)
                            .popover(isPresented: $isRenameQueryTypePopoverPresented, arrowEdge: .bottom) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Rename Query Type")
                                        .font(.headline)
                                    
                                    TextField("Query Type Name", text: $renamedQueryTypeName)
                                        .solidFocusField()
                                        .focused($isRenameQueryTypeNameFocused)
                                        .onSubmit {
                                            Task {
                                                await renameSelectedQueryType()
                                            }
                                        }
                                    
                                    HStack {
                                        Spacer()
                                        
                                        Button("Cancel") {
                                            isRenameQueryTypePopoverPresented = false
                                        }
                                        
                                        Button("Save") {
                                            Task {
                                                await renameSelectedQueryType()
                                            }
                                        }
                                        .keyboardShortcut(.defaultAction)
                                        .disabled(renamedQueryTypeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    }
                                }
                                .padding(16)
                                .frame(width: 280)
                                .onAppear {
                                    DispatchQueue.main.async {
                                        isRenameQueryTypeNameFocused = true
                                    }
                                }
                            }
                        }

                        Button("Add Query Type") {
                            newQueryTypeName = ""
                            activeEditor = nil
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            isAddQueryTypePopoverPresented = true
                        }
                        .buttonStyle(.borderedProminent)
                        .popover(isPresented: $isAddQueryTypePopoverPresented, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Add Query Type")
                                    .font(.headline)

                                TextField("Query Type Name", text: $newQueryTypeName)
                                    .solidFocusField()
                                    .focused($isRenameQueryTypeNameFocused)
                                    .onSubmit {
                                        Task {
                                            await addQueryType()
                                        }
                                    }

                                HStack {
                                    Spacer()

                                    Button("Cancel") {
                                        isAddQueryTypePopoverPresented = false
                                    }

                                    Button("Add") {
                                        Task {
                                            await addQueryType()
                                        }
                                    }
                                    .keyboardShortcut(.defaultAction)
                                    .disabled(newQueryTypeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .padding(16)
                            .frame(width: 280)
                            .onAppear {
                                DispatchQueue.main.async {
                                    isRenameQueryTypeNameFocused = true
                                }
                            }
                        }
                        if !displayedQueryTypes.isEmpty {
                            Button("Duplicate Query Type") {
                                duplicateQueryTypeName = ""
                                activeEditor = nil
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                isDuplicateQueryTypePopoverPresented = true
                            }
                            .buttonStyle(.bordered)
                            .disabled(selectedQueryType == nil)
                            .popover(isPresented: $isDuplicateQueryTypePopoverPresented, arrowEdge: .bottom) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Duplicate Query Type")
                                        .font(.headline)

                                    TextField("Query Type Name", text: $duplicateQueryTypeName)
                                        .solidFocusField()
                                        .focused($isRenameQueryTypeNameFocused)
                                        .onSubmit {
                                            Task {
                                                await duplicateSelectedQueryType()
                                            }
                                        }

                                    HStack {
                                        Spacer()

                                        Button("Cancel") {
                                            isDuplicateQueryTypePopoverPresented = false
                                        }

                                        Button("Duplicate") {
                                            Task {
                                                await duplicateSelectedQueryType()
                                            }
                                        }
                                        .keyboardShortcut(.defaultAction)
                                        .disabled(duplicateQueryTypeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    }
                                }
                                .padding(16)
                                .frame(width: 280)
                                .onAppear {
                                    DispatchQueue.main.async {
                                        isRenameQueryTypeNameFocused = true
                                    }
                                }
                            }
                        }
                        if !displayedQueryTypes.isEmpty {
                            Button("Delete Query Type") {
                                queryTypePendingDeletion = selectedQueryType
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .disabled(selectedQueryType == nil || isSelectedQueryTypeInherited)
                        }
                    }
    }

    @ViewBuilder
    private var queryEditorAndPreview: some View {
        if showsQueryTypesSection {
                        HStack(spacing: 16) {
                            RadioSelectionButton(
                                title: "Question",
                                isSelected: selectedHTMLContentMode == .query
                            ) {
                                selectedHTMLContentMode = .query
                            }

                            // Built-in queries have no editable answer (answers are
                            // computed from relationship/office data), so only
                            // "Question" shows.
                            if !isAnyBuiltinSelected {
                                RadioSelectionButton(
                                    title: "Answer",
                                    isSelected: selectedHTMLContentMode == .answer
                                ) {
                                    selectedHTMLContentMode = .answer
                                }

                                Button {
                                    isInstanceIDInfoPopoverPresented = true
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .popover(isPresented: $isInstanceIDInfoPopoverPresented, arrowEdge: .bottom) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("The {{#InstanceID}} placeholder")
                                            .font(.headline)
                                        Text("In a query type's HTML, {{#InstanceID}} substitutes to the instance's numeric id when the query renders. For example, <a href=\"id:{{#InstanceID}}\">details</a> makes a link that opens the instance being shown. It works in the question and answer HTML alike, including question content spliced into an answer by {{#QuestionContent}}. The preview on this page renders no specific instance, so the placeholder substitutes to nothing here.")
                                            .font(.callout)
                                    }
                                    .frame(width: 360, alignment: .leading)
                                    .padding(12)
                                }
                                .help("What is {{#InstanceID}}?")
                            }

                            if isSelectedQueryTypeInherited {
                                Text("Inherited from \(parentTypeName) — read-only here. Duplicate it to make an editable copy for this extension.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }

                            if type.isPerson, !isAnyBuiltinSelected {
                                Button {
                                    isPersonOfficesElementInfoPopoverPresented = true
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .popover(isPresented: $isPersonOfficesElementInfoPopoverPresented, arrowEdge: .bottom) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("The _offices element")
                                            .font(.headline)
                                        Text("In a Person query's HTML, the first element with the id _offices—for example <div id=\"_offices\"></div>—has its contents replaced when the query renders. Later elements with the id are left alone. The replacement is one three-panel succession row per office term this person held—an office held twice gets two rows—in the person's office order. The left and right panels list that term's predecessors and successors. The middle panel shows the office name, a colon, and the held period—not the person's name. The term's note, when present, appears on its own line beneath. Style the rows with the .office-succession CSS classes. The preview on this page renders no specific person, so the element is left as typed here.")
                                            .font(.callout)
                                    }
                                    .frame(width: 360, alignment: .leading)
                                    .padding(12)
                                }
                                .help("Person query HTML features")
                            }

                            if isBuiltinOfficeQueriesSelected {
                                Button {
                                    isOfficeQueryDetailsInfoPopoverPresented = true
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .popover(isPresented: $isOfficeQueryDetailsInfoPopoverPresented, arrowEdge: .bottom) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("Built-in Office Query Details")
                                            .font(.headline)
                                        Text("This HTML is the question side of every built-in office query. A per-office question renders it once per term the person held the office; the All Offices answer renders it once per term of every office, in the person's office order. The {{@Office}}, {{@WhenBegan}}, {{@WhenEnded}}, and {{@Note}} tokens substitute that term's values before the normal {{FieldName}} placeholders resolve. The answer side of a per-office query—the predecessors/person/successors rows—is fixed and not editable. The preview on this page renders no specific person, so the {{@…}} tokens are left as typed here.")
                                            .font(.callout)
                                    }
                                    .frame(width: 360, alignment: .leading)
                                    .padding(12)
                                }
                                .help("What is this HTML?")
                            }

                            if isBuiltinOfficeQueryFooterSelected {
                                Button {
                                    isOfficeQueryFooterInfoPopoverPresented = true
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .popover(isPresented: $isOfficeQueryFooterInfoPopoverPresented, arrowEdge: .bottom) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("Built-in Office Query Answer Footer")
                                            .font(.headline)
                                        Text("This HTML is injected below the list of offices in the answer of every built-in office query—below the predecessors/person/successors rows on a per-office answer, and below the office list in the All Offices answer. Questions are unaffected. It renders once, not per term, so the {{@…}} tokens do not substitute; normal {{FieldName}} placeholders resolve as usual. Leave the HTML empty for no footer.")
                                            .font(.callout)
                                    }
                                    .frame(width: 360, alignment: .leading)
                                    .padding(12)
                                }
                                .help("What is this HTML?")
                            }
                        }

                        queryTypeEditorsCard

                        if isPreviewMounted {
                            PreviewCanvasSection(
                                html: previewHTML,
                                errorMessage: previewErrorMessage
                            )
                            .frame(maxWidth: .infinity)
                        } else {
                            // Reserve the preview's footprint so layout doesn't jump
                            // when the WebView mounts a beat later.
                            Color.clear.frame(maxWidth: .infinity, minHeight: 500)
                        }
        }
    }

    @MainActor
    private func loadTypeDetails() async {
        do {
            let currentType = try appDatabase.fetchType(typeID: type.id) ?? type
            displayedTypeName = currentType.name
            displayedOwnName = currentType.ownName
            description = currentType.description
            isSyncingEditorState = true
            selectedTypeCSS = currentType.css
            isSyncingEditorState = false
            try loadTypeRelatives()
            // Inherited fields and query types included, on an extension's page.
            fields = try appDatabase.fetchFieldsForDisplay(forTypeID: type.id)
            queryTypes = try appDatabase.fetchQueryTypes(forTypeID: type.id)
            if type.isBuiltinPerson {
                personResetOnConnectionChange = (try? appDatabase.fetchPersonResetQueriesOnConnectionChange()) ?? false
                personBuiltinQueryHTML = (try? appDatabase.fetchPersonBuiltinQueryHTML()) ?? PERSON_BUILTIN_QUERY_HTML_DEFAULT
                personOfficeQueryHTML = (try? appDatabase.fetchPersonOfficeQueryHTML()) ?? PERSON_OFFICE_QUERY_HTML_DEFAULT
                personOfficeQueryFooterHTML = (try? appDatabase.fetchPersonOfficeQueryFooterHTML()) ?? PERSON_OFFICE_QUERY_FOOTER_HTML_DEFAULT
            }
            // Person always has the built-in entries to fall back on, even
            // when the user has deleted every ordinary query type.
            selectedQueryTypeID = defaultQueryTypeSelectionID
            syncSelectedQueryTypeEditorState(selectedQueryTypeID: selectedQueryTypeID)
            refreshPreviewCanvas()
            errorMessage = nil
        } catch {
            errorMessage = "Failed to load type details."
        }
    }

    /// The type's relatives: an extension's parent (name + CSS, which the
    /// preview applies first), or a parent's extensions (linked under the
    /// title).
    @MainActor
    private func loadTypeRelatives() throws {
        if let parentTypeID = type.parentTypeID {
            let parentType = try appDatabase.fetchType(typeID: parentTypeID)
            parentTypeName = parentType?.name ?? ""
            parentTypeCSS = parentType?.css ?? ""
            extensions = []
        } else {
            parentTypeName = ""
            parentTypeCSS = ""
            extensions = try appDatabase.fetchTypes().filter { $0.parentTypeID == type.id }
        }
    }

    /// Picks up CSS / query type edits made elsewhere (MCP) while this page is
    /// open. Pending autosaves land first, so the reload can't discard typing,
    /// and the editors — which otherwise hold their own copy of the text —
    /// can't later save a stale buffer over the external change. The editors
    /// only reset their text when it actually differs.
    @MainActor
    private func reloadCodeAfterExternalChange() {
        flushPendingHTMLSave()
        flushPendingCSSSave()
        guard let currentType = try? appDatabase.fetchType(typeID: type.id),
              let latestQueryTypes = try? appDatabase.fetchQueryTypes(forTypeID: type.id)
        else { return }
        displayedTypeName = currentType.name
        displayedOwnName = currentType.ownName
        if selectedTypeCSS != currentType.css {
            isSyncingEditorState = true
            selectedTypeCSS = currentType.css
            isSyncingEditorState = false
        }
        // An extension's page also follows its parent's edits (name, CSS,
        // fields, query types).
        try? loadTypeRelatives()
        if let latestFields = try? appDatabase.fetchFieldsForDisplay(forTypeID: type.id) {
            fields = latestFields
        }
        queryTypes = latestQueryTypes
        if !isAnyBuiltinSelected,
           !latestQueryTypes.contains(where: { $0.id == selectedQueryTypeID }) {
            selectedQueryTypeID = defaultQueryTypeSelectionID
        }
        syncSelectedQueryTypeEditorState(selectedQueryTypeID: selectedQueryTypeID)
        refreshPreviewCanvas()
    }

    private func syncSelectedQueryTypeEditorState(selectedQueryTypeID: Int64?) {
        isSyncingEditorState = true
        defer { isSyncingEditorState = false }

        if type.isBuiltinPerson && selectedQueryTypeID == Self.builtinQueriesSelectionID {
            // No editable answer for built-in queries; the HTML editor shows the
            // shared "details" block sourced from the globals table.
            selectedHTMLContentMode = .query
            selectedQueryHTML = personBuiltinQueryHTML
            activeEditor = .html
            return
        }

        if type.isBuiltinPerson && selectedQueryTypeID == Self.builtinOfficeQueriesSelectionID {
            // The per-office question template ({{@Office}} etc.); the office
            // answer layout is fixed and never editable.
            selectedHTMLContentMode = .query
            selectedQueryHTML = personOfficeQueryHTML
            activeEditor = .html
            return
        }

        if type.isBuiltinPerson && selectedQueryTypeID == Self.builtinOfficeQueryFooterSelectionID {
            // The footer injected below the office list in the ANSWER of
            // every built-in office query (empty = no footer).
            selectedHTMLContentMode = .query
            selectedQueryHTML = personOfficeQueryFooterHTML
            activeEditor = .html
            return
        }

        guard let selectedQueryTypeID,
              let queryType = queryTypes.first(where: { $0.id == selectedQueryTypeID }) else {
            selectedQueryHTML = ""
            activeEditor = .html
            return
        }

        selectedQueryHTML = selectedHTMLContentMode == .query ? queryType.questionHTML : queryType.answerHTML
    }

    private func scheduleHTMLAutoSave() {
        // An inherited query type is read-only on an extension's page.
        guard let queryTypeID = selectedQueryTypeID, !isSelectedQueryTypeInherited else { return }
        pendingHTMLSaveQueryTypeID = queryTypeID
        pendingHTMLSaveMode = selectedHTMLContentMode
        pendingHTMLSaveText = selectedQueryHTML
        hasPendingHTMLSave = true
        htmlSaveTask?.cancel()
        htmlSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            flushPendingHTMLSave()
        }
    }

    private func scheduleCSSAutoSave() {
        hasPendingCSSSave = true
        cssSaveTask?.cancel()
        cssSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            flushPendingCSSSave()
        }
    }

    @MainActor
    private func flushPendingHTMLSave() {
        htmlSaveTask?.cancel()
        htmlSaveTask = nil
        guard hasPendingHTMLSave, let queryTypeID = pendingHTMLSaveQueryTypeID else { return }
        let mode = pendingHTMLSaveMode
        let html = pendingHTMLSaveText
        hasPendingHTMLSave = false

        if queryTypeID == Self.builtinQueriesSelectionID {
            do {
                try appDatabase.setPersonBuiltinQueryHTML(html)
                personBuiltinQueryHTML = html
                errorMessage = nil
            } catch {
                errorMessage = "Failed to save built-in query HTML."
            }
            return
        }

        if queryTypeID == Self.builtinOfficeQueriesSelectionID {
            do {
                try appDatabase.setPersonOfficeQueryHTML(html)
                personOfficeQueryHTML = html
                errorMessage = nil
            } catch {
                errorMessage = "Failed to save office query HTML."
            }
            return
        }

        if queryTypeID == Self.builtinOfficeQueryFooterSelectionID {
            do {
                try appDatabase.setPersonOfficeQueryFooterHTML(html)
                personOfficeQueryFooterHTML = html
                errorMessage = nil
            } catch {
                errorMessage = "Failed to save office query footer HTML."
            }
            return
        }

        do {
            switch mode {
            case .query:
                try appDatabase.updateQuestionHTML(forQueryTypeID: queryTypeID, questionHTML: html)
            case .answer:
                try appDatabase.updateAnswerHTML(forQueryTypeID: queryTypeID, answerHTML: html)
            }
            updateCachedQueryType(queryTypeID: queryTypeID) { queryType in
                QueryType(
                    id: queryType.id,
                    typeID: queryType.typeID,
                    name: queryType.name,
                    questionHTML: mode == .query ? html : queryType.questionHTML,
                    answerHTML: mode == .answer ? html : queryType.answerHTML
                )
            }
            errorMessage = nil
        } catch {
            errorMessage = mode == .query
                ? "Failed to save query HTML."
                : "Failed to save answer HTML."
        }
    }

    @MainActor
    private func flushPendingCSSSave() {
        cssSaveTask?.cancel()
        cssSaveTask = nil
        guard hasPendingCSSSave else { return }
        let css = selectedTypeCSS
        hasPendingCSSSave = false
        do {
            try appDatabase.updateTypeCSS(typeID: type.id, css: css)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to save type CSS."
        }
    }

    @MainActor
    private func renameType() async {
        let trimmedTypeName = renamedTypeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTypeName.isEmpty else { return }

        do {
            try appDatabase.renameType(typeID: type.id, to: trimmedTypeName)
            // The title shows the canonical name ("Parent.name" for an
            // extension), so read it back rather than assume it.
            let renamedType = try appDatabase.fetchType(typeID: type.id)
            displayedTypeName = renamedType?.name ?? trimmedTypeName
            displayedOwnName = renamedType?.ownName ?? trimmedTypeName
            isRenameTypePopoverPresented = false
            renameTypeError = nil
            errorMessage = nil
        } catch {
            // Shown in the popover, which stays up: a rejected name (taken,
            // leading digit, a period) is corrected in place.
            renameTypeError = (error as? DatabaseError)?.message ?? "Failed to rename type."
        }
    }

    @MainActor
    private func renameSelectedQueryType() async {
        guard let selectedQueryTypeID, !isAnyBuiltinSelected else { return }

        let trimmedQueryTypeName = renamedQueryTypeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQueryTypeName.isEmpty else { return }

        do {
            try appDatabase.renameQueryType(queryTypeID: selectedQueryTypeID, to: trimmedQueryTypeName)
            updateCachedQueryType(queryTypeID: selectedQueryTypeID) { queryType in
                QueryType(
                    id: queryType.id,
                    typeID: queryType.typeID,
                    name: trimmedQueryTypeName,
                    questionHTML: queryType.questionHTML,
                    answerHTML: queryType.answerHTML
                )
            }
            isRenameQueryTypePopoverPresented = false
            errorMessage = nil
        } catch {
            errorMessage = "Failed to rename query type."
        }
    }

    @MainActor
    private func addQueryType() async {
        let trimmedQueryTypeName = newQueryTypeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQueryTypeName.isEmpty else { return }

        do {
            let newQueryType = try appDatabase.createQueryType(forTypeID: type.id, name: trimmedQueryTypeName)
            queryTypes = try appDatabase.fetchQueryTypes(forTypeID: type.id)
            selectedQueryTypeID = newQueryType.id
            isAddQueryTypePopoverPresented = false
            errorMessage = nil
        } catch {
            errorMessage = "Failed to add query type."
        }
    }

    @MainActor
    private func duplicateSelectedQueryType() async {
        guard let selectedQueryTypeID, !isAnyBuiltinSelected else { return }

        let trimmedQueryTypeName = duplicateQueryTypeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQueryTypeName.isEmpty else { return }

        do {
            // The copy belongs to THIS type: duplicating an inherited query
            // type on an extension's page gives the extension its own,
            // editable one.
            let newQueryType = try appDatabase.duplicateQueryType(
                sourceQueryTypeID: selectedQueryTypeID,
                name: trimmedQueryTypeName,
                intoTypeID: type.id
            )
            queryTypes = try appDatabase.fetchQueryTypes(forTypeID: type.id)
            self.selectedQueryTypeID = newQueryType.id
            isDuplicateQueryTypePopoverPresented = false
            errorMessage = nil
        } catch {
            errorMessage = "Failed to duplicate query type."
        }
    }

    @MainActor
    private func deleteQueryType(_ queryType: QueryType) async {
        do {
            try appDatabase.deleteQueryType(queryTypeID: queryType.id)
            queryTypes = try appDatabase.fetchQueryTypes(forTypeID: type.id)
            selectedQueryTypeID = defaultQueryTypeSelectionID
            queryTypePendingDeletion = nil
            errorMessage = nil
        } catch {
            errorMessage = "Failed to delete query type."
        }
    }

    private func updateCachedQueryType(
        queryTypeID: Int64,
        transform: (QueryType) -> QueryType
    ) {
        guard let index = queryTypes.firstIndex(where: { $0.id == queryTypeID }) else { return }
        queryTypes[index] = transform(queryTypes[index])
    }

    private var queryTypeEditorsSection: some View {
        QueryTypeEditorsSplitView(
            htmlText: $selectedQueryHTML,
            cssText: $selectedTypeCSS,
            fieldNames: Set(fields.map(\.name)),
            booleanFieldNames: Set(fields.filter { $0.fieldType == .boolean }.map(\.name)),
            activeEditor: $activeEditor,
            splitRatio: $editorSplitRatio,
            htmlTitle: isSelectedQueryTypeInherited ? "HTML — inherited from \(parentTypeName), read-only" : "HTML",
            cssTitle: type.isExtension ? "CSS — this extension's, applied after \(parentTypeName)'s" : "CSS",
            isHTMLEditable: !isSelectedQueryTypeInherited
        )
    }

    /// The CSS the preview renders with: on an extension's page the parent's
    /// CSS first, then the extension's (the editor's text) — as its
    /// instances render.
    private var effectivePreviewTypeCSS: String {
        type.isExtension
            ? AppDatabase.combinedTypeCSS(parentCSS: parentTypeCSS, extensionCSS: selectedTypeCSS)
            : selectedTypeCSS
    }

    private var queryTypeEditorsCard: some View {
        queryTypeEditorsSection
            .frame(height: 500)
            .background(Color(NSColor.controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            }
    }

    private func refreshPreviewCanvas() {
        guard selectedQueryTypeID != nil else {
            previewHTML = ""
            previewErrorMessage = "Select a query type to preview it."
            return
        }

        do {
            let generatedHTML = try {
                switch selectedHTMLContentMode {
                case .query:
                    return try generatePreviewHTMLForQuestion(
                        appDatabase: appDatabase,
                        questionHTML: selectedQueryHTML
                    )
                case .answer:
                    return try generatePreviewHTMLForAnswer(
                        appDatabase: appDatabase,
                        questionHTML: selectedQueryType?.questionHTML ?? "",
                        answerHTML: selectedQueryHTML
                    )
                }
            }()
            try PreviewHTMLValidator.validate(generatedHTML)
            previewHTML = try injectPreviewCSS(into: generatedHTML, typeCSS: effectivePreviewTypeCSS)
            previewErrorMessage = nil
        } catch {
            previewHTML = ""
            previewErrorMessage = error.localizedDescription
        }
    }

    private func injectPreviewCSS(into html: String, typeCSS: String) throws -> String {
        let previewResetCSS = """
        html, body, main {
            width: 100%;
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        """

        let globalQueryCSS = try appDatabase.fetchGlobalQueryCSS()
        let cssSegments = [previewResetCSS, globalQueryCSS, typeCSS].filter { !$0.isEmpty }
        let combinedCSS = cssSegments.joined(separator: "\n\n")

        let styleTag = "<style>\n\(combinedCSS)\n</style>"

        if let headRange = html.range(of: "</head>", options: [.caseInsensitive, .backwards]) {
            var updatedHTML = html
            updatedHTML.insert(contentsOf: "\(styleTag)\n", at: headRange.lowerBound)
            return updatedHTML
        }

        return "\(styleTag)\n\(html)"
    }

    @MainActor
    private func addField() async {
        let trimmedFieldName = newFieldName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFieldName.isEmpty else { return }
        guard isValidNewFieldName(trimmedFieldName) else {
            errorMessage = "Field names must start with a letter and contain only letters and numbers."
            return
        }

        do {
            _ = try appDatabase.addField(toTypeID: type.id, name: trimmedFieldName, fieldType: newFieldType)
            fields = try appDatabase.fetchFieldsForDisplay(forTypeID: type.id)
            newFieldName = ""
            newFieldType = .text
            isAddFieldPopoverPresented = false
            errorMessage = nil
        } catch {
            errorMessage = (error as? DatabaseError)?.message ?? "Failed to add field."
        }
    }

    private func isValidNewFieldName(_ fieldName: String) -> Bool {
        guard let firstCharacter = fieldName.first, firstCharacter.isLetter else {
            return false
        }

        return fieldName.allSatisfy { $0.isLetter || $0.isNumber }
    }

    @MainActor
    private func deleteField(_ field: TypeField) async {
        do {
            try appDatabase.deleteField(fieldID: field.id, fromTypeID: type.id)
            fields.removeAll { $0.id == field.id }
            fields = try appDatabase.fetchFieldsForDisplay(forTypeID: type.id)
            fieldPendingDeletion = nil
            errorMessage = nil
        } catch {
            errorMessage = "Failed to delete field."
        }
    }

    @MainActor
    private func renameField(_ field: TypeField) async {
        let trimmedFieldName = renamedFieldName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFieldName.isEmpty else { return }

        do {
            try appDatabase.renameField(fieldID: field.id, fromTypeID: type.id, to: trimmedFieldName)
            if let index = fields.firstIndex(where: { $0.id == field.id }) {
                let existingField = fields[index]
                fields[index] = TypeField(
                    id: existingField.id,
                    typeID: existingField.typeID,
                    name: trimmedFieldName,
                    fieldIndex: existingField.fieldIndex,
                    fieldDisplayIndex: existingField.fieldDisplayIndex,
                    isPrimary: existingField.isPrimary,
                    fieldType: existingField.fieldType,
                    isProtected: existingField.isProtected
                )
            }
            fieldPendingRename = nil
            errorMessage = nil
        } catch {
            errorMessage = (error as? DatabaseError)?.message ?? "Failed to rename field."
        }
    }

    // Persists a new text-field display order (field_display_index renumbered
    // 1...N) from the drag-reordered list of field IDs — the type's OWN
    // fields; an extension's inherited fields keep the parent's order ahead
    // of them.
    @MainActor
    private func reorderFields(orderedIDs: [Int64]) async {
        guard orderedIDs != ownFields.map(\.id) else { return }
        let reordered = orderedIDs.compactMap { id in ownFields.first(where: { $0.id == id }) }
        guard reordered.count == ownFields.count else { return }
        fields = inheritedFields + reordered

        do {
            try appDatabase.setFieldDisplayOrder(typeID: type.id, orderedFieldIDs: reordered.map(\.id))
            fields = try appDatabase.fetchFieldsForDisplay(forTypeID: type.id)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to reorder fields."
        }
    }
}

private struct TypeDetailAlertsModifier: ViewModifier {
    @Binding var fieldPendingDeletion: TypeField?
    @Binding var queryTypePendingDeletion: QueryType?
    let onDeleteField: (TypeField) -> Void
    let onDeleteQueryType: (QueryType) -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                "Are you sure you want to delete this field?",
                isPresented: Binding(
                    get: { fieldPendingDeletion != nil },
                    set: { if !$0 { fieldPendingDeletion = nil } }
                ),
                presenting: fieldPendingDeletion
            ) { field in
                Button("Delete", role: .destructive) { onDeleteField(field) }
                Button("Cancel", role: .cancel) { fieldPendingDeletion = nil }
            } message: { _ in
                Text("This action is irreversible. All data stored in this field, across all instances, will be deleted.")
            }
            .alert(
                "Are you sure you want to delete \(queryTypePendingDeletion?.name ?? "")?",
                isPresented: Binding(
                    get: { queryTypePendingDeletion != nil },
                    set: { if !$0 { queryTypePendingDeletion = nil } }
                ),
                presenting: queryTypePendingDeletion
            ) { queryType in
                Button("Delete", role: .destructive) { onDeleteQueryType(queryType) }
                Button("Cancel", role: .cancel) { queryTypePendingDeletion = nil }
            } message: { _ in
                Text("This action is irreversible.")
            }
    }
}

private struct FieldRowFramePreferenceKey: PreferenceKey {
    static let defaultValue: [Int64: CGRect] = [:]
    static func reduce(value: inout [Int64: CGRect], nextValue: () -> [Int64: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct FieldsSectionView: View {
    let fields: [TypeField]
    let onEditField: (TypeField) -> Void
    let onDeleteField: (TypeField) -> Void
    let onReorder: (_ orderedIDs: [Int64]) -> Void

    private static let coordinateSpaceName = "fieldsList"

    // The field currently being dragged (rendered as an invisible "hole").
    @State private var draggingID: Int64?
    // The live visual order while dragging; nil when not dragging.
    @State private var liveOrder: [Int64]?
    // Continuously-captured row frames, and a snapshot frozen at drag start so
    // the target index stays stable while rows reflow around the hole.
    @State private var rowFrames: [Int64: CGRect] = [:]
    @State private var frozenFrames: [Int64: CGRect] = [:]

    private var displayedFields: [TypeField] {
        guard let liveOrder else { return fields }
        return liveOrder.compactMap { id in fields.first(where: { $0.id == id }) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(displayedFields.enumerated()), id: \.element.id) { index, field in
                fieldRow(field)

                if index < displayedFields.count - 1 {
                    Divider()
                }
            }
        }
        .coordinateSpace(name: Self.coordinateSpaceName)
        .onPreferenceChange(FieldRowFramePreferenceKey.self) { frames in
            rowFrames = frames
        }
        .onChange(of: fields.map(\.id)) { _, _ in
            // The parent has committed a new field order; drop the temporary
            // drag order so the view tracks `fields` again.
            if draggingID == nil {
                liveOrder = nil
            }
        }
        .background(Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }

    private func fieldKindIconName(_ field: TypeField) -> String {
        switch field.fieldType {
        case .boolean: return "checkmark.square"
        case .sex: return "person.fill"
        case .text: return "textformat"
        }
    }

    private func fieldKindHelp(_ field: TypeField) -> String {
        switch field.fieldType {
        case .boolean: return "Boolean field"
        case .sex: return "Sex field (built-in)"
        case .text: return "Text field"
        }
    }

    @ViewBuilder
    private func fieldRow(_ field: TypeField) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .font(.caption)

            Image(systemName: fieldKindIconName(field))
                .foregroundStyle(.secondary)
                .help(fieldKindHelp(field))

            Text(field.name)
                .frame(maxWidth: .infinity, alignment: .leading)

            if field.isProtected {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                    .help("Built-in field — can't be renamed or deleted")
            } else {
                Button {
                    onEditField(field)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)

                Button {
                    onDeleteField(field)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        // The dragged row becomes the hole: it keeps its size (so the gap is
        // row-shaped) but is invisible.
        .opacity(draggingID == field.id ? 0 : 1)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: FieldRowFramePreferenceKey.self,
                    value: [field.id: proxy.frame(in: .named(Self.coordinateSpaceName))]
                )
            }
        )
        .pointerStyle(draggingID == nil ? .grabIdle : .grabActive)
        .gesture(reorderGesture(for: field))
    }

    private func reorderGesture(for field: TypeField) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                if draggingID != field.id {
                    draggingID = field.id
                    frozenFrames = rowFrames
                    liveOrder = fields.map(\.id)
                }
                updateLiveOrder(draggedID: field.id, locationY: value.location.y)
            }
            .onEnded { _ in
                let finalOrder = liveOrder ?? fields.map(\.id)
                let originalOrder = fields.map(\.id)
                draggingID = nil
                frozenFrames = [:]
                if finalOrder != originalOrder {
                    // Keep showing the reordered list until the parent commits the
                    // new `fields` order; clearing liveOrder now would briefly flash
                    // the pre-swap order. `.onChange(of: fields)` clears it.
                    liveOrder = finalOrder
                    onReorder(finalOrder)
                } else {
                    liveOrder = nil
                }
            }
    }

    // Places the dragged field into the slot under the pointer, using the frozen
    // (drag-start) row midpoints so the computation doesn't oscillate as the
    // visible rows reflow.
    private func updateLiveOrder(draggedID: Int64, locationY: CGFloat) {
        let others = fields.map(\.id).filter { $0 != draggedID }
        var newIndex = 0
        for id in others {
            if let midY = frozenFrames[id]?.midY, midY < locationY {
                newIndex += 1
            }
        }

        var order = others
        order.insert(draggedID, at: newIndex)
        if order != liveOrder {
            withAnimation(.easeInOut(duration: 0.15)) {
                liveOrder = order
            }
        }
    }
}

/// The parent's fields on a type extension's page: the same rows as the
/// editable list, without the drag handle or the edit/delete buttons.
private struct InheritedFieldsListView: View {
    let fields: [TypeField]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                HStack(spacing: 12) {
                    Image(systemName: iconName(for: field))
                        .foregroundStyle(.secondary)

                    Text(field.name)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "lock.fill")
                        .foregroundStyle(.tertiary)
                        .help("Inherited — edit it on the parent type's page")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if index < fields.count - 1 {
                    Divider()
                }
            }
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }

    private func iconName(for field: TypeField) -> String {
        switch field.fieldType {
        case .boolean: return "checkmark.square"
        case .sex: return "person.fill"
        case .text: return "textformat"
        }
    }
}

private struct RenameFieldPopoverAnchor: View {
    // Item-based presentation (see the popover rule in CLAUDE.md): keying the
    // popover on the pending field itself makes an empty-content presentation
    // unrepresentable. Dismissal = nil-ing the binding.
    @Binding var fieldPendingRename: TypeField?
    @Binding var renamedFieldName: String
    let isFieldNameFocused: FocusState<Bool>.Binding
    let onSubmit: (TypeField) -> Void
    let onCancel: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .popover(item: $fieldPendingRename, arrowEdge: .bottom) { fieldPendingRename in
                VStack(alignment: .leading, spacing: 12) {
                    Text("Edit Field")
                        .font(.headline)

                    TextField("Field Name", text: $renamedFieldName)
                        .solidFocusField()
                        .focused(isFieldNameFocused)
                        .onSubmit {
                            onSubmit(fieldPendingRename)
                        }

                    Text("You can change this later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Spacer()

                        Button("Cancel") {
                            onCancel()
                        }

                        Button("Save") {
                            onSubmit(fieldPendingRename)
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(renamedFieldName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
                .frame(width: 280)
                .onAppear {
                    isFieldNameFocused.wrappedValue = true
                }
            }
    }
}

