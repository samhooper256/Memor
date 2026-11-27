//
//  PointMapInstanceEditor.swift
//  Memor
//
//  PointMap-specific models, the Add/Edit Point popup, the map right-click
//  menu and double-click catcher, and the entry row used by the instance
//  editor.
//

import AppKit
import Combine
import SwiftUI

/// One point of the PointMap being edited. Every entry is an existing library
/// point from the moment it is in the list (a new point is created in the
/// library when its form is submitted), so the library point's id is the
/// entry's identity — a PointMap shows a point at most once — and the type of
/// the Points list's selection.
struct PointMapEntryDraft: Identifiable, Hashable {
    let pointID: Int64
    /// This PointMap's saved attachment of the point; nil until the PointMap
    /// is saved with the point in it.
    var attachmentID: Int64?
    /// Display copy of the point, kept in step with the library. Point edits
    /// are written when they are made, so this is never part of what the
    /// PointMap's save writes (and never an unsaved change).
    var point: PointProperties
    /// This PointMap's query settings for the point — draft state, written
    /// by the PointMap's save.
    var settings = PointQuerySettings()
    /// The saved queries' intervals; nil without a saved attachment.
    var forwardInterval: Int64?
    var reverseInterval: Int64?

    var id: Int64 { pointID }
}

/// One PointMap's query settings for a point: which directions are enabled
/// and their priorities. Per (PointMap, point) — never shared.
struct PointQuerySettings: Hashable {
    var forwardEnabled = true
    var reverseEnabled = false
    var forwardPriority = QUERY_PRIORITY_DEFAULT
    var reversePriority = QUERY_PRIORITY_DEFAULT
}

extension PointQuerySettings {
    /// A saved attachment's settings, as the instance fetch reports them.
    init(_ attached: PointMapPoint) {
        self.init(
            forwardEnabled: attached.forwardEnabled,
            reverseEnabled: attached.reverseEnabled,
            forwardPriority: attached.forwardPriority,
            reversePriority: attached.reversePriority
        )
    }
}

/// The PointMap draft's point state, brought back in step with the database
/// after a change made somewhere else — Manage Points, an MCP tool, Study, a
/// save in another window — without touching what was changed in the editor.
/// Points are shared and written as they are edited, so the draft's copies of
/// them are display copies to refresh; and an open Edit window's own
/// attachments can change under it too. Pure (no database, no view state), so
/// it can be checked on its own: the editor feeds it what it read and takes
/// the three values back (`InstanceEditorWindowView.syncPointMapEntriesWithLibrary`).
struct PointMapDraftSync {
    /// The draft's list (`InstanceEditorDraft.pointMapEntries`).
    var entries: [PointMapEntryDraft]
    /// Saved points removed in this session (`pointMapRemovedEntries`).
    var removedEntries: [Int64: PointMapEntryDraft]
    /// The unsaved-changes baseline's points (`InstanceEditorSaveState.PointMap.points`);
    /// nil in Add mode, which has no baseline.
    var baselinePoints: [Int64: PointQuerySettings]?
    /// How many LISTED points turned out to be deleted from the library.
    private(set) var deletedListedCount = 0

    init(
        entries: [PointMapEntryDraft],
        removedEntries: [Int64: PointMapEntryDraft],
        baselinePoints: [Int64: PointQuerySettings]?
    ) {
        self.entries = entries
        self.removedEntries = removedEntries
        self.baselinePoints = baselinePoints
    }

    /// The points to read from the library for `apply`: everything the draft
    /// mentions plus everything the instance has saved.
    func pointIDsToFetch(savedAttachments: [PointMapPoint]?) -> Set<Int64> {
        Set(entries.map(\.pointID))
            .union(removedEntries.keys)
            .union(savedAttachments?.map(\.pointID) ?? [])
    }

