//
//  PriorityViews.swift
//  Memor
//
//  Study-priority UI shared across the app: the compact "P3" badge, the
//  click-to-edit priority menu used by the instance editor, and the
//  presenter that opens the same picker for a list's selected rows (from a
//  context-menu item or the Open Priority Menu shortcut).
//
//  The editor control drops PriorityPopupController's list (PriorityPopup.swift)
//  down under a hosted SwiftUI badge (SwiftUI's Menu can't be opened
//  programmatically, and the instance editor's Open Priority Menu shortcut
//  needs to). The popup never takes key status, so the control also works
//  inside the borderless Add/Edit Point panel, which closes when it resigns
//  key; it replaced an NSMenu, whose ↑/↓ stop at the ends.
//

import AppKit
import SwiftUI

/// "P3"-style label, colored by level. Priority 1 (the default) renders muted
/// gray; P2–P10 sweep amber → orange → red → crimson → magenta → purple, with
/// a slightly heavier capsule fill as priority rises, so each level looks
/// different and higher reads hotter. When `effectivePriority` is higher than
/// `priority` (the instance's priority outranks the query's own), it is
/// appended as "→ P5" and the badge takes the effective level's color.
struct PriorityBadge: View {
    let priority: Int
    var effectivePriority: Int? = nil
    var font: Font = .subheadline.monospacedDigit()

    private var raisedEffectivePriority: Int? {
        guard let effectivePriority, effectivePriority > priority else { return nil }
        return effectivePriority
    }

    /// 0 for P2 … 8 for P10 (P1 never reaches the ramp).
    private static func rampStep(for priority: Int) -> Double {
        Double(min(priority, QUERY_PRIORITY_MAX) - QUERY_PRIORITY_DEFAULT - 1)
    }

    static func color(for priority: Int) -> Color {
        guard priority > QUERY_PRIORITY_DEFAULT else { return .secondary }
        // 40° (amber) at P2, 12.5° hotter per step, through red (0°) at P5–P6
        // to 300° (purple) at P10 — neighbors differ a little, levels a few
        // apart differ a lot.
        var hueDegrees = 40 - rampStep(for: priority) * 12.5
        if hueDegrees < 0 { hueDegrees += 360 }
        let hue = hueDegrees / 360
        // Light mode gets a darker, fully saturated variant so colored text
        // stays legible on white; dark mode a brighter, softer one.
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(
                hue: hue,
                saturation: isDark ? 0.75 : 0.95,
                brightness: isDark ? 1.0 : 0.78,
                alpha: 1
            )
        })
    }

    /// Capsule tint: 15% at P1–P2 rising to ~31% at P10.
    static func fillOpacity(for priority: Int) -> Double {
        guard priority > QUERY_PRIORITY_DEFAULT else { return 0.15 }
        return 0.15 + rampStep(for: priority) * 0.02
    }

    var body: some View {
        let shownPriority = raisedEffectivePriority ?? priority
        HStack(spacing: 3) {
            Text("P\(priority)")
            if let raisedEffectivePriority {
                Image(systemName: "arrow.right")
                    .font(.caption2)
                Text("P\(raisedEffectivePriority)")
            }
        }
        .font(font)
        .foregroundStyle(Self.color(for: shownPriority))
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(
            Capsule()
                .fill(Self.color(for: shownPriority).opacity(Self.fillOpacity(for: shownPriority)))
        )
    }
}

/// A PriorityBadge that drops a 1–10 list down when clicked — or when
/// `openRequest` changes to a fresh value (the instance editor's Open Priority
/// Menu shortcut, ⌘/ by default), so a priority can be set by keyboard alone:
/// the list opens on the current value, ↑/↓ move with wraparound, Return
/// picks, and a digit picks outright (1–9 that priority, 0 → 10). The list
/// is PriorityPopupController's never-key panel (Shared/
/// PriorityPopup.swift); SwiftUI's Menu can't be opened programmatically.
struct PriorityMenu: View {
    @Binding var priority: Int
    var effectivePriority: Int? = nil
    var help: String = "Priority (1–10). Click to change."
    /// Set to a new UUID to pop the menu open.
    var openRequest: UUID? = nil

    var body: some View {
        PriorityMenuControl(priority: $priority, effectivePriority: effectivePriority, openRequest: openRequest)
            .fixedSize()
            .help(effectiveHelp)
    }

    private var effectiveHelp: String {
        guard let effectivePriority, effectivePriority > priority else { return help }
        return help + " Studied at priority \(effectivePriority) because its instance's priority is higher."
    }
}

private struct PriorityMenuControl: NSViewRepresentable {
    @Binding var priority: Int
    let effectivePriority: Int?
    let openRequest: UUID?

    final class Coordinator {
        var lastOpenRequest: UUID?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PriorityMenuNSView {
        let view = PriorityMenuNSView(badge: PriorityBadge(priority: priority, effectivePriority: effectivePriority))
        view.currentPriority = priority
        view.onSelect = { [binding = $priority] in binding.wrappedValue = $0 }
        // A request already pending at creation is a remount's stale value, not a press.
        context.coordinator.lastOpenRequest = openRequest
        return view
    }

