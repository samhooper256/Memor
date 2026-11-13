//
//  TypesPageView.swift
//  Memor
//
//  Created by Codex on 4/1/26.
//

import AppKit
import GRDB
import SwiftUI

struct TypesPageView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var navigationState: AppNavigationState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings
    let appDatabase: AppDatabase

    /// A popover dropped from one type's row: naming its duplicate, or naming
    /// a new extension of it. One item, so a row carries a single popover.
    private enum RowPopover: Identifiable {
        case duplicate(FlashcardType)
        case addExtension(FlashcardType)

        var type: FlashcardType {
            switch self {
            case .duplicate(let type), .addExtension(let type): return type
            }
        }

        var id: String {
            switch self {
            case .duplicate(let type): return "duplicate-\(type.id)"
            case .addExtension(let type): return "extension-\(type.id)"
            }
        }
    }

    @State private var selectedType: FlashcardType?
    // Every type, each parent directly followed by its extensions.
    @State private var types: [FlashcardType] = []
    @State private var highlightedTypeID: Int64?
    @State private var searchText = ""
    @State private var errorMessage: String?
    @State private var typePendingDeletion: FlashcardType?
    @State private var extensionPendingDeletion: FlashcardType?

    @State private var isAddTypePopoverPresented = false
    @State private var newTypeName = ""
    @State private var addTypeError: String?
    @FocusState private var isNewTypeNameFocused: Bool
    @FocusState private var isSearchFocused: Bool

    @State private var rowPopover: RowPopover?
    @State private var rowPopoverName = ""
    @State private var rowPopoverError: String?
    @FocusState private var isRowPopoverNameFocused: Bool

    // Extensions are listed under their parent, not counted as types.
    private var titleText: String {
        let count = types.count(where: { !$0.isExtension })
        let noun = count == 1 ? "Type" : "Types"
        return "\(count) \(noun)"
    }

    // The rows shown: every type whose (canonical) name matches the search —
    // plus the parent of a matching extension, so the nesting stays readable.
    private var filteredTypes: [FlashcardType] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return types }
        let matching = types.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        let shownIDs = Set(matching.map(\.id)).union(matching.compactMap(\.parentTypeID))
        return types.filter { shownIDs.contains($0.id) }
    }

    // The keyboard-selected ("currently selected") type on the list page.
    private var highlightedType: FlashcardType? {
        filteredTypes.first { $0.id == highlightedTypeID }
    }

    private func parentName(of type: FlashcardType) -> String {
        types.first { $0.id == type.parentTypeID }?.name ?? "the parent type"
    }

    private func extensionCount(of type: FlashcardType) -> Int {
        types.count(where: { $0.parentTypeID == type.id })
    }

    // Moves the keyboard selection up (-1) or down (+1) through filteredTypes,
    // clamped at both ends (no wraparound).
    private func moveHighlight(by delta: Int) {
        guard !filteredTypes.isEmpty else { return }
        let current = filteredTypes.firstIndex { $0.id == highlightedTypeID } ?? 0
        let next = min(max(current + delta, 0), filteredTypes.count - 1)
        highlightedTypeID = filteredTypes[next].id
    }

    var body: some View {
        Group {
            if let selectedType {
                TypeDetailPageView(
                    type: selectedType,
                    appDatabase: appDatabase,
                    onBack: { self.selectedType = nil },
                    onOpenType: { typeID in
                        Task { await openType(typeID: typeID) }
                    }
                )
                // One page per type: going from an extension to its parent
                // (or back) must rebuild the page's state, not reuse it.
                .id(selectedType.id)
            } else {
                typesListPage
            }
        }
        .task(id: selectedType?.id) {
            guard selectedType == nil else { return }
            await loadTypes()
            if let typeID = navigationState.requestedTypeDetailID,
               let type = types.first(where: { $0.id == typeID }) {
                navigationState.requestedTypeDetailID = nil
                selectedType = type
            }
            // When the list page is shown (tab switch or back-from-detail):
            // select the first type and focus the search box. The focus set is
            // deferred: arriving from a tab whose own search field was focused,
            // that field's teardown lands after this task starts and swallows
            // an immediate focus set.
            if selectedType == nil {
                highlightedTypeID = filteredTypes.first?.id
                try? await Task.sleep(for: .milliseconds(50))
                isSearchFocused = true
            }
        }
        .onChange(of: searchText) { _, _ in
            // Keep the selection on the top match as filtering changes.
            highlightedTypeID = filteredTypes.first?.id
        }
        .onChange(of: navigationState.resetToHomeNonce) { _, _ in
            selectedType = nil
        }
        .onChange(of: navigationState.requestedTypeDetailID) { _, typeID in
            guard let typeID else { return }
            navigationState.requestedTypeDetailID = nil
            Task { await openType(typeID: typeID) }
        }
        .alert(
            "Are you sure you want to delete this type?",
            isPresented: Binding(
                get: { typePendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        typePendingDeletion = nil
                    }
                }
            ),
            presenting: typePendingDeletion
        ) { type in
            Button("Delete", role: .destructive) {
                Task {
                    await deleteType(type)
                }
            }
            Button("Cancel", role: .cancel) {
                typePendingDeletion = nil
            }
        } message: { type in
            let count = extensionCount(of: type)
            if count == 0 {
                Text("This action is irreversible. All instances of this type will be deleted.")
            } else {
                Text("This action is irreversible. All instances of this type will be deleted, along with its \(count) \(count == 1 ? "extension" : "extensions") and all of their instances.")
            }
        }
        .alert(
            "Delete the extension \(extensionPendingDeletion?.name ?? "")?",
            isPresented: Binding(
                get: { extensionPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        extensionPendingDeletion = nil
                    }
                }
            ),
            presenting: extensionPendingDeletion
        ) { type in
            if type.instanceCount > 0 {
                Button("Delete Extension and Instances", role: .destructive) {
                    Task { await deleteExtension(type, keepInstances: false) }
                }
                Button("Keep Instances as \(parentName(of: type))") {
                    Task { await deleteExtension(type, keepInstances: true) }
                }
            } else {
                Button("Delete", role: .destructive) {
                    Task { await deleteExtension(type, keepInstances: false) }
                }
            }
            Button("Cancel", role: .cancel) {
                extensionPendingDeletion = nil
            }
        } message: { type in
            if type.instanceCount > 0 {
                Text("This action is irreversible. The extension's own fields and query types are deleted with it. Its \(type.instanceCount) \(type.instanceCount == 1 ? "instance" : "instances") can be deleted too, or kept as plain \(parentName(of: type)) instances — kept instances still lose their values in the extension's fields and their progress on its query types.")
            } else {
                Text("This action is irreversible. The extension's own fields and query types are deleted with it.")
            }
        }
    }

    private var typesListPage: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Text(titleText)
                        .font(.largeTitle)
                        .fontWeight(.semibold)

                    HelpWindowButton(windowID: "types-help", tooltip: "Learn what types are")
                }

                HStack(spacing: 12) {
                    Button("Edit Global HTML") {
                        openWindow(id: "global-html-editor")
                    }
                    .buttonStyle(.bordered)

                    Button("Edit Global CSS") {
                        openWindow(id: "global-css-editor")
                    }
                    .buttonStyle(.bordered)

                    TextField("Search types (⌘F)", text: $searchText)
                        .solidFocusField(showsFocusStroke: false)
                        .focused($isSearchFocused)
                        .frame(maxWidth: .infinity)
                }

                Button("Add Type") {
                    newTypeName = ""
                    addTypeError = nil
                    isAddTypePopoverPresented = true
                }
                .buttonStyle(.borderedProminent)
                .popover(isPresented: $isAddTypePopoverPresented, arrowEdge: .bottom) {
                    addTypePopover
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                } else if filteredTypes.isEmpty && !types.isEmpty {
                    Text("No types match your search.")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(filteredTypes) { type in
                            TypeRowView(
                                type: type,
                                parentName: type.isExtension ? parentName(of: type) : nil,
                                isHighlighted: type.id == highlightedTypeID,
                                onOpen: {
                                    selectedType = type
                                },
                                onDelete: {
                                    if type.isExtension {
                                        extensionPendingDeletion = type
                                    } else {
                                        typePendingDeletion = type
                                    }
                                },
                                onAddExtension: type.canHaveExtensions ? { presentRowPopover(.addExtension(type)) } : nil
                            )
                            .contextMenu {
                                if type.canHaveExtensions {
                                    Button("Add Extension…") {
                                        presentRowPopover(.addExtension(type))
                                    }
                                }
                                if !type.isBuiltin && !type.isExtension {
                                    Button("Duplicate Type") {
                                        presentRowPopover(.duplicate(type))
                                    }
                                }
                            }
                            .popover(item: rowPopoverBinding(for: type), arrowEdge: .bottom) { popover in
                                rowPopoverContent(popover)
                            }
                            // An extension sits indented under its parent.
                            .padding(.leading, type.isExtension ? 36 : 0)
                            .id(type.id)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onChange(of: highlightedTypeID) { _, id in
            guard let id else { return }
            withAnimation { proxy.scrollTo(id, anchor: .center) }
        }
        .background {
            ShortcutActionsKeyHandler(shortcutSettings: shortcutSettings, action: .findInList) {
                isSearchFocused = true
            }
        }
        .background {
            ListKeyNavigationHandler(
                isEnabled: !isAddTypePopoverPresented
                    && typePendingDeletion == nil
                    && extensionPendingDeletion == nil
                    && rowPopover == nil,
                onMoveUp: { moveHighlight(by: -1) },
                onMoveDown: { moveHighlight(by: 1) },
                onOpen: {
                    if let type = highlightedType, type.isOpenableInDetail {
                        selectedType = type
                    }
                }
            )
        }
        }
    }

    private var addTypePopover: some View {
        NamePopoverContent(
            title: "Add Type",
            placeholder: "Type Name",
            commitTitle: "Create",
            name: $newTypeName,
            errorMessage: addTypeError,
            isNameFocused: $isNewTypeNameFocused,
            onCommit: { Task { await addType() } },
            onCancel: { isAddTypePopoverPresented = false }
        )
    }

    // A row sees the shared popover item only when it is that row's own.
    private func rowPopoverBinding(for type: FlashcardType) -> Binding<RowPopover?> {
        Binding(
            get: { rowPopover?.type.id == type.id ? rowPopover : nil },
            set: { newValue in
                if newValue == nil, rowPopover?.type.id == type.id {
                    rowPopover = nil
                }
            }
        )
    }

    private func presentRowPopover(_ popover: RowPopover) {
        rowPopoverName = ""
        rowPopoverError = nil
        rowPopover = popover
    }

    @ViewBuilder
    private func rowPopoverContent(_ popover: RowPopover) -> some View {
        switch popover {
        case .duplicate(let source):
            NamePopoverContent(
                title: "Duplicate \u{201C}\(source.name)\u{201D}",
                placeholder: "New Type Name",
                commitTitle: "Duplicate",
                name: $rowPopoverName,
                errorMessage: rowPopoverError,
                isNameFocused: $isRowPopoverNameFocused,
                onCommit: { Task { await duplicateType(source: source) } },
                onCancel: { rowPopover = nil }
            )
        case .addExtension(let parent):
            NamePopoverContent(
                title: "Add Extension of \u{201C}\(parent.name)\u{201D}",
                placeholder: "Extension Name",
                caption: "The extension is named \(parent.name).\(rowPopoverName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "name" : rowPopoverName.trimmingCharacters(in: .whitespacesAndNewlines)). It has all of \(parent.name)'s fields and query types, plus its own.",
                commitTitle: "Create",
                name: $rowPopoverName,
                errorMessage: rowPopoverError,
                isNameFocused: $isRowPopoverNameFocused,
                onCommit: { Task { await addExtension(parent: parent) } },
                onCancel: { rowPopover = nil }
            )
        }
    }

    /// Opens a type's detail page — from the Edit Type shortcut, or from one
    /// detail page to another (an extension's parent, a parent's extension).
    @MainActor
    private func openType(typeID: Int64) async {
        if let type = types.first(where: { $0.id == typeID }) {
            selectedType = type
            return
        }
        await loadTypes()
        if let type = types.first(where: { $0.id == typeID }) {
            selectedType = type
        }
    }

    @MainActor
    private func duplicateType(source: FlashcardType) async {
        let trimmedName = rowPopoverName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        do {
            let newType = try appDatabase.duplicateType(sourceTypeID: source.id, name: trimmedName)
            types = try appDatabase.fetchTypes()
            rowPopover = nil
            selectedType = newType
            errorMessage = nil
        } catch {
            rowPopoverError = (error as? DatabaseError)?.message ?? "Failed to duplicate type."
        }
    }

    @MainActor
    private func addExtension(parent: FlashcardType) async {
        let trimmedName = rowPopoverName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        do {
            let newType = try appDatabase.createTypeExtension(parentTypeID: parent.id, name: trimmedName)
            types = try appDatabase.fetchTypes()
            rowPopover = nil
            selectedType = newType
            errorMessage = nil
        } catch {
            rowPopoverError = (error as? DatabaseError)?.message ?? "Failed to add the extension."
        }
    }

    @MainActor
    private func loadTypes() async {
        do {
            types = try appDatabase.fetchTypes()
            errorMessage = nil
        } catch {
            errorMessage = "Failed to load types."
        }
    }

    @MainActor
    private func addType() async {
        let trimmedName = newTypeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        do {
            let newType = try appDatabase.createType(name: trimmedName)
            types = try appDatabase.fetchTypes()
            isAddTypePopoverPresented = false
            selectedType = newType
            errorMessage = nil
        } catch {
            addTypeError = (error as? DatabaseError)?.message ?? "Failed to add type."
        }
    }

    @MainActor
    private func deleteType(_ type: FlashcardType) async {
        do {
            try appDatabase.deleteType(typeID: type.id)
            types = try appDatabase.fetchTypes()
            typePendingDeletion = nil
            errorMessage = nil
        } catch {
            errorMessage = "Failed to delete type."
        }
    }

    @MainActor
    private func deleteExtension(_ type: FlashcardType, keepInstances: Bool) async {
        do {
            try appDatabase.deleteTypeExtension(typeID: type.id, keepInstances: keepInstances)
            types = try appDatabase.fetchTypes()
            extensionPendingDeletion = nil
            errorMessage = nil
            // Its instances changed type (or went away): let the open pages refetch.
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
        } catch {
            errorMessage = (error as? DatabaseError)?.message ?? "Failed to delete the extension."
        }
    }
}

