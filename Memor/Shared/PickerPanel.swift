//
//  PickerPanel.swift
//  Memor
//
//  A generic pick-one-item panel: a centered borderless panel (the Add Point
//  popup's presentation, for actions with no anchor view — e.g. context-menu
//  items) whose content mirrors the Person editor's picker popovers — a
//  keyboard-navigable search field over a list of rows, with unselectable rows
//  grayed out. Used by the PointMap move-points picker, the Instances tab's
//  office-query picker and the Search window's "Add to collection…" picker.
//  The interior (PickerListView) is also embeddable on its own in an anchored
//  popover — the Person editor's Offices picker. Either presentation can offer
//  a trailing "create what was typed" row (PickerPanelCreateRow): "Create
//  office …" in the Offices picker, "Create collection …" in the Search
//  window's.
//

import AppKit
import Combine
import SwiftUI

/// Tracks the picker popovers currently on screen (the Person editor's
/// relationship/succession pickers and the Offices picker) so the instance
/// editor's Escape handler can close the open popover instead of the whole
/// window. Needed because the editor's local key monitor sees Escape BEFORE
/// the popover's field editor can consume it whenever the key event targets
/// the editor window rather than the popover. Views register onAppear and
/// unregister onDisappear, keyed by a per-presentation token; realistically
/// one popover is open at a time, but the keyed order keeps an overlapping
/// close-A-while-B-opens sequence correct.
final class PickerPopoverEscapeRegistry {
    static let shared = PickerPopoverEscapeRegistry()

    private var cancelsByToken: [UUID: () -> Void] = [:]
    private var order: [UUID] = []

    func register(_ token: UUID, cancel: @escaping () -> Void) {
        if cancelsByToken[token] == nil {
            order.append(token)
        }
        cancelsByToken[token] = cancel
    }

    func unregister(_ token: UUID) {
        cancelsByToken[token] = nil
        order.removeAll { $0 == token }
    }

    /// Closes the most recently opened popover. Returns false when none is open.
    @discardableResult
    func closeTopmost() -> Bool {
        guard let token = order.last, let cancel = cancelsByToken[token] else { return false }
        cancel()
        return true
    }
}

struct PickerPanelItem: Identifiable, Hashable {
    let id: Int64
    let title: String
    /// Secondary label shown after the title, e.g. "(current)".
    var detail: String? = nil
    /// Unselectable rows render grayed out and are skipped by the arrow keys.
    var isSelectable: Bool = true
}

/// The optional trailing action row below the item list (after a divider),
/// e.g. the Offices picker's "Create office …" row. Arrow-key navigable like
/// the item rows; rendered as an accent-colored plus-circle label.
struct PickerPanelAccessoryRow {
    let title: String
    let action: () -> Void
}

/// A picker's "create what was typed" row — the standard accessory row, see
/// `PickerPanelState.offerCreateRow`.
struct PickerPanelCreateRow {
    /// The row's label for the typed (trimmed) text, e.g. "Create office “Consul”".
    let title: (String) -> String
    /// Creates the thing named by the typed text and does with it what picking
    /// an existing row does. Returns the reason when it can't be created — the
    /// picker then stays open with that in red under the list — or nil once
    /// it is done.
    let create: (String) -> String?
    /// The row sits ABOVE the list instead of below it and is offered for any
    /// typed text, even beside a row of exactly that title — for things that
    /// may share a name (two points called "Augusta"), where the listed rows
    /// are there to be reused and creating must stay a deliberate choice: it
    /// is the highlighted row only when nothing matches at all, and is
    /// otherwise reached with the Up arrow or a click. See
    /// `PickerPanelState.defaultHighlightID`.
    var isPinnedToTop = false
}

@MainActor
final class PickerPanelController: ObservableObject {
    private weak var panel: HyperlinkSearchPanel?
    private var popupState: PickerPanelState?

    /// Whether the picker panel is currently on screen.
    var isPresented: Bool { panel != nil }