    /// - `library`: the points of `pointIDsToFetch` that still exist.
    /// - `savedAttachments`: the instance's attachments as stored now; nil in
    ///   Add mode (there is no instance yet).
    ///
    /// What it does:
    /// - A point that no longer exists leaves the list, the removed-points
    ///   stash and the baseline: it is not an unsaved change, and a save
    ///   can't bring it back.
    /// - Every other point's display copy is replaced by the library's.
    /// - With `savedAttachments`: an attachment added elsewhere joins the
    ///   list AND the baseline; one removed elsewhere leaves both; one that
    ///   stays gets its current intervals, and its stored query settings
    ///   become the baseline — and the draft's as well, unless they were
    ///   changed in the editor (then the user's stand, as unsaved changes).
    mutating func apply(library: [Int64: LibraryPoint], savedAttachments: [PointMapPoint]?) {
        // Points deleted from the library.
        let draftedIDs = Set(entries.map(\.pointID)).union(removedEntries.keys)
        let goneIDs = draftedIDs.filter { library[$0] == nil }
        deletedListedCount = entries.filter { goneIDs.contains($0.pointID) }.count
        entries.removeAll { goneIDs.contains($0.pointID) }
        for pointID in goneIDs {
            removedEntries.removeValue(forKey: pointID)
            baselinePoints?.removeValue(forKey: pointID)
        }

        // Display copies.
        for index in entries.indices {
            if let point = library[entries[index].pointID] {
                entries[index].point = point.properties
            }
        }
        for pointID in Array(removedEntries.keys) {
            if let point = library[pointID] {
                removedEntries[pointID]?.point = point.properties
            }
        }

        guard let savedAttachments else { return }
        let savedByPointID = Dictionary(
            savedAttachments.map { ($0.pointID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var kept: [PointMapEntryDraft] = []
        kept.reserveCapacity(entries.count)
        for var entry in entries {
            if let attached = savedByPointID[entry.pointID] {
                let stored = PointQuerySettings(attached)
                // Unedited in the editor = still what was loaded: follow the store.
                if entry.attachmentID != nil, baselinePoints?[entry.pointID] == entry.settings {
                    entry.settings = stored
                }
                entry.attachmentID = attached.id
                entry.forwardInterval = attached.forwardInterval
                entry.reverseInterval = attached.reverseInterval
                baselinePoints?[entry.pointID] = stored
                kept.append(entry)
            } else if entry.attachmentID != nil {
                // Detached (or moved away) elsewhere: gone from this PointMap.
                baselinePoints?.removeValue(forKey: entry.pointID)
            } else {
                // Added in the editor and not saved yet.
                kept.append(entry)
            }
        }
        entries = kept

        // Points removed in the editor: one that is detached already needs no
        // detaching; one still attached stays an unsaved removal.
        for pointID in Array(removedEntries.keys) {
            if let attached = savedByPointID[pointID] {
                baselinePoints?[pointID] = PointQuerySettings(attached)
            } else {
                removedEntries.removeValue(forKey: pointID)
                baselinePoints?.removeValue(forKey: pointID)
            }
        }

        // Points attached elsewhere.
        let knownIDs = Set(entries.map(\.pointID)).union(removedEntries.keys)
        for attached in savedAttachments where !knownIDs.contains(attached.pointID) {
            guard let point = library[attached.pointID] else { continue }
            let stored = PointQuerySettings(attached)
            entries.append(PointMapEntryDraft(
                pointID: attached.pointID,
                attachmentID: attached.id,
                point: point.properties,
                settings: stored,
                forwardInterval: attached.forwardInterval,
                reverseInterval: attached.reverseInterval
            ))
            baselinePoints?[attached.pointID] = stored
        }
    }
}

/// What the point form opens with.
struct PointFormRequest {
    var title: String
    /// The submit button's verb ("Submit", "Save"); the form adds "(⌘↩)".
    var submitTitle: String
    var name = ""
    var hint = ""
    /// Text, not numbers: a new point starts with both blank.
    var latitude = ""
    var longitude = ""
    var description = ""
    var source = ""
    /// This PointMap's settings for the point. nil = the form is for the
    /// point alone and shows no query section.
    var querySettings: PointQuerySettings?
    /// The saved queries' intervals, each shown with a Reset Due Date button;
    /// nil while the PointMap hasn't saved the point.
    var forwardInterval: Int64?
    var reverseInterval: Int64?
    var onResetForward: (() -> Void)?
    var onResetReverse: (() -> Void)?
    /// Titles of the OTHER PointMaps showing this point: an edit to the point
    /// reaches them too, and the form says so.
    var alsoInPointMaps: [String] = []
}

/// What the point form hands back: the validated point, and the query
/// settings when the request carried any.
struct PointFormResult {
    var properties: PointProperties
    var querySettings: PointQuerySettings?
}

enum PointMapSortMode: Hashable, CaseIterable {
    case creation
    case alphabetical

    var displayName: String {
        switch self {
        case .creation: return "Creation order"
        case .alphabetical: return "A–Z"
        }
    }
}

@MainActor
final class AddPointPopupController: ObservableObject {
    private weak var panel: HyperlinkSearchPanel?
    private var popupState: AddPointPopupState?

    /// Whether the "Add Point" popup panel is currently on screen.
    var isPresented: Bool { panel != nil }

    /// Shows the point form. `onSubmit` gets the validated result and returns
    /// nil once it has dealt with it — the form then closes — or the reason it
    /// couldn't, which the form shows in red and stays open for.
    func present(
        from window: NSWindow?,
        request: PointFormRequest,
        onSubmit: @escaping (PointFormResult) -> String?
    ) {
        guard let window else { return }
        close()

        let popupState = AddPointPopupState(
            request: request,
            onSubmit: { [weak self] result in
                let failure = onSubmit(result)
                if failure == nil {
                    self?.close()
                }
                return failure
            },
            onClose: { [weak self] state in
                // Only the current popup may close the controller's panel: a
                // replaced popup's deferred resign-key callback must not take
                // its replacement down.
                guard let self, state === self.popupState else { return }
                self.close()
            }
        )
        self.popupState = popupState

        let panel = HyperlinkSearchPanel.makePopup(size: NSSize(width: 340, height: 150), delegate: popupState)
        let hostingView = NSHostingView(rootView: AddPointPopupView(state: popupState))
        panel.contentView = hostingView
        panel.setContentSize(hostingView.fittingSize)
        panel.showCentered(over: window)

        popupState.panel = panel
        self.panel = panel

        // Focus the Name editor once the hosting view has settled in the panel.
        DispatchQueue.main.async { [weak popupState] in
            popupState?.richFieldFocusController.focusField(AddPointPopupState.nameFieldID)
        }
    }

    func close() {
        // Detach the delegate before ordering out: the panel resigns key as it
        // goes, and the old state's windowDidResignKey would otherwise close
        // whichever panel is current by the time its deferred block runs.
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        popupState = nil
    }
}

@MainActor
final class AddPointPopupState: NSObject, ObservableObject, NSWindowDelegate {
    // The rich fields (Name, Description, Source) are shared InstanceTextViews,
    // which route focus and ⌘B/⌘I selection-wrapping through an
    // AddInstanceFieldFocusController; the popup owns a private one, with a
    // synthetic field id for each.
    static let nameFieldID: Int64 = 1
    static let descriptionFieldID: Int64 = 2
    static let sourceFieldID: Int64 = 3
    let richFieldFocusController = AddInstanceFieldFocusController()

    @Published var name: String
    @Published var hint: String
    @Published var latitude: String
    @Published var longitude: String
    // "point…": an NSObject already has a `description`.
    @Published var pointDescription: String
    @Published var pointSource: String
    @Published var forwardEnabled: Bool
    @Published var reverseEnabled: Bool
    // nil means "no stored interval" (a point this PointMap hasn't saved yet)
    // — the interval and reset button are hidden in that case.
    @Published var forwardInterval: Int64?
    @Published var reverseInterval: Int64?
    @Published var forwardPriority: Int
    @Published var reversePriority: Int
    @Published var errorMessage: String?

    let request: PointFormRequest
    let onSubmit: (PointFormResult) -> String?
    /// Passed the state itself so the controller can ignore a stale popup.
    let onClose: (AddPointPopupState) -> Void

    weak var panel: NSPanel?

    /// Whether the form edits this PointMap's query settings for the point
    /// (Forward / Reverse, priorities, due dates) as well as the point.
    var showsQuerySettings: Bool { request.querySettings != nil }

    init(
        request: PointFormRequest,
        onSubmit: @escaping (PointFormResult) -> String?,
        onClose: @escaping (AddPointPopupState) -> Void
    ) {
        let settings = request.querySettings ?? PointQuerySettings()
        self.request = request
        self.name = request.name
        self.hint = request.hint
        self.latitude = request.latitude
        self.longitude = request.longitude
        self.pointDescription = request.description
        self.pointSource = request.source
        self.forwardEnabled = settings.forwardEnabled
        self.reverseEnabled = settings.reverseEnabled
        self.forwardInterval = request.forwardInterval
        self.reverseInterval = request.reverseInterval
        self.forwardPriority = settings.forwardPriority
        self.reversePriority = settings.reversePriority
        self.onSubmit = onSubmit
        self.onClose = onClose
        super.init()
    }

    func submit() {
        // Name first, as the fields are laid out; then the numbers have to
        // parse before the shared validation can range-check them.
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Name is required."
            return
        }
        guard let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = "Invalid latitude."
            return
        }
        guard let lng = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = "Invalid longitude."
            return
        }
        let properties: PointProperties
        do {
            properties = try AppDatabase.validatedPointProperties(PointProperties(
                name: name,
                hint: hint,
                latitude: lat,
                longitude: lng,
                description: pointDescription,
                source: pointSource
            ))
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let result = PointFormResult(
            properties: properties,
            querySettings: showsQuerySettings
                ? PointQuerySettings(
                    forwardEnabled: forwardEnabled,
                    reverseEnabled: reverseEnabled,
                    forwardPriority: forwardPriority,
                    reversePriority: reversePriority
                )
                : nil
        )
        if let failure = onSubmit(result) {
            errorMessage = failure
        }
    }

    func resetForward() {
        request.onResetForward?()
        forwardInterval = 0
    }

    func resetReverse() {
        request.onResetReverse?()
        reverseInterval = 0
    }

    func close() {
        onClose(self)
    }

    /// ⌘B / ⌘I: wraps the selection of whichever rich field has focus.
    func wrapRichFieldSelection(openTag: String, closeTag: String) {
        _ = richFieldFocusController.wrapFocusedSelection(openTag: openTag, closeTag: closeTag)
    }

    /// Re-fits the borderless panel to the SwiftUI content after its height
    /// changes (the Name editor growing/shrinking, the error label appearing),
    /// keeping the top edge pinned. Async because height changes are reported
    /// during SwiftUI view updates.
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

    func applyPastedCoordinatePair(_ pasted: String) -> Bool {
        let trimmed = normalizeMinusSigns(pasted).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ",")
        if parts.count == 2 {
            let latPart = parts[0].trimmingCharacters(in: .whitespaces)
            let lngPart = parts[1].trimmingCharacters(in: .whitespaces)
            if Double(latPart) != nil, Double(lngPart) != nil {
                latitude = latPart
                longitude = lngPart
                return true
            }
        }
        if let (lat, lng) = parseDMSCoordinatePair(trimmed) {
            latitude = formatPastedDecimal(lat)
            longitude = formatPastedDecimal(lng)
            return true
        }
        return false
    }

    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard NSApp.isActive else { return }
            self?.close()
        }
    }
}