/// The name-entry popover of the Types list: a headline, a name field, an
/// optional caption and in-place error, Cancel + a commit button.
private struct NamePopoverContent: View {
    let title: String
    let placeholder: String
    var caption: String? = nil
    let commitTitle: String
    @Binding var name: String
    let errorMessage: String?
    let isNameFocused: FocusState<Bool>.Binding
    let onCommit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            TextField(placeholder, text: $name)
                .solidFocusField()
                .focused(isNameFocused)
                .onSubmit(onCommit)

            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button(commitTitle, action: onCommit)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear {
            isNameFocused.wrappedValue = true
        }
    }
}

extension FlashcardType {
    var isMapType: Bool {
        isBuiltin && (name == POINTMAP_TYPE_NAME || name == BOUNDARYMAP_TYPE_NAME)
    }

    /// The built-in Person type itself, not an extension of it — the type
    /// that owns the built-in query HTML and the offices.
    var isBuiltinPerson: Bool {
        isPerson && !isExtension
    }

    /// Whether the type can be extended: any ordinary type and Person, but
    /// not the map types and not an extension (extensions don't nest).
    var canHaveExtensions: Bool {
        !isExtension && !isMapType
    }

    // SF Symbol + color indicating the type's kind. Shared by the Types tab and
    // the Instances tab sidebar.
    var kindIcon: (name: String, color: Color) {
        if isMapType {
            return ("map.fill", .yellow)
        } else if isPerson {
            return ("person.2.fill", .purple)
        } else {
            return ("doc.text.fill", .blue)
        }
    }

