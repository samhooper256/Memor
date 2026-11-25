//
//  ManageOfficesWindowView.swift
//  Memor
//
//  Standalone window for managing the offices Person instances can hold
//  ("Edit Offices" on the Person type detail page): searchable list with
//  per-office holder counts, add/delete (confirmation spells out the cascade
//  when the office has holders), rename in place (double-click a row, or
//  right-click → Rename: the name becomes a text field in the row), and a
//  debounced per-office Description editor. Refreshes live on
//  memorDidChangeDatabase so offices created from the instance editor's
//  picker (or MCP) appear immediately.
//

import AppKit
import Combine
import Foundation
import GRDB
import SwiftUI

@MainActor
final class ManageOfficesWindowState: ObservableObject {
    @Published var requestNonce = UUID()

    func requestOpen() {
        requestNonce = UUID()
    }
}

/// One rename in place: the office whose row shows the text field, the text
/// in it, and the message under it when a commit was refused. `id` tells a
/// late callback from an earlier rename's text field apart from this one.
private struct OfficeRename {
    let id = UUID()
    let officeID: Int64
    var text: String
    var errorMessage: String?
}

struct ManageOfficesWindowView: View {
    let appDatabase: AppDatabase
    @EnvironmentObject private var windowState: ManageOfficesWindowState

    @State private var offices: [OfficeSummary] = []
    @State private var searchText = ""
    @State private var selectedOfficeID: Int64?

    @State private var isAddPresented = false
    @State private var newOfficeName = ""
    @State private var addErrorMessage: String?
    @State private var activeRename: OfficeRename?
    // The rename field is the instance editor's text view, which reports to a
    // focus controller; this window has just the one field.
    @StateObject private var renameFocusController = AddInstanceFieldFocusController()
    // ⌘K in the rename field: the instance editor's hyperlink popup.
    @StateObject private var hyperlinkSearchController = HyperlinkSearchController()
    /// This view's NSWindow (from the HostWindowReader in the background), to
    /// tell its closing apart from any other window's.
    @State private var hostWindow: NSWindow?
    @State private var deleteTarget: OfficeSummary?
    @State private var isDeleteConfirmationPresented = false

    @State private var descriptionDraft = ""
    @State private var descriptionSaveTask: Task<Void, Never>?
    // The not-yet-written edit captured by the debounce, so a selection
    // change (or window close) can FLUSH it instead of discarding it.
    @State private var pendingDescriptionSave: (officeID: Int64, description: String)?

    @State private var errorMessage: String?