private func normalizeMinusSigns(_ input: String) -> String {
    input
        .replacingOccurrences(of: "\u{2212}", with: "-") // MINUS SIGN
        .replacingOccurrences(of: "\u{2010}", with: "-") // HYPHEN
        .replacingOccurrences(of: "\u{2011}", with: "-") // NON-BREAKING HYPHEN
        .replacingOccurrences(of: "\u{2013}", with: "-") // EN DASH
        .replacingOccurrences(of: "\u{2014}", with: "-") // EM DASH
}

private func parseDMSCoordinatePair(_ input: String) -> (lat: Double, lng: Double)? {
    let normalized = input
        .replacingOccurrences(of: "′", with: "'")
        .replacingOccurrences(of: "″", with: "\"")
        .replacingOccurrences(of: "’", with: "'")
        .replacingOccurrences(of: "”", with: "\"")

    let pattern = #"(-?\d+(?:\.\d+)?)\s*°(?:\s*(\d+(?:\.\d+)?)\s*'(?:\s*(\d+(?:\.\d+)?)\s*"?)?)?\s*([NSEWnsew])?"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let nsString = normalized as NSString
    let matches = regex.matches(in: normalized, range: NSRange(location: 0, length: nsString.length))
    guard matches.count == 2 else { return nil }

    var values: [Double] = []
    var directions: [Character?] = []

    for match in matches {
        let degRange = match.range(at: 1)
        guard degRange.location != NSNotFound,
              let deg = Double(nsString.substring(with: degRange)) else { return nil }

        var minutes = 0.0
        let minRange = match.range(at: 2)
        if minRange.location != NSNotFound,
           let m = Double(nsString.substring(with: minRange)) {
            minutes = m
        }

        var seconds = 0.0
        let secRange = match.range(at: 3)
        if secRange.location != NSNotFound,
           let s = Double(nsString.substring(with: secRange)) {
            seconds = s
        }

        var direction: Character? = nil
        let dirRange = match.range(at: 4)
        if dirRange.location != NSNotFound {
            direction = nsString.substring(with: dirRange).uppercased().first
        }

        let magnitude = abs(deg) + minutes / 60 + seconds / 3600
        var value = deg < 0 ? -magnitude : magnitude
        if let direction {
            switch direction {
            case "S", "W": value = -magnitude
            case "N", "E": value = magnitude
            default: break
            }
        }

        values.append(value)
        directions.append(direction)
    }

    var lat = values[0]
    var lng = values[1]

    let firstIsLng = directions[0].map { $0 == "E" || $0 == "W" } ?? false
    let secondIsLat = directions[1].map { $0 == "N" || $0 == "S" } ?? false
    if firstIsLng || secondIsLat {
        lat = values[1]
        lng = values[0]
    }

    guard lat >= -90, lat <= 90, lng >= -180, lng <= 180 else { return nil }
    return (lat, lng)
}