    /// `createRow`, when given, is offered below the list — or above it, see
    /// `PickerPanelCreateRow.isPinnedToTop` — (see
    /// `PickerPanelState.offerCreateRow`); a successful create closes the
    /// panel, as choosing a row does. `itemsProvider`, when given, replaces
    /// the built-in title filter: it is asked for the rows on every change of
    /// the (trimmed) search text, so the caller decides what matches and in
    /// what order. `width` is the panel's content width.
    func present(
        from window: NSWindow?,
        title: String,
        placeholder: String,
        emptyText: String,
        items: [PickerPanelItem] = [],
        itemsProvider: ((String) -> [PickerPanelItem])? = nil,
        width: CGFloat = 300,
        createRow: PickerPanelCreateRow? = nil,
        onSelect: @escaping (PickerPanelItem) -> Void
    ) {
        guard let window else { return }
        close()

        let popupState = PickerPanelState(
            title: title,
            placeholder: placeholder,
            emptyText: emptyText,
            items: items,
            itemsProvider: itemsProvider,
            onSelect: { [weak self] item in
                onSelect(item)
                self?.close()
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
        if let createRow {
            popupState.offerCreateRow(PickerPanelCreateRow(
                title: createRow.title,
                create: { [weak self] name in
                    let failure = createRow.create(name)
                    if failure == nil {
                        self?.close()
                    }
                    return failure
                },
                isPinnedToTop: createRow.isPinnedToTop
            ))
        }
        self.popupState = popupState

        let panel = HyperlinkSearchPanel.makePopup(size: NSSize(width: width, height: 320), delegate: popupState)
        let hostingView = NSHostingView(rootView: PickerPanelView(state: popupState, width: width))
        panel.contentView = hostingView
        panel.setContentSize(hostingView.fittingSize)
        panel.showCentered(over: window)

        popupState.panel = panel
        self.panel = panel
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        popupState = nil
    }
}

@MainActor
final class PickerPanelState: NSObject, ObservableObject, NSWindowDelegate {
    /// Sentinel highlight id for the accessory row (item ids are rowids ≥ 1).
    static let accessoryRowID: Int64 = -1

    @Published var searchText = ""
    @Published var highlightedID: Int64?
    /// Shown in red under the list (e.g. a failed create-office attempt).
    @Published var errorMessage: String?

    let title: String
    let placeholder: String
    let emptyText: String
    let onSelect: (PickerPanelItem) -> Void
    let onClose: () -> Void

    /// Fixed item list, filtered in-memory by the search text…
    private let staticItems: [PickerPanelItem]
    /// …or a live provider re-queried on each search change (the Offices
    /// picker's DB search, whose LIMIT then applies to the matches rather
    /// than to the whole list).
    private let itemsProvider: ((String) -> [PickerPanelItem])?
    @Published private var providedItems: [PickerPanelItem] = []

    /// Builds the trailing accessory row for the current trimmed search text
    /// (nil = no row). Settable after init so the closure can reference the
    /// state (e.g. to surface an errorMessage).
    var accessoryRowProvider: ((String) -> PickerPanelAccessoryRow?)?

    /// The centered panel showing this state; nil in a popover, which sizes
    /// itself.
    weak var panel: NSPanel?

    init(
        title: String,
        placeholder: String,
        emptyText: String,
        items: [PickerPanelItem] = [],
        itemsProvider: ((String) -> [PickerPanelItem])? = nil,
        onSelect: @escaping (PickerPanelItem) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.title = title
        self.placeholder = placeholder
        self.emptyText = emptyText
        self.staticItems = items
        self.itemsProvider = itemsProvider
        self.onSelect = onSelect
        self.onClose = onClose
        super.init()
        if let itemsProvider {
            providedItems = itemsProvider("")
        }
        highlightedID = navigableIDs.first
    }

    var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var filteredItems: [PickerPanelItem] {
        if itemsProvider != nil { return providedItems }
        guard !trimmedSearchText.isEmpty else { return staticItems }
        return staticItems.filter { $0.title.localizedCaseInsensitiveContains(trimmedSearchText) }
    }

    var accessoryRow: PickerPanelAccessoryRow? {
        accessoryRowProvider?(trimmedSearchText)
    }

    /// Whether the accessory row is drawn above the list (a create row with
    /// `isPinnedToTop`) rather than below it.
    private(set) var isAccessoryRowPinnedToTop = false
    /// The highlight was last moved by the arrow keys, as opposed to placed
    /// by the picker. Only a pinned-to-top picker looks at it (see
    /// searchTextDidChange).
    private var isHighlightChosenByUser = false

    /// Rows the arrow keys traverse, in visual order — unselectable rows are
    /// skipped.
    var navigableIDs: [Int64] {
        var ids = filteredItems.filter(\.isSelectable).map(\.id)
        if accessoryRow != nil {
            if isAccessoryRowPinnedToTop {
                ids.insert(Self.accessoryRowID, at: 0)
            } else {
                ids.append(Self.accessoryRowID)
            }
        }
        return ids
    }

    /// The row the picker itself highlights: the first row that can be
    /// chosen, with the accessory row (below the list) as the fallback. A
    /// PINNED-TO-TOP create row is different: it is first in arrow order but
    /// must not be what Return lands on while anything matches, so it is the
    /// default only when the list is empty — and when rows match but none can
    /// be chosen (all already added), nothing is highlighted and Return does
    /// nothing.
    private var defaultHighlightID: Int64? {
        guard isAccessoryRowPinnedToTop else { return navigableIDs.first }
        if let firstChoosable = filteredItems.first(where: \.isSelectable) {
            return firstChoosable.id
        }
        return filteredItems.isEmpty && accessoryRow != nil ? Self.accessoryRowID : nil
    }

    /// Installs the standard "create what was typed" accessory row: offered
    /// while the trimmed search text is non-empty and no listed row has exactly
    /// that title (case-insensitively — the existing one is there to pick).
    /// Arrow-key navigable like every accessory row, and the highlighted row
    /// when nothing else matches, so typing a new name and pressing Return
    /// creates it. With `isPinnedToTop` the row sits above the list, is
    /// offered beside an exact match too, and is highlighted by default only
    /// when nothing matches at all.
    func offerCreateRow(_ createRow: PickerPanelCreateRow) {
        isAccessoryRowPinnedToTop = createRow.isPinnedToTop
        accessoryRowProvider = { [weak self] trimmed in
            guard !trimmed.isEmpty,
                  let self,
                  createRow.isPinnedToTop
                    || !self.filteredItems.contains(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame })
            else { return nil }
            return PickerPanelAccessoryRow(title: createRow.title(trimmed)) { [weak self] in
                // errorMessage only — the picker must stay open on a failed
                // create so the red error line shows.
                if let failure = createRow.create(trimmed) {
                    self?.errorMessage = failure
                }
            }
        }
    }

    /// Re-fits the borderless panel to the SwiftUI content after its height
    /// changes (the error line appearing or going), keeping the top edge
    /// pinned — as the Add Point popup does. Async because the change is
    /// reported during a SwiftUI view update. Nothing to do in a popover.
    func panelContentDidResize() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, let contentView = panel.contentView else { return }
            let fittingSize = contentView.fittingSize
            guard fittingSize.height > 0, abs(fittingSize.height - panel.frame.height) > 0.5 else { return }
            var frame = panel.frame
            frame.origin.y -= fittingSize.height - frame.size.height
            frame.size.height = fittingSize.height
            panel.setFrame(frame, display: true)
        }
    }

    func searchTextDidChange() {
        // An error is about the text that was typed (a refused create).
        if errorMessage != nil {
            errorMessage = nil
        }
        if let itemsProvider {
            providedItems = itemsProvider(trimmedSearchText)
        }
        let ids = navigableIDs
        if isAccessoryRowPinnedToTop {
            // The rows are re-ranked for every text (best match first), so a
            // highlight the picker placed follows the ranking; one the user
            // moved to stays while its row survives.
            if isHighlightChosenByUser, let highlightedID, ids.contains(highlightedID) {
                return
            }
            isHighlightChosenByUser = false
            highlightedID = defaultHighlightID
        } else if let highlightedID, ids.contains(highlightedID) {
            // Keep the user's position when the row survives the new search.
        } else {
            highlightedID = ids.first
        }
    }

    func moveHighlightDown() {
        let ids = navigableIDs
        guard !ids.isEmpty else { return }
        isHighlightChosenByUser = true
        if let highlightedID, let currentIndex = ids.firstIndex(of: highlightedID) {
            // Wrap to the top when moving down past the last row, mirroring
            // moveHighlightUp's wrap from the top to the bottom.
            let nextIndex = currentIndex + 1
            self.highlightedID = nextIndex < ids.count ? ids[nextIndex] : ids.first
        } else {
            highlightedID = ids.first
        }
    }

    func moveHighlightUp() {
        let ids = navigableIDs
        guard !ids.isEmpty else { return }
        isHighlightChosenByUser = true
        if let highlightedID,
           let currentIndex = ids.firstIndex(of: highlightedID),
           currentIndex > 0 {
            self.highlightedID = ids[currentIndex - 1]
        } else {
            highlightedID = ids.last
        }
    }

    func chooseHighlighted() {
        guard let highlightedID else { return }
        if highlightedID == Self.accessoryRowID {
            accessoryRow?.action()
            return
        }
        guard let item = filteredItems.first(where: { $0.id == highlightedID }),
              item.isSelectable else { return }
        onSelect(item)
    }

    func choose(_ item: PickerPanelItem) {
        guard item.isSelectable else { return }
        onSelect(item)
    }

    func close() {
        onClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard NSApp.isActive else { return }
            self?.close()
        }
    }
}

