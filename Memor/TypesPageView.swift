//
//  TypesPageView.swift
//  Memor
//
//  Created by Codex on 4/1/26.
//

import AppKit
import GRDB
import SwiftUI
import WebKit
import WebKit

struct TypesPageView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var navigationState: AppNavigationState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings
    let appDatabase: AppDatabase

    @State private var selectedType: FlashcardType?
    @State private var autoRenameTypeID: Int64?
    @State private var types: [FlashcardType] = []
    @State private var highlightedTypeID: Int64?
    @State private var searchText = ""
    @State private var errorMessage: String?
    @State private var typePendingDeletion: FlashcardType?

    @State private var isAddTypePopoverPresented = false
    @State private var newTypeName = ""
    @State private var addTypeError: String?
    @FocusState private var isNewTypeNameFocused: Bool
    @FocusState private var isSearchFocused: Bool

    @State private var duplicateSourceType: FlashcardType?
    @State private var duplicateTypeName = ""
    @State private var duplicateTypeError: String?
    @FocusState private var isDuplicateTypeNameFocused: Bool

    private var titleText: String {
        let count = types.count
        let noun = count == 1 ? "Type" : "Types"
        return "\(count) \(noun)"
    }

    private var filteredTypes: [FlashcardType] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return types }
        return types.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    // The keyboard-selected ("currently selected") type on the list page.
    private var highlightedType: FlashcardType? {
        filteredTypes.first { $0.id == highlightedTypeID }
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
                    shouldAutoPresentRenamePopover: autoRenameTypeID == selectedType.id,
                    onAutoRenamePopoverPresented: {
                        autoRenameTypeID = nil
                    },
                    onBack: { self.selectedType = nil }
                )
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
            if let type = types.first(where: { $0.id == typeID }) {
                selectedType = type
            } else {
                Task {
                    await loadTypes()
                    if let type = types.first(where: { $0.id == typeID }) {
                        selectedType = type
                    }
                }
            }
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
        } message: { _ in
            Text("This action is irreversible. All instances of this type will be deleted.")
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
                                isHighlighted: type.id == highlightedTypeID,
                                onOpen: {
                                    selectedType = type
                                },
                                onDelete: {
                                    typePendingDeletion = type
                                }
                            )
                            .contextMenu {
                                if !type.isBuiltin {
                                    Button("Duplicate Type") {
                                        duplicateTypeName = ""
                                        duplicateTypeError = nil
                                        duplicateSourceType = type
                                    }
                                }
                            }
                            .popover(item: duplicationBinding(for: type), arrowEdge: .bottom) { source in
                                duplicateTypePopover(source: source)
                            }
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
                isEnabled: !isAddTypePopoverPresented && typePendingDeletion == nil && duplicateSourceType == nil,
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Type")
                .font(.headline)

            TextField("Type Name", text: $newTypeName)
                .solidFocusField()
                .focused($isNewTypeNameFocused)
                .onSubmit {
                    Task { await addType() }
                }

            if let addTypeError {
                Text(addTypeError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    isAddTypePopoverPresented = false
                }
                Button("Create") {
                    Task { await addType() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newTypeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear {
            isNewTypeNameFocused = true
        }
    }

    // Item-based presentation (see PickerPanelState note in CLAUDE.md), scoped
    // per row: the shared duplicateSourceType maps to a non-nil item only on
    // the row the menu was opened from, so the popover anchors to that row.
    private func duplicationBinding(for type: FlashcardType) -> Binding<FlashcardType?> {
        Binding(
            get: { duplicateSourceType?.id == type.id ? duplicateSourceType : nil },
            set: { newValue in
                if newValue == nil && duplicateSourceType?.id == type.id {
                    duplicateSourceType = nil
                }
            }
        )
    }

    private func duplicateTypePopover(source: FlashcardType) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Duplicate \u{201C}\(source.name)\u{201D}")
                .font(.headline)

            TextField("New Type Name", text: $duplicateTypeName)
                .solidFocusField()
                .focused($isDuplicateTypeNameFocused)
                .onSubmit {
                    Task { await duplicateType(source: source) }
                }

            if let duplicateTypeError {
                Text(duplicateTypeError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    duplicateSourceType = nil
                }
                Button("Duplicate") {
                    Task { await duplicateType(source: source) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(duplicateTypeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear {
            isDuplicateTypeNameFocused = true
        }
    }

    @MainActor
    private func duplicateType(source: FlashcardType) async {
        let trimmedName = duplicateTypeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        do {
            let newType = try appDatabase.duplicateType(sourceTypeID: source.id, name: trimmedName)
            types = try appDatabase.fetchTypes()
            duplicateSourceType = nil
            selectedType = newType
            errorMessage = nil
        } catch {
            duplicateTypeError = (error as? DatabaseError)?.message ?? "Failed to duplicate type."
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
}

extension FlashcardType {
    var isMapType: Bool {
        isBuiltin && (name == POINTMAP_TYPE_NAME || name == BOUNDARYMAP_TYPE_NAME)
    }

    var isPerson: Bool {
        isBuiltin && name == PERSON_TYPE_NAME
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
    let isHighlighted: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var isDeleteButtonHovered = false
    @State private var isIDCopyButtonHovered = false

    private var instanceCountText: String {
        let noun = type.instanceCount == 1 ? "instance" : "instances"
        return "\(type.instanceCount) \(noun)"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: type.kindIcon.name)
                .foregroundStyle(type.kindIcon.color)
                .font(.title3)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(type.name)
                        .font(.title3)
                        .fontWeight(.medium)
                        .foregroundStyle(.primary)

                    if type.isBuiltin {
                        Text("(built-in)")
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
        .padding(16)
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
                        if !type.isBuiltin {
                            Button(action: onDelete) {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                                    .padding(8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(isDeleteButtonHovered ? Color.red.opacity(0.14) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                isDeleteButtonHovered = hovering
                            }
                        }

                        Text("ID: \(type.id)")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.leading, 6)

                        Button {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(String(type.id), forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(isIDCopyButtonHovered ? Color.secondary.opacity(0.18) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Copy ID")
                        .padding(.leading, 4)
                        .onHover { hovering in
                            isIDCopyButtonHovered = hovering
                        }
                    }
                    .padding(8)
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
                isDeleteButtonHovered = false
                isIDCopyButtonHovered = false
            }
        }
    }
}