private func formatPastedDecimal(_ value: Double) -> String {
    var formatted = String(format: "%.6f", value)
    while formatted.hasSuffix("0") { formatted.removeLast() }
    if formatted.hasSuffix(".") { formatted.removeLast() }
    return formatted
}

struct MapMenuAction {
    let title: String
    let handler: () -> Void
}

struct MapRightClickContextMenu: NSViewRepresentable {
    let makeMenuActions: (CGPoint) -> [MapMenuAction]

    func makeNSView(context: Context) -> RightClickCatcherView {
        let view = RightClickCatcherView()
        view.makeMenuActions = makeMenuActions
        return view
    }

    func updateNSView(_ nsView: RightClickCatcherView, context: Context) {
        nsView.makeMenuActions = makeMenuActions
    }

    final class RightClickCatcherView: WindowEventMonitorView {
        var makeMenuActions: ((CGPoint) -> [MapMenuAction])?
        private var pendingActions: [MapMenuAction] = []

        override class var monitoredEvents: NSEvent.EventTypeMask { .rightMouseDown }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            let locationInView = convert(event.locationInWindow, from: nil)
            guard bounds.contains(locationInView) else { return event }
            guard let maker = makeMenuActions else { return event }
            let actions = maker(locationInView)
            guard !actions.isEmpty else { return event }
            presentContextMenu(at: event, actions: actions)
            return nil
        }