    func updateNSView(_ view: PriorityMenuNSView, context: Context) {
        view.badge = PriorityBadge(priority: priority, effectivePriority: effectivePriority)
        view.currentPriority = priority
        view.onSelect = { [binding = $priority] in binding.wrappedValue = $0 }
        if let openRequest, context.coordinator.lastOpenRequest != openRequest {
            context.coordinator.lastOpenRequest = openRequest
            // After this update pass, not inside it.
            DispatchQueue.main.async { view.presentPopup() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PriorityMenuNSView, context: Context) -> CGSize? {
        nsView.fittingSize
    }
}

/// The hosted badge that drops the priority popup down on click or on request.
final class PriorityMenuNSView: NSView {
    private let hostingView: NSHostingView<PriorityBadge>
    var currentPriority = QUERY_PRIORITY_DEFAULT
    var onSelect: ((Int) -> Void)?

    var badge: PriorityBadge {
        get { hostingView.rootView }
        set {
            hostingView.rootView = newValue
            invalidateIntrinsicContentSize()
        }
    }

    init(badge: PriorityBadge) {
        hostingView = NSHostingView(rootView: badge)
        super.init(frame: .zero)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        hostingView.intrinsicContentSize
    }

    // Clicks are ours, not the hosted badge's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        // The popup's mouse monitor saw this click first and closed it: a
        // click on the badge toggles, it doesn't reopen.
        if PriorityPopupController.shared.didJustDismiss(from: self) { return }
        presentPopup()
    }

    /// Drops the 1–10 list down from the badge's bottom-left corner, like a
    /// menu button; a repeat request while it shows (⌘/ again) closes it.
    func presentPopup() {
        guard window != nil else { return }
        PriorityPopupController.shared.present(from: self, currentPriority: currentPriority) { [weak self] value in
            self?.onSelect?(value)
        }
    }
}

/// Opens the priority picker — the same list the badges drop down, with its
/// colored levels, ↑/↓ + Return and digit keys — for the rows SELECTED in a
/// list: instances on the Instances tab, a Collection's page and the Search
/// window, queries in Search, points and boundaries in the map editors. One
/// per list, with a `PriorityPickerAnchor` in the list's background.
///
/// Two ways in. A context-menu item ("Set Priority…") calls
/// `presentAtPointer`: the list appears where the menu was, like the submenu
/// of plain numbers it replaced (a native menu can't host the picker, and its
/// arrow keys stop at the ends). The Open Priority Menu shortcut (⌘/ by
/// default — the instance editor's, matched on these pages through a
/// `ShortcutActionsKeyHandler`) calls `presentCentered`: the list appears
/// over the middle of the list, and the shortcut pressed again closes it.
///
/// While the list shows, its key monitor takes the plain keys it uses — but a
/// page's own window-level monitors see keys first, so they must stand down:
/// an Escape monitor calls `PriorityPopupController.shared.dismissIfPresented()`
/// before acting, and a Delete handler checks `isPresented`.
final class PriorityPickerPresenter {
    private struct WeakAnchor {
        weak var view: NSView?
    }

    /// Every anchor view handed to this presenter, oldest first.
    private var anchors: [WeakAnchor] = []

    /// The list's backing view: what the picker is centered over, and the
    /// window it belongs to — the newest anchor that is IN A WINDOW. Not
    /// simply the last one reported: where the list sits in conditional
    /// content (the Search window's empty state, then its results; a page
    /// before and after its data loads) SwiftUI makes an anchor per branch,
    /// keeps the outgoing one alive outside the window and updates it after
    /// making its replacement. A last-writer-wins reference ended up on that
    /// windowless view, and the picker never opened.
    var anchorView: NSView? {
        anchors.last(where: { $0.view?.window != nil })?.view
    }

    fileprivate func addAnchor(_ view: NSView) {
        anchors.removeAll { $0.view == nil }
        guard !anchors.contains(where: { $0.view === view }) else { return }
        anchors.append(WeakAnchor(view: view))
    }

    /// `atPointer` true for a context-menu item, false for the shortcut.
    /// `currentPriority` is the selection's shared priority (nil when they
    /// differ: nothing is checked or pre-highlighted).
    func present(atPointer: Bool, title: String, currentPriority: Int?, onSelect: @escaping (Int) -> Void) {
        if atPointer {
            presentAtPointer(title: title, currentPriority: currentPriority, onSelect: onSelect)
        } else {
            presentCentered(title: title, currentPriority: currentPriority, onSelect: onSelect)
        }
    }

    /// From a context-menu item.
    func presentAtPointer(title: String, currentPriority: Int?, onSelect: @escaping (Int) -> Void) {
        let pointer = NSEvent.mouseLocation
        // The item's action runs while its menu is still closing; the list
        // goes up once it has.
        DispatchQueue.main.async { [weak self] in
            guard let anchorView = self?.anchorView else { return }
            PriorityPopupController.shared.present(
                forSelectionOver: anchorView, title: title, currentPriority: currentPriority,
                atScreenPoint: pointer, onSelect: onSelect
            )
        }
    }

    /// From the Open Priority Menu shortcut.
    func presentCentered(title: String, currentPriority: Int?, onSelect: @escaping (Int) -> Void) {
        guard let anchorView else { return }
        PriorityPopupController.shared.present(
            forSelectionOver: anchorView, title: title, currentPriority: currentPriority,
            atScreenPoint: nil, onSelect: onSelect
        )
    }

    /// The picker's heading for a selection of `count` things: "Instance
    /// Priority" for one, "Priority of 3 Instances" for several.
    static func title(count: Int, singular: String, plural: String) -> String {
        count == 1 ? "\(singular) Priority" : "Priority of \(count) \(plural)"
    }
}

/// Gives a PriorityPickerPresenter the view to present over. Put it in the
/// background of the list whose selection the picker edits.
struct PriorityPickerAnchor: NSViewRepresentable {
    let presenter: PriorityPickerPresenter

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        presenter.addAnchor(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        presenter.addAnchor(nsView)
    }
}
