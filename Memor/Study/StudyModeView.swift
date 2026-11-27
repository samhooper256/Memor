//
//  StudyModeView.swift
//  Memor
//
//  Study-mode UI: query rendering, rating buttons, undo, overlay, and key handling.
//

import AppKit
import SwiftUI

enum StudyUndoAction {
    case revealAnswer
    case responseRating(
        previousQuery: StudyQuery,
        previousRenderedQuestionHTML: String,
        previousRenderedAnswerHTML: String,
        previousProjectedIntervals: [StudyResponseRating: Int64],
        previousBlueQueries: [StudyQuery],
        previousRedQueries: [StudyQuery],
        previousGreenQueries: [StudyQuery],
        previousOverlayCollectionNames: [String],
        previousAllCollectionNames: [String],
        previousStreak: Int,
        originalInterval: Int64,
        originalLastAnsweredTimestamp: Int64?,
        originalQueryState: QueryState
    )
}

struct StudyModeView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var queryPreviewWindowState: QueryPreviewWindowState
    @EnvironmentObject private var editInstanceWindowState: EditInstanceWindowState
    @EnvironmentObject private var addInstanceWindowState: AddInstanceWindowState
    @EnvironmentObject private var shortcutSettings: ShortcutSettings
    @EnvironmentObject private var navigationState: AppNavigationState
    @EnvironmentObject private var studyModeState: StudyModeState
    @EnvironmentObject private var quickGraphWindowState: QuickGraphWindowState
    private var graphSettings: GraphSettingsStore { .shared }

    let stack: Stack
    let appDatabase: AppDatabase
    let onExit: () -> Void

    @State private var currentQuery: StudyQuery?
    @State private var renderedQuestionHTML = ""
    @State private var renderedAnswerHTML = ""
    @State private var isAnswerRevealed = false
    @State private var isCompleted = false
    @State private var errorMessage: String?
    @State private var projectedIntervalsByRating: [StudyResponseRating: Int64] = [:]
    @State private var blueQueries: [StudyQuery] = []
    @State private var redQueries: [StudyQuery] = []
    @State private var greenQueries: [StudyQuery] = []
    /// Shift mode (sticky; each Shift press flips it): the current
    /// instance's collections on the left and its query types, with their
    /// enablement checkboxes, on the right. Not on BoundaryMap queries, where
    /// Shift is the boundary finder instead.
    @State private var showShiftOverlay = false
    @State private var showBoundaryFinder = false
    @State private var overlayCollectionNames: [String] = []
    @State private var allCollectionNames: [String] = []
    /// The Shift overlay's right-hand list: every query the current instance
    /// could have and whether it is enabled (see reloadShiftOverlayData).
    @State private var queryTypeToggles: [QueryTypeToggle] = []
    /// Consecutive non-Again answers this session (Hard/Good/Easy +1, Again
    /// resets to 0). Session-only by virtue of being view state — a fresh
    /// Study mode always starts at 0. Shown at the trailing edge of the
    /// response bar (hidden at 0); every multiple of 5 swaps the rating's
    /// sound for the streak jackpot (see RatingSounds).
    @State private var streak = 0
    @State private var pendingUndo: StudyUndoAction?
    /// Coalesces bursts of database-change triggers (e.g. a run of MCP
    /// writes) into one live refresh: refreshStudySessionLive rebuilds every
    /// bucket synchronously on the main actor, so N back-to-back triggers
    /// would stall the session N times.
    @State private var liveRefreshTask: Task<Void, Never>?
    /// The query the user glimpsed before undoing a rating (⌘Z after advancing
    /// too fast). The next advance re-shows it instead of drawing randomly —
    /// the user's mind has already started on it — as long as it is still in
    /// the session's pools. One-shot, and session-only by virtue of being view
    /// state (exiting Study or the app forgets it).
    @State private var peekedNextQueryID: String?
    /// Fresh on every ADVANCE to a PointMap query (loadNextQuery), nil on an
    /// advance to any other kind and on ⌘Z. PointMapQueryView plays its
    /// one-second magenta locator rings around the query point once per id,
    /// so re-advancing to a query after undoing pulses again while undoing
    /// back to an already-seen query does not.
    @State private var pointMapLocatorPulseID: UUID?
    /// Fresh on every Play Audio key press; QueryHTMLView plays the shown page's first
    /// <audio> once per id (restarting from 0). Never reset here — the container dedupes by
    /// id and seeds itself with the current value on (re)creation.
    @State private var playFirstAudioRequestID: UUID?

    // One-second colored flash over the divider above the rating just pressed
    // (pure overlay — the query HTML is untouched). Geometry is snapshotted at
    // submit time so the bar stays put while the next query's layout settles;
    // a new response replaces any live flash instantly (fresh id).
    private struct RatingFlash: Identifiable {
        let id = UUID()
        let color: Color
        let buttonFrame: CGRect
        let startDate = Date()
    }
    @State private var ratingFlash: RatingFlash?
    @State private var ratingButtonFrames: [StudyResponseRating: CGRect] = [:]
    @State private var bottomBarFrame: CGRect = .zero

    private static let ratingFlashCoordinateSpace = "study-rating-flash"

    // Each rating's color: its button and its flash bar.
    private static func ratingColor(_ rating: StudyResponseRating) -> Color {
        switch rating {
        case .again: return .red
        case .hard: return .orange
        case .good: return .green
        case .easy: return Color(red: 0.65, green: 0.86, blue: 0.65)
        }
    }

    // One height for the response/reveal bar in every state and query kind —
    // sized to fit the tallest content (counts + Reveal button). A constant
    // height keeps the divider from shifting between queries, which the
    // rating flash bar's placement relies on.
    private static let responseBarHeight: CGFloat = 84

    private var projectedIntervals: [(title: String, label: String, isClamped: Bool, rating: StudyResponseRating)] {
        guard let currentQuery else { return [] }

        let againKey = shortcutSettings.binding(for: .studyRatingAgain).displayString
        let hardKey = shortcutSettings.binding(for: .studyRatingHard).displayString
        let goodKey = shortcutSettings.binding(for: .studyRatingGood).displayString
        let easyKey = shortcutSettings.binding(for: .studyRatingEasy).displayString

        let maxInterval = currentQuery.maxInterval
        func isAtMax(_ interval: Int64) -> Bool {
            guard let maxInterval else { return false }
            return interval == maxInterval
        }

        let againInterval = projectedIntervalsByRating[.again] ?? Int64(QUERY_STARTER_DELAY_AGAIN)
        let hardInterval = projectedIntervalsByRating[.hard] ?? Int64(QUERY_STARTER_DELAY_HARD)
        let goodInterval = projectedIntervalsByRating[.good] ?? Int64(QUERY_STARTER_DELAY_GOOD)
        let easyInterval = projectedIntervalsByRating[.easy] ?? Int64(3 * 86_400)

        return [
            (
                title: "Again (\(againKey))",
                label: formatStudyInterval(againInterval),
                isClamped: isAtMax(againInterval),
                rating: .again
            ),
            (
                title: "Hard (\(hardKey))",
                label: formatStudyInterval(hardInterval),
                isClamped: isAtMax(hardInterval),
                rating: .hard
            ),
            (
                title: "Good (\(goodKey))",
                label: formatStudyInterval(goodInterval),
                isClamped: isAtMax(goodInterval),
                rating: .good
            ),
            (
                title: "Easy (\(easyKey))",
                label: formatStudyInterval(easyInterval),
                isClamped: isAtMax(easyInterval),
                rating: .easy
            )
        ]
    }

    /// The highest effective priority among the session's due queries (every
    /// query in the blue/red/green pools — the same set the Stacks tab's
    /// priority figure covers) and how many due queries sit at it. nil once
    /// the pools are empty.
    private var topDuePriority: (priority: Int, count: Int)? {
        let priorities = (blueQueries + redQueries + greenQueries).map(\.priority)
        guard let top = priorities.max() else { return nil }
        return (top, priorities.count(where: { $0 == top }))
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .padding(24)
                } else if isCompleted {
                    VStack(spacing: 16) {
                        Text("Congratulations! You have reviewed all the queries in this stack.")
                            .font(.title2)
                            .multilineTextAlignment(.center)

                        Button("Return to Stacks") {
                            onExit()
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(24)
                } else if let currentQuery {
                    VStack(spacing: 0) {
                        StudyQueryHeaderBar(query: currentQuery, topDuePriority: topDuePriority)
                        queryContent(for: currentQuery)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .leading) {
                        let collectionNames = isAnswerRevealed ? allCollectionNames : overlayCollectionNames
                        if showsShiftOverlay(for: currentQuery) && !collectionNames.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(collectionNames, id: \.self) { name in
                                    Text(name)
                                        .font(.callout)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(.thinMaterial)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            .padding(.leading, 16)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        let toggles = shownQueryTypeToggles(for: currentQuery)
                        if showsShiftOverlay(for: currentQuery) && !toggles.isEmpty {
                            StudyQueryTypeToggleList(
                                toggles: toggles,
                                currentTarget: currentQuery.queryTarget,
                                onToggle: toggleQueryType
                            )
                            .padding(.trailing, 16)
                        }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                StudyModeKeyCommandHandler(
                    shortcutSettings: shortcutSettings,
                    onEscape: onExit,
                    onSpace: {
                        if isCompleted {
                            onExit()
                        } else if isAnswerRevealed {
                            Task { await submit(.good) }
                        } else {
                            revealAnswerIfPossible()
                        }
                    },
                    onUndo: performUndo,
                    onResponse: { rating in
                        guard isAnswerRevealed else { return }
                        Task { await submit(rating) }
                    },
                    onShiftDown: {
                        if currentQuery?.kind == .boundaryMap {
                            // Reverse queries only get the finder after the
                            // reveal (before it, the finder would give the
                            // answer away), so ignore the key until then.
                            guard currentQuery?.isReverse != true || isAnswerRevealed else { return }
                            showBoundaryFinder.toggle()
                        } else {
                            showShiftOverlay.toggle()
                        }
                    },
                    onEditInstance: {
                        guard let currentQuery, isAnswerRevealed else { return }
                        let autoEditAttachmentID: Int64? = currentQuery.kind == .pointMap
                            ? currentQuery.pointMapPayload?.attachmentID
                            : nil
                        editInstanceWindowState.requestOpen(
                            instanceID: currentQuery.instanceID,
                            autoEditAttachmentID: autoEditAttachmentID
                        )
                        openWindow(id: "edit-instance")
                    },
                    onEditType: performEditType,
                    onDuplicateInstance: {
                        // Same reveal gate as Edit Current Instance (the filled-in Add
                        // window would give away the answer). Maps are excluded like
                        // the Search window's Duplicate: the Add editor doesn't support
                        // duplicating them. A Person (any of its queries) is duplicated
                        // WITHOUT its relationships, like the windows' "Duplicate without
                        // relationship links" (see
                        // InstanceEditorWindowView.applyPersonDuplicationData).
                        guard let currentQuery, isAnswerRevealed else { return }
                        guard currentQuery.kind == .standard else { return }
                        addInstanceWindowState.requestOpenForDuplication(sourceInstanceID: currentQuery.instanceID)
                        openWindow(id: "add-instance")
                    },
                    onPlayAudio: {
                        // No reveal gate, unlike Edit/Duplicate/arrows: listening queries put the
                        // audio on the QUESTION side. Plays whatever page is showing. Map queries
                        // keep the web view mounted on a blank page (see queryContent) — nothing
                        // to play, so gate on .standard.
                        guard let currentQuery, currentQuery.kind == .standard else { return }
                        playFirstAudioRequestID = UUID()
                    },
                    onQuickGraph: {
                        // The last-used option, or the defaults. No reveal gate.
                        openQuickGraph(graphSettings.effectiveQuickGraphSelection)
                    },
                    onSetInstancePriority: { anchorView in
                        presentInstancePriorityPopup(centeredOver: anchorView)
                    },
                    onArrowLinkShortcut: { key in
                        // Only after the answer is revealed; mirrors the link-click callbacks below.
                        guard isAnswerRevealed, let currentQuery else { return false }
                        switch resolveLinkShortcut(key, fieldValues: currentQuery.fieldValuesByName) {
                        case .none:
                            // No authored data-shortcut for this key: fall back to
                            // office succession navigation (← predecessor, → successor).
                            guard let neighborID = resolveOfficeSuccessionShortcut(
                                key, query: currentQuery, appDatabase: appDatabase
                            ) else { return false }
                            queryPreviewWindowState.requestOpenFirstQuery(instanceID: neighborID)
                            openWindow(id: "query-preview")
                            return true
                        case .collision:
                            presentLinkShortcutCollisionAlert(key)
                            return true
                        case .navigate(.instance(let instanceID)):
                            queryPreviewWindowState.requestOpenFirstQuery(instanceID: instanceID)
                            openWindow(id: "query-preview")
                            return true
                        case .navigate(.query(let instanceID, let queryTypeID)):
                            queryPreviewWindowState.requestOpen(instanceID: instanceID, queryTypeID: queryTypeID)
                            openWindow(id: "query-preview")
                            return true
                        }
                    }
                )
            }

            Divider()

            HStack {
                Spacer()

                if let currentQuery, !isAnswerRevealed, !isCompleted {
                    revealControls(for: currentQuery)
                } else if currentQuery != nil && isAnswerRevealed {
                    HStack(spacing: 12) {
                        ForEach(projectedIntervals, id: \.title) { item in
                            StudyResponseButton(
                                title: item.title,
                                intervalLabel: item.label,
                                color: Self.ratingColor(item.rating),
                                isClampedToMax: item.isClamped
                            ) {
                                Task { await submit(item.rating) }
                            }
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named(Self.ratingFlashCoordinateSpace))
                            } action: { frame in
                                ratingButtonFrames[item.rating] = frame
                            }
                        }
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .frame(height: Self.responseBarHeight)
            .background(.bar)
            // Overlays, not HStack members: the reveal/rating controls stay
            // perfectly centered while the current query's priority and the
            // streak sit at the bar's leading and trailing edges.
            .overlay(alignment: .leading) {
                currentPriorityLabel
            }
            .overlay(alignment: .trailing) {
                streakLabel
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.ratingFlashCoordinateSpace))
            } action: { frame in
                bottomBarFrame = frame
            }
        }
        .coordinateSpace(name: Self.ratingFlashCoordinateSpace)
        .overlay(alignment: .topLeading) {
            ratingFlashOverlay
        }
        .task {
            await loadStudySession()
        }
        .onExitCommand(perform: onExit)
        .onChange(of: currentQuery) { _, newQuery in
            // studyModeState is an EnvironmentObject and onChange runs inside
            // the view-update transaction: writing its @Published here is the
            // "Publishing changes from within view updates is not allowed"
            // fault (one per query advance). Defer the publish; the @State
            // writes in this closure are fine where they are.
            let newTypeID: Int64?
            if let newQuery, newQuery.kind == .standard {
                newTypeID = try? appDatabase.fetchTypeID(instanceID: newQuery.instanceID)
            } else {
                newTypeID = nil
            }
            Task { @MainActor in
                studyModeState.currentTypeID = newTypeID
            }
            reloadShiftOverlayData(for: newQuery)
        }
        .onChange(of: editInstanceWindowState.latestSaveNonce) { _, _ in
            scheduleLiveRefresh()
        }
        .onChange(of: addInstanceWindowState.latestAddNonce) { _, _ in
            scheduleLiveRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .memorDidChangeDatabase)) { _ in
            scheduleLiveRefresh()
        }
        .onChange(of: studyModeState.editTypeRequestNonce) { _, _ in
            performEditType()
        }
        .onDisappear {
            studyModeState.currentTypeID = nil
        }
    }

    // The flash bar itself: 4pt capsule straddling the divider, spanning the
    // pressed button's width. Opacity follows 1 − t² exactly (TimelineView
    // recomputes it per frame — no approximated animation curve), and the
    // flash state clears shortly after the second elapses.
    @ViewBuilder
    private var ratingFlashOverlay: some View {
        if let flash = ratingFlash {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSince(flash.startDate)
                let opacity = max(0.0, 1.0 - t * t)
                Capsule()
                    .fill(flash.color)
                    .frame(width: flash.buttonFrame.width, height: 4)
                    // The response bar's LIVE top edge (the divider line sits
                    // immediately above it): the flash's bottom edge lands
                    // exactly on the divider, covering the line and rising
                    // into the query area — never dipping into the response
                    // bar, even if the layout shifts under the fade.
                    .offset(x: flash.buttonFrame.minX, y: bottomBarFrame.minY - 4)
                    .opacity(opacity)
            }
            .allowsHitTesting(false)
            .task(id: flash.id) {
                try? await Task.sleep(for: .seconds(1.05))
                if ratingFlash?.id == flash.id {
                    ratingFlash = nil
                }
            }
        }
    }

    @ViewBuilder
    private func queryContent(for currentQuery: StudyQuery) -> some View {
        let pointMapPayload = currentQuery.kind == .pointMap ? currentQuery.pointMapPayload : nil
        let boundaryMapPayload = currentQuery.kind == .boundaryMap ? currentQuery.boundaryMapPayload : nil
        let showsMap = pointMapPayload != nil || boundaryMapPayload != nil
        ZStack {
            // The web view stays MOUNTED through map queries — hidden under the map,
            // showing a blank page — instead of being swapped out for the map view.
            // Unmounting the session's only WKWebView destroys its page, and WebKit
            // then terminates the WebContent process outright (its process cache has
            // no capacity for apps that don't swap processes on navigation), so every
            // return to an HTML query paid a fresh process spawn plus the
            // blank-until-commit gap: 553 spawns in one 25-hour session (2026-10-02).
            // renderedQuestionHTML/renderedAnswerHTML are "" for map queries, so the
            // kept view loads a blank page, which also silences any audio the previous
            // query left playing — what unmounting used to do. `isObscured` hides the
            // NSView itself (no tracking-area/cursor events, no first responder); the
            // SwiftUI modifiers below are belt and braces on top of that.
            QueryHTMLView(
                html: isAnswerRevealed ? renderedAnswerHTML : renderedQuestionHTML,
                onInstanceLinkActivated: { instanceID in
                    queryPreviewWindowState.requestOpenFirstQuery(instanceID: instanceID)
                    openWindow(id: "query-preview")
                },
                onQueryLinkActivated: { instanceID, queryTypeID in
                    queryPreviewWindowState.requestOpen(instanceID: instanceID, queryTypeID: queryTypeID)
                    openWindow(id: "query-preview")
                },
                isObscured: showsMap,
                contextMenuCustomizer: { menu in
                    // Either side of the query: the submenu is built fresh
                    // on each right-click, so it reflects the presets and the
                    // last-used option as they stand.
                    menu.addItem(.separator())
                    menu.addItem(makeQuickGraphMenuItem(graphSettings: graphSettings, onChoose: openQuickGraph))
                },
                playFirstAudioRequestID: playFirstAudioRequestID
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(showsMap ? 0 : 1)
            .allowsHitTesting(!showsMap)
            .accessibilityHidden(showsMap)

            if let payload = pointMapPayload {
                PointMapQueryView(
                    payload: payload,
                    revealName: isAnswerRevealed,
                    locatorPulseID: pointMapLocatorPulseID,
                    onAnswerSelected: { revealAnswerIfPossible() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let payload = boundaryMapPayload {
                BoundaryMapQueryView(
                    payload: payload,
                    revealName: isAnswerRevealed,
                    showFinder: showBoundaryFinder,
                    onAnswerSelected: { revealAnswerIfPossible() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func revealControls(for currentQuery: StudyQuery) -> some View {
        let isReverseMap = currentQuery.isReverse
            && (currentQuery.kind == .pointMap || currentQuery.kind == .boundaryMap)
        VStack(spacing: 12) {
            HStack(spacing: 20) {
                Text("\(greenQueries.count)")
                    .foregroundStyle(.green)
                    .underline(greenQueries.contains(where: { $0.id == currentQuery.id }))
                Text("\(redQueries.count)")
                    .foregroundStyle(.red)
                    .underline(redQueries.contains(where: { $0.id == currentQuery.id }))
                Text("\(blueQueries.count)")
                    .foregroundStyle(.blue)
                    .underline(blueQueries.contains(where: { $0.id == currentQuery.id }))
            }
            .font(.headline)

            if isReverseMap {
                Text("Click the location on the map")
                    .foregroundStyle(.secondary)
            } else {
                Button("Reveal Answer (\(shortcutSettings.binding(for: .studyRevealOrGood).displayString))") {
                    revealAnswerIfPossible()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    /// The session streak at the trailing edge of the response bar. Hidden
    /// entirely at 0 — the badge only appears once a run is going.
    @ViewBuilder
    private var streakLabel: some View {
        if streak > 0 {
            StreakBadgeView(streak: streak)
                .padding(.trailing, 12)
                .accessibilityLabel("Streak: \(streak)")
        }
    }

    /// The current query's EFFECTIVE priority at the leading edge of the
    /// response bar, mirroring the streak badge: same edge inset and a frame
    /// as wide as the badge, so the two sit symmetrically about the controls.
    @ViewBuilder
    private var currentPriorityLabel: some View {
        if let currentQuery, !isCompleted {
            PriorityBadge(priority: currentQuery.priority, font: .headline.monospacedDigit())
                .frame(width: StreakBadgeView.sideLength)
                .padding(.leading, 12)
                .help("This query's priority: the higher of its own priority and its instance's.")
                .accessibilityLabel("Priority: \(currentQuery.priority)")
        }
    }

    private func revealAnswerIfPossible() {
        guard currentQuery != nil, !isAnswerRevealed, !isCompleted else { return }
        isAnswerRevealed = true
        pendingUndo = .revealAnswer
    }

    // MARK: - Shift overlay

    private func showsShiftOverlay(for query: StudyQuery) -> Bool {
        showShiftOverlay && query.kind != .boundaryMap
    }

    /// The query type rows to show for the current query. Before the reveal
    /// a row named after one of the instance's own relationships (a partner,
    /// a held office) stays hidden — its name could give an answer away, the
    /// reason a collection must be marked visible-before-answer to show then
    /// — except the current query's own row, which the header already names.
    private func shownQueryTypeToggles(for query: StudyQuery) -> [QueryTypeToggle] {
        guard !isAnswerRevealed else { return queryTypeToggles }
        let currentTarget = query.queryTarget
        return queryTypeToggles.filter { !$0.nameRevealsRelations || $0.target == currentTarget }
    }

    /// The overlay's two lists for `query`'s instance, read fresh from the
    /// database: its collections and its query types with their enablement.
    /// Runs on every change of the current query and after every live
    /// refresh, so a toggle here, a save in the instance editor and an MCP
    /// write all show.
    private func reloadShiftOverlayData(for query: StudyQuery?) {
        guard let query else {
            overlayCollectionNames = []
            allCollectionNames = []
            queryTypeToggles = []
            return
        }
        overlayCollectionNames = (try? appDatabase.fetchVisibleBeforeAnswerCollectionNames(instanceID: query.instanceID)) ?? []
        allCollectionNames = (try? appDatabase.fetchAllCollectionNames(instanceID: query.instanceID)) ?? []
        queryTypeToggles = (try? appDatabase.fetchQueryTypeToggles(for: query)) ?? []
    }

    /// A row of the query type list was clicked (its checkbox or its name):
    /// flip that query's enablement in the database — disabling deletes the
    /// query and its progress, as unchecking it in the instance editor does
    /// — then rebuild the session from the database at once. The refresh
    /// drops a disabled query from the pools, replacing it with a newly
    /// selected one when it is the query on screen; brings an enabled one in
    /// when the stack matches it; and reloads the list. Like every live
    /// refresh it drops the pending undo.
    private func toggleQueryType(_ toggle: QueryTypeToggle) {
        let isEnabled = !toggle.isEnabled
        do {
            try appDatabase.setQueryEnabled(isEnabled, target: toggle.target)
            // The checkbox answers the click now; the refresh confirms it.
            if let index = queryTypeToggles.firstIndex(where: { $0.id == toggle.id }) {
                queryTypeToggles[index].isEnabled = isEnabled
            }
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
        } catch {
            // Nothing was written; the refresh redraws the list as stored.
        }
        Task { await refreshStudySessionLive() }
    }

    /// Edit Type (⌘⇧T / Instances menu): exits Study mode and opens the Type
    /// detail page for the current instance's type. Does nothing on map queries
    /// (built-in types have no detail page).
    private func performEditType() {
        guard let typeID = studyModeState.currentTypeID else { return }
        // Exit first: a quick-study exit selects the Stacks tab, which would
        // otherwise clobber the Types-tab navigation below.
        onExit()
        navigationState.navigateToTypeDetail(typeID: typeID)
    }

    /// Set Instance Priority (⌘/ by default): the editor's priority popup,
    /// centered over the study view, for the current instance once the answer
    /// shows — Object and Person queries only; a map query's instance is the
    /// map, left to its editor. It opens on the instance's OWN priority (the
    /// checkmark; the response bar's badge shows the effective one). Picking
    /// writes the instance priority, posts memorDidChangeDatabase for the
    /// pages, and reloads the pools so every query of the instance carries its
    /// new effective priority (that badge and the header's top due priority
    /// included) — like any live refresh, that drops the pending undo. The
    /// popup's keys: 1–9/0 pick, ↑/↓ + Return, Escape or ⌘/ again closes
    /// (StudyModeKeyCommandHandler, which otherwise stands down while it shows).
    private func presentInstancePriorityPopup(centeredOver anchorView: NSView) {
        guard let currentQuery, isAnswerRevealed, !isCompleted, currentQuery.kind == .standard else { return }
        let instanceID = currentQuery.instanceID
        let currentPriority = (try? appDatabase.fetchInstancePriority(instanceID: instanceID)) ?? QUERY_PRIORITY_DEFAULT
        PriorityPopupController.shared.present(centeredOver: anchorView, currentPriority: currentPriority) { priority in
            do {
                try appDatabase.setInstancePriority(instanceIDs: [instanceID], priority: priority)
            } catch {
                errorMessage = "Failed to set the instance priority."
                return
            }
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
            Task { await refreshStudySessionLive() }
        }
    }

    private func performUndo() {
        guard let undo = pendingUndo else { return }
        pendingUndo = nil

        switch undo {
        case .revealAnswer:
            guard currentQuery != nil, isAnswerRevealed, !isCompleted else { return }
            isAnswerRevealed = false

        case .responseRating(
            let previousQuery,
            let previousRenderedQuestionHTML,
            let previousRenderedAnswerHTML,
            let previousProjectedIntervals,
            let previousBlueQueries,
            let previousRedQueries,
            let previousGreenQueries,
            let previousOverlayCollectionNames,
            let previousAllCollectionNames,
            let previousStreak,
            let originalInterval,
            let originalLastAnsweredTimestamp,
            let originalQueryState
        ):
            do {
                if previousQuery.kind == .pointMap, let attachmentID = previousQuery.pointMapPayload?.attachmentID {
                    try appDatabase.revertPointMapStudyResponse(
                        attachmentID: attachmentID,
                        originalInterval: originalInterval,
                        originalLastAnsweredTimestamp: originalLastAnsweredTimestamp,
                        originalQueryState: originalQueryState,
                        isReverse: previousQuery.isReverse
                    )
                } else if previousQuery.kind == .boundaryMap, let attachmentID = previousQuery.boundaryMapPayload?.attachmentID {
                    try appDatabase.revertBoundaryMapStudyResponse(
                        attachmentID: attachmentID,
                        originalInterval: originalInterval,
                        originalLastAnsweredTimestamp: originalLastAnsweredTimestamp,
                        originalQueryState: originalQueryState,
                        isReverse: previousQuery.isReverse
                    )
                } else if let personKind = previousQuery.personQueryKind {
                    try appDatabase.revertPersonStudyResponse(
                        instanceID: previousQuery.instanceID,
                        kind: personKind,
                        partnershipID: previousQuery.personPartnershipID,
                        officeID: previousQuery.personOfficeID,
                        originalInterval: originalInterval,
                        originalLastAnsweredTimestamp: originalLastAnsweredTimestamp,
                        originalQueryState: originalQueryState
                    )
                } else {
                    try appDatabase.revertStudyResponse(
                        instanceID: previousQuery.instanceID,
                        queryTypeID: previousQuery.queryTypeID,
                        originalInterval: originalInterval,
                        originalLastAnsweredTimestamp: originalLastAnsweredTimestamp,
                        originalQueryState: originalQueryState
                    )
                }
            } catch {
                errorMessage = "Failed to undo."
                return
            }

            // The query on screen was only glimpsed — remember it so the next
            // advance re-shows it (nil when the rating completed the session
            // and ⌘Z came from the congratulations screen). Recorded only
            // after a successful revert: a failed undo leaves the glimpsed
            // query current, where a stale peek would wrongly repeat it.
            peekedNextQueryID = currentQuery?.id
            // Restoring an already-seen query is not an advance: no locator
            // pulse (the next real advance issues a fresh id and pulses).
            pointMapLocatorPulseID = nil

            blueQueries = previousBlueQueries
            redQueries = previousRedQueries
            greenQueries = previousGreenQueries
            currentQuery = previousQuery
            renderedQuestionHTML = previousRenderedQuestionHTML
            renderedAnswerHTML = previousRenderedAnswerHTML
            projectedIntervalsByRating = previousProjectedIntervals
            isAnswerRevealed = true
            isCompleted = false
            overlayCollectionNames = previousOverlayCollectionNames
            allCollectionNames = previousAllCollectionNames
            streak = previousStreak
            errorMessage = nil
        }
    }

    @MainActor
    private func loadStudySession() async {
        RatingSounds.prewarm()
        do {
            let buckets = try appDatabase.fetchStudyQueryBuckets(forStackSearch: stack.search)
            blueQueries = buckets.blueQueries
            redQueries = buckets.redQueries
            greenQueries = buckets.greenQueries
            pendingUndo = nil
            peekedNextQueryID = nil
            // A fresh session starts at 0 (refreshStudySessionLive, a
            // mid-session data refresh, deliberately leaves it alone).
            streak = 0
            await loadNextQuery()
        } catch {
            currentQuery = nil
            blueQueries = []
            redQueries = []
            greenQueries = []
            projectedIntervalsByRating = [:]
            renderedQuestionHTML = ""
            renderedAnswerHTML = ""
            isAnswerRevealed = false
            isCompleted = false
            pendingUndo = nil
            peekedNextQueryID = nil
            pointMapLocatorPulseID = nil
            streak = 0
            errorMessage = "Failed to load study mode."
        }
    }

    private func scheduleLiveRefresh() {
        liveRefreshTask?.cancel()
        liveRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await refreshStudySessionLive()
        }
    }

    @MainActor
    private func refreshStudySessionLive() async {
        do {
            let buckets = try appDatabase.fetchStudyQueryBuckets(forStackSearch: stack.search)
            blueQueries = buckets.blueQueries
            redQueries = buckets.redQueries
            greenQueries = buckets.greenQueries
            pendingUndo = nil

            let allQueries = buckets.blueQueries + buckets.redQueries + buckets.greenQueries
            if let previousID = currentQuery?.id,
               let refreshed = allQueries.first(where: { $0.id == previousID }) {
                currentQuery = try appDatabase.resolvingMapGeometry(for: refreshed)
                projectedIntervalsByRating = makeProjectedIntervals(for: refreshed)
                if refreshed.kind == .pointMap || refreshed.kind == .boundaryMap {
                    renderedQuestionHTML = ""
                    renderedAnswerHTML = ""
                } else {
                    renderedQuestionHTML = try buildRenderedQuestionHTML(appDatabase: appDatabase, query: refreshed)
                    renderedAnswerHTML = try buildRenderedAnswerHTML(appDatabase: appDatabase, query: refreshed)
                }
            } else if currentQuery != nil {
                isAnswerRevealed = false
                await loadNextQuery()
            }

            if currentQuery == nil && !allQueries.isEmpty {
                isCompleted = false
                isAnswerRevealed = false
                await loadNextQuery()
            }
        } catch {
            // Silent — keep showing the previous state rather than wiping the session.
        }
        // Whatever changed may have touched the current instance's collections
        // or query enablement; an unchanged current query fires no onChange.
        reloadShiftOverlayData(for: currentQuery)
    }

    @MainActor
    private func loadNextQuery(nowTimestamp: Int64? = nil) async {
        let selectionTimestamp = nowTimestamp ?? Int64(Date().timeIntervalSince1970)

        // A peeked query (glimpsed, then ⌘Z'd away) preempts normal selection,
        // even over overdue reds — but never over a higher priority: it is
        // honored only while no selectable query outranks it. One-shot:
        // consumed whether or not it is still in the pools (live refreshes
        // drop queries deleted or disabled mid-session, in which case
        // selection just proceeds normally).
        let peekedQuery = peekedNextQueryID.flatMap { peekedID in
            (redQueries + blueQueries + greenQueries).first { $0.id == peekedID }
        }
        peekedNextQueryID = nil

        let nextQuery: StudyQuery?
        if let peekedQuery,
           peekedQuery.priority >= (selectableQueries(nowTimestamp: selectionTimestamp).topPriority ?? peekedQuery.priority) {
            nextQuery = peekedQuery
        } else {
            nextQuery = selectNextQuery(nowTimestamp: selectionTimestamp)
        }

        guard let nextQuery else {
            currentQuery = nil
            projectedIntervalsByRating = [:]
            renderedQuestionHTML = ""
            renderedAnswerHTML = ""
            isAnswerRevealed = false
            isCompleted = true
            pointMapLocatorPulseID = nil
            errorMessage = nil
            return
        }

        do {
            // Pool map queries carry no geometry; fill it for this one only.
            currentQuery = try appDatabase.resolvingMapGeometry(for: nextQuery)
            projectedIntervalsByRating = makeProjectedIntervals(for: nextQuery)
            if nextQuery.kind == .pointMap || nextQuery.kind == .boundaryMap {
                renderedQuestionHTML = ""
                renderedAnswerHTML = ""
            } else {
                renderedQuestionHTML = try buildRenderedQuestionHTML(appDatabase: appDatabase, query: nextQuery)
                renderedAnswerHTML = try buildRenderedAnswerHTML(appDatabase: appDatabase, query: nextQuery)
            }
            // Every advance to a PointMap query pulses the locator rings once
            // — a fresh id even when the same point comes straight back (the
            // last red query in a session), and after ⌘Z re-advances to it.
            pointMapLocatorPulseID = nextQuery.kind == .pointMap ? UUID() : nil
            isAnswerRevealed = false
            isCompleted = false
            errorMessage = nil
        } catch {
            currentQuery = nil
            projectedIntervalsByRating = [:]
            renderedQuestionHTML = ""
            renderedAnswerHTML = ""
            isCompleted = false
            pointMapLocatorPulseID = nil
            errorMessage = "Failed to load study mode."
        }
    }

    @MainActor
    private func submit(_ rating: StudyResponseRating) async {
        guard let currentQuery else { return }
        // The reveal gate at the call sites is checked at key-event time, but
        // the rating runs in a detached Task: a burst of presses can queue
        // several submits behind one passed gate check, and the later ones
        // would rate the NEXT, never-revealed query sight-unseen (submit ends
        // by advancing and clearing isAnswerRevealed). Re-check here — every
        // caller requires a revealed answer (the rating buttons only exist
        // post-reveal).
        guard isAnswerRevealed else { return }
        let previousStreak = streak
        // Flash the pressed rating's bar over the divider (replacing any
        // still-fading bar from the previous response outright), advance the
        // streak, and play the rating's sound — the streak jackpot replaces
        // it on every multiple of 5. All optimistic, like the flash always
        // was; ⌘Z restores the streak from the undo snapshot.
        if let buttonFrame = ratingButtonFrames[rating] {
            ratingFlash = RatingFlash(
                color: Self.ratingColor(rating),
                buttonFrame: buttonFrame
            )
        }
        streak = rating == .again ? 0 : previousStreak + 1
        RatingSounds.play(rating, streak: streak, previousStreak: previousStreak)
        let answeredAtTimestamp = Int64(Date().timeIntervalSince1970)

        let isPointMap = currentQuery.kind == .pointMap
        let isBoundaryMap = currentQuery.kind == .boundaryMap
        let pointAttachmentID = currentQuery.pointMapPayload?.attachmentID ?? 0
        let attachmentID = currentQuery.boundaryMapPayload?.attachmentID ?? 0

        let savedUndo = StudyUndoAction.responseRating(
            previousQuery: currentQuery,
            previousRenderedQuestionHTML: renderedQuestionHTML,
            previousRenderedAnswerHTML: renderedAnswerHTML,
            previousProjectedIntervals: projectedIntervalsByRating,
            previousBlueQueries: blueQueries,
            previousRedQueries: redQueries,
            previousGreenQueries: greenQueries,
            previousOverlayCollectionNames: overlayCollectionNames,
            previousAllCollectionNames: allCollectionNames,
            previousStreak: previousStreak,
            originalInterval: currentQuery.interval,
            originalLastAnsweredTimestamp: currentQuery.lastAnsweredTimestamp,
            originalQueryState: currentQuery.queryState
        )

        do {
            let updatedInterval = projectedIntervalsByRating[rating] ?? currentQuery.interval
            let outcome: StudyResponseOutcome
            if isPointMap {
                outcome = try appDatabase.applyPointMapStudyResponse(
                    attachmentID: pointAttachmentID,
                    rating: rating,
                    answeredAtTimestamp: answeredAtTimestamp,
                    overrideInterval: updatedInterval,
                    isReverse: currentQuery.isReverse
                )
            } else if isBoundaryMap {
                outcome = try appDatabase.applyBoundaryMapStudyResponse(
                    attachmentID: attachmentID,
                    rating: rating,
                    answeredAtTimestamp: answeredAtTimestamp,
                    overrideInterval: updatedInterval,
                    isReverse: currentQuery.isReverse
                )
            } else if let personKind = currentQuery.personQueryKind {
                outcome = try appDatabase.applyPersonStudyResponse(
                    instanceID: currentQuery.instanceID,
                    kind: personKind,
                    partnershipID: currentQuery.personPartnershipID,
                    officeID: currentQuery.personOfficeID,
                    rating: rating,
                    answeredAtTimestamp: answeredAtTimestamp,
                    overrideInterval: updatedInterval
                )
            } else {
                outcome = try appDatabase.applyStudyResponse(
                    instanceID: currentQuery.instanceID,
                    queryTypeID: currentQuery.queryTypeID,
                    rating: rating,
                    answeredAtTimestamp: answeredAtTimestamp,
                    overrideInterval: updatedInterval
                )
            }
            updateStudyPools(
                for: currentQuery,
                outcome: outcome,
                answeredAtTimestamp: answeredAtTimestamp
            )
            await loadNextQuery(nowTimestamp: answeredAtTimestamp)
            pendingUndo = savedUndo
        } catch {
            errorMessage = "Failed to record study response."
            // If the response failed because the card no longer exists (e.g. a
            // person_query row deleted mid-session by an edit), rebuilding from
            // the DB drops it from the pools instead of leaving the session
            // stuck re-erroring on the same card. A transient failure keeps the
            // card (and the banner) so the user can simply re-rate.
            await refreshStudySessionLive()
        }
    }

    private func makeProjectedIntervals(for query: StudyQuery) -> [StudyResponseRating: Int64] {
        var intervals: [StudyResponseRating: Int64] = [:]
        for rating in StudyResponseRating.allCases {
            let raw = studyResponseOutcome(
                currentState: query.queryState,
                currentInterval: query.interval,
                rating: rating
            ).newInterval
            if let maxInterval = query.maxInterval {
                intervals[rating] = min(raw, maxInterval)
            } else {
                intervals[rating] = raw
            }
        }
        return intervals
    }

    private static func isOverdue(_ query: StudyQuery, nowTimestamp: Int64) -> Bool {
        guard let lastAnsweredTimestamp = query.lastAnsweredTimestamp else { return false }
        return lastAnsweredTimestamp + query.interval < nowTimestamp
    }

    /// The queries Study may show right now: overdue reds plus every blue and
    /// green — or, when none of those exist, every red (the fallback that
    /// keeps a session of only not-yet-due reds moving). `topPriority` is the
    /// highest effective priority among them (nil when there are none).
    private func selectableQueries(nowTimestamp: Int64) -> (overdueReds: [StudyQuery], blues: [StudyQuery], greens: [StudyQuery], fallbackReds: [StudyQuery], topPriority: Int?) {
        let overdueReds = redQueries.filter { Self.isOverdue($0, nowTimestamp: nowTimestamp) }
        let fallbackReds = (overdueReds.isEmpty && blueQueries.isEmpty && greenQueries.isEmpty) ? redQueries : []
        let topPriority = (overdueReds + blueQueries + greenQueries + fallbackReds).map(\.priority).max()
        return (overdueReds, blueQueries, greenQueries, fallbackReds, topPriority)
    }

    /// Priority first: only the selectable queries at the highest effective
    /// priority compete. Within that tier the classic order applies — the
    /// most-overdue red (random among ties), else a uniformly random blue or
    /// green, else (fallback) a random red, preferring one other than the
    /// query just shown.
    private func selectNextQuery(nowTimestamp: Int64) -> StudyQuery? {
        let selectable = selectableQueries(nowTimestamp: nowTimestamp)
        guard let topPriority = selectable.topPriority else { return nil }
        func inTopTier(_ queries: [StudyQuery]) -> [StudyQuery] {
            queries.filter { $0.priority == topPriority }
        }

        if let overdueRedQuery = selectMostOverdueQuery(from: inTopTier(selectable.overdueReds)) {
            return overdueRedQuery
        }
        if let blueOrGreenQuery = (inTopTier(selectable.blues) + inTopTier(selectable.greens)).randomElement() {
            return blueOrGreenQuery
        }
        let fallbackReds = inTopTier(selectable.fallbackReds)
        let previousID = currentQuery?.id
        let preferredRed = fallbackReds.filter { $0.id != previousID }
        return preferredRed.randomElement() ?? fallbackReds.randomElement()
    }

    private func selectMostOverdueQuery(from overdueQueries: [StudyQuery]) -> StudyQuery? {
        guard let minimumDueTimestamp = overdueQueries.compactMap({ query in
            query.lastAnsweredTimestamp.map { $0 + query.interval }
        }).min() else {
            return nil
        }

        let tiedQueries = overdueQueries.filter { query in
            guard let lastAnsweredTimestamp = query.lastAnsweredTimestamp else { return false }
            return lastAnsweredTimestamp + query.interval == minimumDueTimestamp
        }
        return tiedQueries.randomElement()
    }

    private func updateStudyPools(
        for query: StudyQuery,
        outcome: StudyResponseOutcome,
        answeredAtTimestamp: Int64
    ) {
        let queryID = query.id
        blueQueries.removeAll { $0.id == queryID }
        redQueries.removeAll { $0.id == queryID }
        greenQueries.removeAll { $0.id == queryID }

        guard outcome.newState == .zero || outcome.newState == .one else { return }

        redQueries.append(
            query.withStudyOutcome(
                interval: outcome.newInterval,
                lastAnsweredTimestamp: answeredAtTimestamp,
                queryState: outcome.newState
            )
        )
    }
}

private struct StudyQueryHeaderBar: View {
    let query: StudyQuery
    let topDuePriority: (priority: Int, count: Int)?

    var body: some View {
        HStack(spacing: 0) {
            Text(query.typeName)
                .foregroundStyle(.blue)

            Text(":")
                .foregroundStyle(.primary)
                .padding(.horizontal, 4)

            if query.kind == .pointMap, let payload = query.pointMapPayload {
                Text(payload.instanceTitle)
                    .foregroundStyle(Color(nsColor: .systemYellow))
            } else if query.kind == .boundaryMap, let payload = query.boundaryMapPayload {
                Text(payload.instanceTitle)
                    .foregroundStyle(Color(nsColor: .systemYellow))
            } else {
                Text(query.queryTypeName)
                    .foregroundStyle(Color(nsColor: .magenta))
            }

            Spacer(minLength: 0)

            if let topDuePriority {
                HStack(spacing: 6) {
                    Text("Top due priority:")
                        .foregroundStyle(.secondary)
                    PriorityBadge(priority: topDuePriority.priority)
                    Text("(\(topDuePriority.count))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .help("The highest priority among this session's due queries, and (in parentheses) how many due queries have that priority. Study always shows a query at this priority first.")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// The Shift overlay's right-hand list: one chip per query type of the
/// current instance, its checkbox right of the name. The whole chip is the
/// click target, so clicking the name toggles too. The current query's own
/// row is set in semibold — unchecking that one replaces the query on screen.
private struct StudyQueryTypeToggleList: View {
    let toggles: [QueryTypeToggle]
    let currentTarget: QueryTarget
    let onToggle: (QueryTypeToggle) -> Void

    var body: some View {
        // Centered at its natural height while that fits; a list taller than
        // the study view (a Person with many partners and offices) scrolls
        // instead of running off both ends.
        ViewThatFits(in: .vertical) {
            rows
            ScrollView {
                rows.padding(.vertical, 8)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var rows: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(toggles) { toggle in
                Button {
                    onToggle(toggle)
                } label: {
                    HStack(spacing: 8) {
                        Text(toggle.name)
                            .fontWeight(toggle.target == currentTarget ? .semibold : .regular)
                        Image(systemName: toggle.isEnabled ? "checkmark.square.fill" : "square")
                            .foregroundStyle(toggle.isEnabled ? Color.accentColor : Color.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.thinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                // The pointing hand over the whole chip, name and checkbox alike.
                .pointerStyle(.link)
                .help(toggle.isEnabled
                    ? "Disable this query for this instance. Its progress is discarded."
                    : "Enable this query for this instance.")
                .accessibilityLabel(toggle.name)
                .accessibilityValue(toggle.isEnabled ? "Enabled" : "Disabled")
            }
        }
    }
}

private struct StudyResponseButton: View {
    let title: String
    let intervalLabel: String
    let color: Color
    let isClampedToMax: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if isClampedToMax {
                    Text(intervalLabel)
                        .foregroundStyle(Color(nsColor: .systemYellow))
                } else {
                    Text(intervalLabel)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)

            Button(action: action) {
                Text(title)
                    .fontWeight(.medium)
                    .foregroundStyle(.black)
                    .frame(minWidth: 76)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(color)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
        .frame(minWidth: 76)
    }
}

// MARK: - Quick Graph

extension StudyModeView {
    /// Opens the Quick Graph window on the current instance with the option,
    /// which becomes the last-used one. (The context menu's submenu is the
    /// shared `makeQuickGraphMenuItem`, Windows/QuickGraphWindowView.swift.)
    fileprivate func openQuickGraph(_ selection: QuickGraphSelection) {
        guard let currentQuery else { return }
        graphSettings.recordQuickGraphUse(selection)
        quickGraphWindowState.requestOpen(instanceID: currentQuery.instanceID, selection: selection)
        openWindow(id: "quick-graph")
    }
}

private struct StudyModeKeyCommandHandler: NSViewRepresentable {
    let shortcutSettings: ShortcutSettings
    let onEscape: () -> Void
    let onSpace: () -> Void
    let onUndo: () -> Void
    let onResponse: (StudyResponseRating) -> Void
    let onShiftDown: () -> Void
    let onEditInstance: () -> Void
    let onEditType: () -> Void
    let onDuplicateInstance: () -> Void
    let onPlayAudio: () -> Void
    let onQuickGraph: () -> Void
    /// Passed this handler's view — the study view's full-size background —
    /// for centering the priority popup over it.
    let onSetInstancePriority: (NSView) -> Void
    let onArrowLinkShortcut: (LinkShortcutKey) -> Bool

    func makeNSView(context: Context) -> KeyCommandHandlingView {
        let view = KeyCommandHandlingView()
        view.shortcutSettings = shortcutSettings
        view.onEscape = onEscape
        view.onSpace = onSpace
        view.onUndo = onUndo
        view.onResponse = onResponse
        view.onShiftDown = onShiftDown
        view.onEditInstance = onEditInstance
        view.onEditType = onEditType
        view.onDuplicateInstance = onDuplicateInstance
        view.onPlayAudio = onPlayAudio
        view.onQuickGraph = onQuickGraph
        view.onSetInstancePriority = onSetInstancePriority
        view.onArrowLinkShortcut = onArrowLinkShortcut
        return view
    }

    func updateNSView(_ nsView: KeyCommandHandlingView, context: Context) {
        nsView.shortcutSettings = shortcutSettings
        nsView.onEscape = onEscape
        nsView.onSpace = onSpace
        nsView.onUndo = onUndo
        nsView.onResponse = onResponse
        nsView.onShiftDown = onShiftDown
        nsView.onEditInstance = onEditInstance
        nsView.onEditType = onEditType
        nsView.onDuplicateInstance = onDuplicateInstance
        nsView.onPlayAudio = onPlayAudio
        nsView.onQuickGraph = onQuickGraph
        nsView.onSetInstancePriority = onSetInstancePriority
        nsView.onArrowLinkShortcut = onArrowLinkShortcut
    }

    final class KeyCommandHandlingView: NSView {
        var shortcutSettings: ShortcutSettings?
        var onEscape: (() -> Void)?
        var onSpace: (() -> Void)?
        var onUndo: (() -> Void)?
        var onResponse: ((StudyResponseRating) -> Void)?
        var onShiftDown: (() -> Void)?
        var onEditInstance: (() -> Void)?
        var onEditType: (() -> Void)?
        var onDuplicateInstance: (() -> Void)?
        var onPlayAudio: (() -> Void)?
        var onQuickGraph: (() -> Void)?
        var onSetInstancePriority: ((NSView) -> Void)?
        var onArrowLinkShortcut: ((LinkShortcutKey) -> Bool)?

        private var keyDownMonitor: Any?
        private var flagsMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()

            if window == nil {
                removeMonitors()
                // Study left by a key or menu command with the priority list up
                // (a click would have closed it): don't strand it over the window.
                PriorityPopupController.shared.dismissIfPresented(anchoredTo: self)
            } else {
                installMonitorsIfNeeded()
            }
        }

        deinit {
            removeMonitors()
        }

        /// Whether AppKit would deliver `event` to this view's window: the event's
        /// own window, else the key window, else the main window (an event can
        /// carry no window — one dequeued just after its window closed, say).
        /// Claiming a key only when its destination is our window keeps this
        /// monitor and AppKit in agreement about who gets a keystroke. On
        /// 2026-10-02 a study ⌘Z slipped past the stricter `event.window ===
        /// self.window` test with this monitor installed and the study view in
        /// the main window; AppKit then handed it to Edit › Undo, which popped a
        /// stale text-view entry off the main window's undo manager and crashed.
        private func targetsOwnWindow(_ event: NSEvent) -> Bool {
            guard let window else { return false }
            let destination = event.window ?? NSApp.keyWindow ?? NSApp.mainWindow
            return destination === window
        }

        private func installMonitorsIfNeeded() {
            if keyDownMonitor == nil {
                keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, self.targetsOwnWindow(event) else {
                        return event
                    }

                    // The Set Instance Priority popup owns the keyboard while it
                    // shows. This monitor sees keys before the popup's (installed
                    // later), so it closes the popup on Escape and ⌘/ itself —
                    // Escape would otherwise exit Study — and passes everything
                    // else on: the popup reads the rating digits as priorities.
                    if PriorityPopupController.shared.isPresented {
                        let closesPopup = event.keyCode == 53
                            || self.shortcutSettings?.binding(for: .studySetInstancePriority).matches(event) == true
                        guard closesPopup else { return event }
                        if !event.isARepeat {
                            PriorityPopupController.shared.dismiss()
                        }
                        return nil
                    }

                    // A held key auto-repeats its keyDown, and acting on the
                    // repeats machine-guns the action — a held Space alternates
                    // reveal/Good, re-rating the same query many times a second.
                    // Swallow repeats of every key this monitor owns (same match
                    // checks as below, actions disabled) and pass the rest on.
                    if event.isARepeat {
                        if event.keyCode == 53 { return nil }
                        if let settings = self.shortcutSettings {
                            let ownedActions: [ShortcutAction] = [
                                .studyRevealOrGood, .studyRatingAgain, .studyRatingHard,
                                .studyRatingGood, .studyRatingEasy, .studyUndo,
                                .studyEditInstance, .studyEditType, .studyDuplicateInstance,
                                .studyPlayAudio, .studyQuickGraph, .studySetInstancePriority,
                            ]
                            if ownedActions.contains(where: { settings.binding(for: $0).matches(event) }) {
                                return nil
                            }
                        }
                        let repeatArrowFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                            .subtracting([.numericPad, .function])
                        if repeatArrowFlags.isEmpty, LinkShortcutKey.fromKeyCode(event.keyCode) != nil {
                            return nil
                        }
                        return event
                    }

                    // Escape stays hard-coded (non-customizable per design).
                    if event.keyCode == 53 {
                        self.onEscape?()
                        return nil
                    }

                    guard let settings = self.shortcutSettings else { return event }

                    if settings.binding(for: .studyRevealOrGood).matches(event) {
                        self.onSpace?()
                        return nil
                    }
                    if settings.binding(for: .studyRatingAgain).matches(event) {
                        self.onResponse?(.again)
                        return nil
                    }
                    if settings.binding(for: .studyRatingHard).matches(event) {
                        self.onResponse?(.hard)
                        return nil
                    }
                    if settings.binding(for: .studyRatingGood).matches(event) {
                        self.onResponse?(.good)
                        return nil
                    }
                    if settings.binding(for: .studyRatingEasy).matches(event) {
                        self.onResponse?(.easy)
                        return nil
                    }
                    if settings.binding(for: .studyUndo).matches(event) {
                        self.onUndo?()
                        return nil
                    }
                    if settings.binding(for: .studyEditInstance).matches(event) {
                        self.onEditInstance?()
                        return nil
                    }
                    if settings.binding(for: .studyEditType).matches(event) {
                        self.onEditType?()
                        return nil
                    }
                    if settings.binding(for: .studyDuplicateInstance).matches(event) {
                        self.onDuplicateInstance?()
                        return nil
                    }
                    if settings.binding(for: .studyPlayAudio).matches(event) {
                        self.onPlayAudio?()
                        return nil
                    }
                    if settings.binding(for: .studyQuickGraph).matches(event) {
                        self.onQuickGraph?()
                        return nil
                    }
                    if settings.binding(for: .studySetInstancePriority).matches(event) {
                        self.onSetInstancePriority?(self)
                        return nil
                    }

                    // Plain left/right arrow -> instance link shortcuts (post-reveal).
                    let arrowFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                        .subtracting([.numericPad, .function])
                    if arrowFlags.isEmpty, let key = LinkShortcutKey.fromKeyCode(event.keyCode),
                       self.onArrowLinkShortcut?(key) == true {
                        return nil
                    }

                    return event
                }
            }

            if flagsMonitor == nil {
                flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                    guard let self, self.targetsOwnWindow(event) else {
                        return event
                    }
                    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    if flags == .shift {
                        self.onShiftDown?()
                    }
                    return event
                }
            }
        }

        private func removeMonitors() {
            if let m = keyDownMonitor {
                NSEvent.removeMonitor(m)
                keyDownMonitor = nil
            }
            if let m = flagsMonitor {
                NSEvent.removeMonitor(m)
                flagsMonitor = nil
            }
        }
    }
}