        private func presentContextMenu(at event: NSEvent, actions: [MapMenuAction]) {
            pendingActions = actions
            let menu = NSMenu()
            for (index, action) in actions.enumerated() {
                let item = NSMenuItem(
                    title: action.title,
                    action: #selector(handleMenuItem(_:)),
                    keyEquivalent: ""
                )
                item.tag = index
                item.target = self
                menu.addItem(item)
            }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func handleMenuItem(_ sender: NSMenuItem) {
            guard pendingActions.indices.contains(sender.tag) else { return }
            pendingActions[sender.tag].handler()
        }
    }
}

// Catches left double-clicks over the map and forwards the location to a handler.
// Like MapRightClickContextMenu it uses a transparent (hit-test-passthrough) view
// plus a local event monitor, so it never interferes with the map's own pan/zoom
// gestures. The handler returns true when it consumed the double-click (e.g. it
// hit a point), in which case the event is swallowed to suppress double-click zoom.
struct MapDoubleClickCatcher: NSViewRepresentable {
    let onDoubleClick: (CGPoint) -> Bool

    func makeNSView(context: Context) -> DoubleClickCatcherView {
        let view = DoubleClickCatcherView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: DoubleClickCatcherView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class DoubleClickCatcherView: WindowEventMonitorView {
        var onDoubleClick: ((CGPoint) -> Bool)?

        override class var monitoredEvents: NSEvent.EventTypeMask { .leftMouseDown }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
            guard event.clickCount == 2 else { return event }
            let locationInView = convert(event.locationInWindow, from: nil)
            guard bounds.contains(locationInView) else { return event }
            guard let handler = onDoubleClick else { return event }
            return handler(locationInView) ? nil : event
        }
    }
}