    private var filteredOffices: [OfficeSummary] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return offices }
        // By what the rows show: a link's markup is not part of the name.
        return offices.filter { $0.displayName.localizedCaseInsensitiveContains(trimmed) }
    }

    private var selectedOffice: OfficeSummary? {
        offices.first { $0.id == selectedOfficeID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar

            Divider()

            officeList

            if selectedOffice != nil {
                Divider()
                descriptionPanel
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .navigationTitle("Manage Offices")
        .onAppear { reload() }
        .onChange(of: windowState.requestNonce) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .memorDidChangeDatabase)) { _ in
            reload()
        }
        .onChange(of: selectedOfficeID) { _, _ in
            // Commit (never discard) the previous office's in-flight edit.
            flushPendingDescriptionSave()
            syncDescriptionDraftFromSelection()
        }
        .onChange(of: descriptionDraft) { _, _ in
            // Programmatic loads set the draft to the stored value, so this
            // schedules only for genuine edits (a flag can't gate onChange —
            // it runs after the transaction commits).
            guard let office = selectedOffice, descriptionDraft != office.description else { return }
            scheduleDescriptionSave()
        }
        .onDisappear {
            // A floating panel outlives the window's content unless closed.
            hyperlinkSearchController.close()
            finishRename()
            flushPendingDescriptionSave()
        }
        .background {
            HostWindowReader(onWindow: { hostWindow = $0 })
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            // Closing the window leaves the rename field like any other way
            // out of it: the name is saved. Needed beside onDisappear — a
            // Window scene's content stays mounted while its window is
            // closed, and the row would come back still in rename.
            guard let closingWindow = notification.object as? NSWindow,
                  closingWindow === hostWindow else { return }
            hyperlinkSearchController.close()
            finishRename()
        }
        .closesWindowOnEscape()
        .alert(
            "Delete office \u{201C}\(deleteTarget?.displayName ?? "")\u{201D}?",
            isPresented: $isDeleteConfirmationPresented
        ) {
            Button("Delete", role: .destructive) {
                commitDelete()
            }
            Button("Cancel", role: .cancel) {
                deleteTarget = nil
            }
        } message: {
            let count = deleteTarget?.holderCount ?? 0
            Text("\(count) \(count == 1 ? "person currently holds" : "people currently hold") this office. Deleting it removes those holdings, their succession links, and any enabled office queries. This cannot be undone.")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button {
                finishRename()
                newOfficeName = ""
                addErrorMessage = nil
                isAddPresented = true
            } label: {
                Label("Add office…", systemImage: "plus")
            }
            .popover(isPresented: $isAddPresented, arrowEdge: .bottom) {
                addOfficePopover
            }

            Button(role: .destructive) {
                beginDelete()
            } label: {
                Label("Delete office", systemImage: "trash")
            }
            .disabled(selectedOffice == nil)

            Spacer()

            TextField("Search offices", text: $searchText)
                .font(.system(.body, design: .monospaced))
                .solidFocusField()
                .frame(maxWidth: 240)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var addOfficePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Office")
                .font(.headline)

            TextField("Office Name", text: $newOfficeName)
                .solidFocusField()
                .frame(width: 240)
                .onSubmit { commitAdd() }

            if let addErrorMessage {
                Text(addErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { isAddPresented = false }
                Button("Add") { commitAdd() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newOfficeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    // MARK: List

    private var officeList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if filteredOffices.isEmpty {
                    Text(offices.isEmpty ? "No offices yet." : "No offices match.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(12)
                } else {
                    ForEach(filteredOffices) { office in
                        officeRow(office)
                        Divider()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func officeRow(_ office: OfficeSummary) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let rename = activeRename, rename.officeID == office.id {
                    OfficeRenameField(
                        text: renameText(for: rename.id),
                        focusController: renameFocusController,
                        onCommit: { finishRename(keepsEditingOnError: true) },
                        onCancel: { activeRename = nil },
                        onLoseFocus: { renameFieldDidLoseFocus(rename.id) },
                        onRequestHyperlink: { textView in
                            hyperlinkSearchController.present(appDatabase: appDatabase, from: textView)
                        }
                    )
                    if let message = rename.errorMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } else {
                    // Partially rendered like an instance row: a link shows
                    // as its text, bold and italic as themselves. The stored
                    // HTML is what the rename field edits.
                    Text(formatFieldDisplayValue(office.name))
                        .lineLimit(1)
                }
                DescriptionDisplay(office.description)
            }

            Spacer(minLength: 8)

            Text("\(office.holderCount)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .help("Person instances holding this office")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(selectedOfficeID == office.id ? Color.accentColor.opacity(0.18) : Color.clear)
        .background {
            // Double-click renames. While this row IS being renamed the
            // double-click belongs to its text field (it selects a word).
            RowDoubleClickCatcher {
                guard activeRename?.officeID != office.id else { return false }
                beginRename(office)
                return true
            }
        }
        .onTapGesture {
            // A click on another row ends the rename (saving it), as clicking
            // into the search box does. Selecting the row being renamed is
            // no reason to end it.
            if activeRename?.officeID != office.id {
                finishRename()
            }
            selectedOfficeID = office.id
        }
        .contextMenu {
            Button("Rename") {
                beginRename(office)
            }
        }
    }

    // MARK: Rename in place

    /// The rename field's text, tied to the rename it was made for: a field
    /// SwiftUI has not yet taken down can't write into a later rename.
    private func renameText(for renameID: UUID) -> Binding<String> {
        Binding(
            get: { activeRename?.id == renameID ? activeRename?.text ?? "" : "" },
            set: { newValue in
                guard activeRename?.id == renameID, activeRename?.text != newValue else { return }
                activeRename?.text = newValue
                activeRename?.errorMessage = nil
            }
        )
    }

    /// Puts the office's row into rename: its name becomes the text field
    /// (which takes focus with the name selected). A rename in another row
    /// ends first.
    private func beginRename(_ office: OfficeSummary) {
        guard activeRename?.officeID != office.id else { return }
        finishRename()
        selectedOfficeID = office.id
        activeRename = OfficeRename(officeID: office.id, text: office.name)
    }

    /// Ends the rename in progress, saving the name. A blank or unchanged
    /// name just ends it. A name the database refuses (a duplicate) keeps the
    /// field open with the reason under it when `keepsEditingOnError` —
    /// Return, where the caret is still in the field; anywhere else the user
    /// has moved on, so the rename is dropped and the reason goes to the
    /// window's error line.
    private func finishRename(keepsEditingOnError: Bool = false) {
        guard let rename = activeRename else { return }
        let name = Self.singleLineName(rename.text)
        guard !name.isEmpty,
              let office = offices.first(where: { $0.id == rename.officeID }),
              name != office.name
        else {
            activeRename = nil
            return
        }
        do {
            try appDatabase.renameOffice(officeID: rename.officeID, name: name)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            activeRename = nil
            reload()
        } catch {
            // Duplicate-name messages come from validatedOfficeName.
            let message = (error as? DatabaseError)?.message ?? "Failed to rename office."
            if keepsEditingOnError {
                activeRename?.errorMessage = message
            } else {
                activeRename = nil
                errorMessage = message
            }
        }
    }

    /// The rename field gave up keyboard focus — a click into the search box
    /// or the description — which saves, like Return. Deferred a turn: the
    /// field also resigns while SwiftUI takes it down, by which time its
    /// rename has ended and there is nothing to do.
    private func renameFieldDidLoseFocus(_ renameID: UUID) {
        DispatchQueue.main.async {
            guard activeRename?.id == renameID else { return }
            finishRename()
        }
    }

    /// A typed name as one line: Return never reaches the field's text, but a
    /// paste can carry line breaks, which become spaces.
    private static func singleLineName(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: Description

    private var descriptionPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Description — \(selectedOffice?.displayName ?? "")")
                .font(.subheadline)
                .fontWeight(.medium)

            DescriptionEditor(text: $descriptionDraft)
                .frame(height: 96)
        }
        .padding(12)
    }

    private func syncDescriptionDraftFromSelection() {
        descriptionDraft = selectedOffice?.description ?? ""
    }

    private func scheduleDescriptionSave() {
        guard let officeID = selectedOfficeID else { return }
        pendingDescriptionSave = (officeID, descriptionDraft)
        descriptionSaveTask?.cancel()
        descriptionSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            flushPendingDescriptionSave()
        }
    }

    /// Writes the captured in-flight edit immediately (debounce expiry,
    /// selection change, window close). No reload (it would clobber typing)
    /// and no change notification (matches other description autosaves) —
    /// the in-memory row is patched in place instead.
    private func flushPendingDescriptionSave() {
        descriptionSaveTask?.cancel()
        descriptionSaveTask = nil
        guard let pending = pendingDescriptionSave else { return }
        pendingDescriptionSave = nil
        do {
            try appDatabase.setOfficeDescription(officeID: pending.officeID, description: pending.description)
            if let index = offices.firstIndex(where: { $0.id == pending.officeID }) {
                offices[index] = OfficeSummary(
                    id: offices[index].id,
                    name: offices[index].name,
                    description: pending.description,
                    holderCount: offices[index].holderCount
                )
            }
            errorMessage = nil
        } catch {
            errorMessage = "Failed to save the description."
        }
    }

    // MARK: Actions

    private func commitAdd() {
        let trimmed = newOfficeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let officeID = try appDatabase.createOffice(name: trimmed)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            isAddPresented = false
            reload()
            selectedOfficeID = officeID
            syncDescriptionDraftFromSelection()
        } catch {
            addErrorMessage = (error as? DatabaseError)?.message ?? "Failed to add office."
        }
    }

    private func beginDelete() {
        guard let selectedID = selectedOfficeID else { return }
        // A rename of the office being deleted is moot; one in another row
        // (it stays selected only until a click elsewhere) is saved.
        if activeRename?.officeID == selectedID {
            activeRename = nil
        } else {
            finishRename()
        }
        // Re-fetch the live holder count: the cached row can be stale (UI
        // instance-editor saves don't post memorDidChangeDatabase), and a
        // stale 0 would skip the cascade confirmation entirely.
        guard let office = try? appDatabase.fetchOffice(officeID: selectedID) else {
            reload()
            return
        }
        deleteTarget = office
        if office.holderCount == 0 {
            // No holders → nothing cascades that the user could care about.
            commitDelete()
        } else {
            isDeleteConfirmationPresented = true
        }
    }

    private func commitDelete() {
        guard let target = deleteTarget else { return }
        deleteTarget = nil
        do {
            try appDatabase.deleteOffice(officeID: target.id)
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            if selectedOfficeID == target.id {
                selectedOfficeID = nil
            }
            reload()
            errorMessage = nil
        } catch {
            errorMessage = "Failed to delete office."
        }
    }

    private func reload() {
        // Don't clobber in-flight description typing: flush is debounced; the
        // draft re-syncs only when the selection id changes or disappears.
        do {
            offices = try appDatabase.fetchOffices()
            if let selectedOfficeID, !offices.contains(where: { $0.id == selectedOfficeID }) {
                self.selectedOfficeID = nil
            }
            // The office being renamed was deleted elsewhere (MCP).
            if let rename = activeRename, !offices.contains(where: { $0.id == rename.officeID }) {
                activeRename = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = "Failed to load offices."
        }
    }
}

/// The text field a row's name turns into while it is renamed: the instance
/// editor's own text view — monospaced, HTML tags and entities highlighted,
/// ⌘K wrapping the selection in a link to an instance or query — kept to one
/// line that grows only when a long name wraps. It takes focus with the name
/// selected as it appears; Return or Tab saves, Escape cancels.
private struct OfficeRenameField: View {
    /// One line of the monospaced editor font + the text view's 4pt insets.
    private static let minimumHeight: CGFloat = 24
    /// The focus controller's key for this field — the window's only one.
    private static let fieldID: Int64 = 1

    @Binding var text: String
    let focusController: AddInstanceFieldFocusController
    let onCommit: () -> Void
    let onCancel: () -> Void
    let onLoseFocus: () -> Void
    let onRequestHyperlink: (InstanceTextView.CommandAwareTextView) -> Void

    @State private var editorHeight: CGFloat = minimumHeight
    // @FocusState can't observe an NSTextView, so the chrome's focus stroke is
    // driven by the text view's own first-responder callback.
    @State private var isFocused = false

    var body: some View {
        InstanceTextView(
            text: $text,
            focusController: focusController,
            fieldID: Self.fieldID,
            onSubmit: onCommit,
            onRequestHyperlink: onRequestHyperlink,
            onContentHeightChange: { contentHeight in
                editorHeight = max(Self.minimumHeight, contentHeight)
            },
            onMoveToNextField: onCommit,
            onMoveToPreviousField: onCommit,
            onFocusChange: { focused in
                isFocused = focused
                if !focused {
                    onLoseFocus()
                }
            },
            onReturn: onCommit,
            onCancel: onCancel,
            focusesOnAppear: true
        )
        .frame(maxWidth: .infinity, minHeight: editorHeight, maxHeight: editorHeight)
        .solidFocusFieldChrome(isFocused: isFocused)
    }
}