/// Per-instance identity (the AnyObject default ObjectIdentifier id) so a
/// fresh state can drive item-based popover presentation. Required explicitly:
/// NSObject subclasses don't satisfy Identifiable generic requirements on
/// their own.
extension PickerPanelState: Identifiable {}

/// The picker interior — search field, navigable list, optional accessory row
/// and error line. Embeddable in an anchored popover (the Offices picker) as
/// well as the centered panel chrome below.
struct PickerListView: View {
    @ObservedObject var state: PickerPanelState

    @State private var isSearchFieldFocused = false
    @State private var escapeToken = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PickerSearchField(
                placeholder: state.placeholder,
                text: $state.searchText,
                isFocused: $isSearchFieldFocused,
                onMoveDown: state.moveHighlightDown,
                onMoveUp: state.moveHighlightUp,
                onSubmit: state.chooseHighlighted,
                onCancel: state.close
            )
            .solidFocusFieldChrome(isFocused: isSearchFieldFocused)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if state.isAccessoryRowPinnedToTop, let accessory = state.accessoryRow {
                            accessoryRowView(accessory)
                            Divider()
                                .padding(.vertical, 4)
                        }

                        if state.filteredItems.isEmpty {
                            Text(state.emptyText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(state.filteredItems) { item in
                                itemRow(item)
                            }
                        }

                        if !state.isAccessoryRowPinnedToTop, let accessory = state.accessoryRow {
                            Divider()
                                .padding(.vertical, 4)
                            accessoryRowView(accessory)
                        }
                    }
                }
                .frame(height: 240)
                .onChange(of: state.highlightedID) { _, newID in
                    guard let newID else { return }
                    // Scroll the minimal amount to keep the highlighted row
                    // visible (anchor: nil), matching the Person pickers.
                    proxy.scrollTo(newID, anchor: nil)
                }
            }

            if let errorMessage = state.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onChange(of: state.searchText) { _, _ in state.searchTextDidChange() }
        .onAppear {
            PickerPopoverEscapeRegistry.shared.register(escapeToken, cancel: state.close)
        }
        .onDisappear {
            PickerPopoverEscapeRegistry.shared.unregister(escapeToken)
        }
    }

    @ViewBuilder
    private func itemRow(_ item: PickerPanelItem) -> some View {
        let isHighlighted = state.highlightedID == item.id
        Button {
            state.choose(item)
        } label: {
            HStack(spacing: 6) {
                Text(item.title)
                    .lineLimit(1)
                    // A long detail gives way before the title does.
                    .layoutPriority(1)
                if let detail = item.detail {
                    Text(detail)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(isHighlighted ? Color.white : Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(isHighlighted ? Color.accentColor.opacity(0.75) : Color.clear)
            .foregroundStyle(isHighlighted ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .disabled(!item.isSelectable)
        .opacity(item.isSelectable ? 1 : 0.4)
        .id(item.id)
    }

    @ViewBuilder
    private func accessoryRowView(_ accessory: PickerPanelAccessoryRow) -> some View {
        let isHighlighted = state.highlightedID == PickerPanelState.accessoryRowID
        Button(action: accessory.action) {
            Label(accessory.title, systemImage: "plus.circle")
                .foregroundStyle(isHighlighted ? Color.white : Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .background(isHighlighted ? Color.accentColor.opacity(0.75) : Color.clear)
        }
        .buttonStyle(.plain)
        .id(PickerPanelState.accessoryRowID)
    }
}

private struct PickerPanelView: View {
    @ObservedObject var state: PickerPanelState
    var width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.title)
                .font(.headline)
                .foregroundStyle(.primary)

            PickerListView(state: state)
        }
        .padding(12)
        .frame(width: width)
        .onChange(of: state.errorMessage) { _, _ in
            state.panelContentDidResize()
        }
        .popupPanelChrome(fill: .windowBackgroundColor)
    }
}