struct PointMapEntryRow: View {
    let name: String
    @Binding var forwardEnabled: Bool
    @Binding var reverseEnabled: Bool
    @Binding var forwardPriority: Int
    @Binding var reversePriority: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(name.isEmpty ? AttributedString("(unnamed)") : attributedPointName(name, lineBreakReplacement: " "))
                .foregroundStyle(name.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)

            // Only raised priorities show here, keeping default rows clean;
            // the list's Set Priority menu (and the point popup) set any value.
            if forwardEnabled, forwardPriority > QUERY_PRIORITY_DEFAULT {
                PriorityMenu(priority: $forwardPriority, help: "Forward query priority (1–10). Click to change.")
            }
            ArrowCheckbox(isOn: $forwardEnabled, glyph: "\u{2192}", help: "Forward query (guess the name)")
            if reverseEnabled, reversePriority > QUERY_PRIORITY_DEFAULT {
                PriorityMenu(priority: $reversePriority, help: "Reverse query priority (1–10). Click to change.")
            }
            ArrowCheckbox(isOn: $reverseEnabled, glyph: "\u{2190}", help: "Reverse query (click the location)")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// AddPointTextField wrapped in the app-standard flat chrome, blue when focused.
private struct FlatAddPointField: View {
    @Binding var text: String
    var onPasteCoordinatePair: ((String) -> Bool)? = nil

    @State private var isFocused = false

    var body: some View {
        AddPointTextField(
            text: $text,
            placeholder: "",
            onPasteCoordinatePair: onPasteCoordinatePair,
            onFocusChange: { isFocused = $0 }
        )
        .solidFocusFieldChrome(isFocused: isFocused)
    }
}

/// One of the form's multi-line HTML editors — Name, Description, Source: the
/// shared instance-field text view (HTML syntax highlighting, Enter → "<br>" +
/// newline, Shift+Enter → plain newline, undo, entity auto-replace) in the
/// popup's flat chrome, auto-growing with its content while the panel re-fits
/// around it.
private struct AddPointRichField: View {
    static let singleLineHeight: CGFloat = 24

    @ObservedObject var state: AddPointPopupState
    @Binding var text: String
    /// The field's id in the popup's focus controller (`AddPointPopupState.…FieldID`).
    let fieldID: Int64
    @State private var isFocused = false
    @State private var editorHeight: CGFloat = singleLineHeight