    /// Built-in types are not openable on the Types page — except Person,
    /// whose detail page is partially editable.
    var isOpenableInDetail: Bool {
        !isBuiltin || isPerson
    }
}

private struct TypeRowView: View {
    let type: FlashcardType
    /// The parent's name for an extension's row, nil for an ordinary type.
    let parentName: String?
    let isHighlighted: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void
    /// Nil for a type that can't be extended (a map type, an extension).
    let onAddExtension: (() -> Void)?

    @State private var isHovered = false

    private var instanceCountText: String {
        let noun = type.instanceCount == 1 ? "instance" : "instances"
        return "\(type.instanceCount) \(noun)"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if type.isExtension {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundStyle(.secondary)
                    .font(.body)
            }

            Image(systemName: type.kindIcon.name)
                .foregroundStyle(type.kindIcon.color)
                .font(type.isExtension ? .body : .title3)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // "Parent." dimmed, so the extension's own name stands out.
                    HStack(spacing: 0) {
                        if let parentName {
                            Text("\(parentName)\(String(TYPE_EXTENSION_NAME_SEPARATOR))")
                                .foregroundStyle(.secondary)
                        }
                        Text(type.ownName)
                            .foregroundStyle(.primary)
                    }
                    .font(type.isExtension ? .body : .title3)
                    .fontWeight(.medium)

                    if type.isBuiltin {
                        Text("(built-in)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if type.isExtension {
                        Text("(extension)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Text(instanceCountText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                DescriptionDisplay(type.description)
            }
        }
        .padding(type.isExtension ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .pointerStyle(isHovered && type.isOpenableInDetail ? .link : .default)
        .overlay {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(
                        isHighlighted ? Color.blue : Color.secondary.opacity(0.15),
                        lineWidth: isHighlighted ? 2 : 1
                    )

                if isHovered {
                    HStack(spacing: 2) {
                        if let onAddExtension {
                            HoverIconButton(systemName: "plus.square.on.square", action: onAddExtension)
                                .help("Add an extension of \(type.name)")
                        }

                        if !type.isBuiltin {
                            HoverIconButton(systemName: "trash", tint: .red, action: onDelete)
                        }

                        Text("ID: \(type.id)")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.leading, 6)

                        CopyIDButton(id: type.id)
                            .padding(.leading, 4)
                    }
                    .padding(type.isExtension ? 4 : 8)
                }
            }
        }
        .onTapGesture {
            guard type.isOpenableInDetail else { return }
            isHovered = false
            onOpen()
        }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                isHovered = true
            case .ended:
                isHovered = false
            }
        }
    }
}