    var body: some View {
        InstanceTextView(
            text: $text,
            focusController: state.richFieldFocusController,
            fieldID: fieldID,
            onSubmit: {},
            onRequestHyperlink: nil,
            onContentHeightChange: { contentHeight in
                editorHeight = max(Self.singleLineHeight, contentHeight)
            },
            onMoveToNextField: { state.panel?.selectNextKeyView(nil) },
            onMoveToPreviousField: { state.panel?.selectPreviousKeyView(nil) },
            dedupesTrailingLineBreak: true,
            onFocusChange: { isFocused = $0 }
        )
        .frame(height: editorHeight)
        .solidFocusFieldChrome(isFocused: isFocused)
        .onChange(of: editorHeight) { _, _ in
            state.panelContentDidResize()
        }
    }
}

private struct AddPointPopupView: View {
    @ObservedObject var state: AddPointPopupState

    /// Wide enough for the longest label, "Description:".
    private static let labelWidth: CGFloat = 78

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.request.title)
                .font(.headline)
                .foregroundStyle(.primary)

            HStack(alignment: .top, spacing: 6) {
                Text("Name:")
                    .frame(width: Self.labelWidth, alignment: .trailing)
                    .padding(.top, 3)
                AddPointRichField(state: state, text: $state.name, fieldID: AddPointPopupState.nameFieldID)
            }

            HStack(spacing: 6) {
                Text("Hint:")
                    .frame(width: Self.labelWidth, alignment: .trailing)
                FlatAddPointField(text: $state.hint)
                    .frame(height: 22)
            }

            HStack(spacing: 6) {
                Text("Lat:")
                    .frame(width: Self.labelWidth, alignment: .trailing)
                FlatAddPointField(
                    text: $state.latitude,
                    onPasteCoordinatePair: { pasted in
                        state.applyPastedCoordinatePair(pasted)
                    }
                )
                .frame(height: 22)
                Text("Lng:")
                FlatAddPointField(text: $state.longitude)
                    .frame(height: 22)
            }

            // Kept with the point and editable here; not shown in Study or
            // the Query Preview.
            HStack(alignment: .top, spacing: 6) {
                Text("Description:")
                    .frame(width: Self.labelWidth, alignment: .trailing)
                    .padding(.top, 3)
                AddPointRichField(state: state, text: $state.pointDescription, fieldID: AddPointPopupState.descriptionFieldID)
            }

            HStack(alignment: .top, spacing: 6) {
                Text("Source:")
                    .frame(width: Self.labelWidth, alignment: .trailing)
                    .padding(.top, 3)
                AddPointRichField(state: state, text: $state.pointSource, fieldID: AddPointPopupState.sourceFieldID)
            }

            if !state.request.alsoInPointMaps.isEmpty {
                // The fields above belong to the point, not to one PointMap.
                // ("Also" only when the form is opened from a PointMap.)
                let pointMaps = state.request.alsoInPointMaps.joined(separator: ", ")
                Text(state.showsQuerySettings
                    ? "Also in \(pointMaps). Changes to the point apply there too."
                    : "In \(pointMaps). Changes to the point apply there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if state.showsQuerySettings {
                Divider()
                Text("In this PointMap")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                queryRow(
                    label: "Forward",
                    isOn: $state.forwardEnabled,
                    priority: $state.forwardPriority,
                    interval: state.forwardInterval,
                    onReset: state.resetForward
                )
                queryRow(
                    label: "Reverse",
                    isOn: $state.reverseEnabled,
                    priority: $state.reversePriority,
                    interval: state.reverseInterval,
                    onReset: state.resetReverse
                )
            }

            if let errorMessage = state.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                // Submitting is ⌘Return only (WindowKeyCommandHandler below) —
                // plain Return must never submit; in the Name field it inserts
                // a "<br>" line break instead.
                Button("\(state.request.submitTitle) (⌘↩)") {
                    state.submit()
                }
            }
        }
        .frame(width: 430)
        .padding(12)
        .onChange(of: state.errorMessage) { _, _ in
            state.panelContentDidResize()
        }
        .popupPanelChrome(fill: .windowBackgroundColor)
        .background {
            WindowKeyCommandHandler(
                onEscape: {
                    // A direction's priority popup is open: close it, keep the panel.
                    if !PriorityPopupController.shared.dismissIfPresented() {
                        state.close()
                    }
                },
                onCommandReturn: state.submit,
                onCommandB: { state.wrapRichFieldSelection(openTag: "<b>", closeTag: "</b>") },
                onCommandI: { state.wrapRichFieldSelection(openTag: "<i>", closeTag: "</i>") }
            )
        }
    }

    // One row: a Forward/Reverse checkbox, plus (when checked) its priority and
    // (when the point has stored study state) its current interval and a reset
    // button — mirroring the Object-type instance editor's per-query display.
    @ViewBuilder
    private func queryRow(
        label: String,
        isOn: Binding<Bool>,
        priority: Binding<Int>,
        interval: Int64?,
        onReset: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Toggle(label, isOn: isOn)
                .toggleStyle(.checkbox)

            if isOn.wrappedValue {
                PriorityMenu(priority: priority)
            }

            if isOn.wrappedValue, let interval {
                if interval == 0 {
                    Text("New")
                        .font(.subheadline)
                        .foregroundStyle(Color.blue)
                } else {
                    Text(formatStudyInterval(interval))
                        .font(.subheadline)
                        .foregroundStyle(interval < 86_400 ? Color.red : Color.green)

                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                    .help("Reset Due Date")
                }
            }

            Spacer()
        }
    }
}

private struct AddPointTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onPasteCoordinatePair: ((String) -> Bool)?
    var onFocusChange: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onPasteCoordinatePair: onPasteCoordinatePair)
    }

    func makeNSView(context: Context) -> NSTextField {
        let textField = PastableTextField()
        textField.delegate = context.coordinator
        textField.placeholderString = placeholder
        textField.font = .systemFont(ofSize: NSFont.systemFontSize)
        // The SwiftUI wrapper (solidFocusFieldChrome) paints the fill and the
        // focused border, so the field itself is chromeless.
        textField.focusRingType = .none
        textField.isBezeled = false
        textField.isBordered = false
        textField.drawsBackground = false
        textField.stringValue = text
        textField.onPaste = { pasted in
            guard let onPasteCoordinatePair = context.coordinator.onPasteCoordinatePair else { return false }
            return onPasteCoordinatePair(pasted)
        }
        // Focus gain via becomeFirstResponder (fires for clicks AND programmatic
        // makeFirstResponder) — same pattern as CollectionSelector's
        // FocusReportingTextField. Loss comes from controlTextDidEndEditing.
        textField.onBecomeFirstResponder = { [weak coordinator = context.coordinator] in
            coordinator?.onFocusChange?(true)
        }
        context.coordinator.onFocusChange = onFocusChange
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        context.coordinator.onPasteCoordinatePair = onPasteCoordinatePair
        context.coordinator.onFocusChange = onFocusChange
        if let pastable = nsView as? PastableTextField {
            pastable.onPaste = { pasted in
                guard let onPasteCoordinatePair = context.coordinator.onPasteCoordinatePair else { return false }
                return onPasteCoordinatePair(pasted)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var onPasteCoordinatePair: ((String) -> Bool)?
        var onFocusChange: ((Bool) -> Void)?

        init(
            text: Binding<String>,
            onPasteCoordinatePair: ((String) -> Bool)?
        ) {
            _text = text
            self.onPasteCoordinatePair = onPasteCoordinatePair
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            text = textField.stringValue
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            onFocusChange?(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Swallow Enter: submitting the point is ⌘Return only.
            if commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.insertLineBreak(_:))
                || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
                return true
            }
            return false
        }
    }

    final class PastableTextField: NSTextField {
        var onPaste: ((String) -> Bool)?
        var onBecomeFirstResponder: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let didBecome = super.becomeFirstResponder()
            if didBecome { onBecomeFirstResponder?() }
            return didBecome
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "v" {
                if let pasted = NSPasteboard.general.string(forType: .string),
                   let handled = onPaste?(pasted), handled {
                    return true
                }
            }
            return super.performKeyEquivalent(with: event)
        }
    }
}
