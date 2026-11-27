//
//  InstanceEditorDraft.swift
//  Memor
//
//  Per-tab model for an in-progress (uncommitted) instance in the Add Instance window.
//  Holds all editing state that must survive window close/reopen; owned by
//  AddInstanceWindowState (add mode, one per tab) or by EditInstanceWindowView
//  (edit mode, throwaway). Property names intentionally match the editor's former
//  @State names so the view reads naturally as `draft.fieldValues` etc.
//

import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI

/// One child entry in the Person editor (partner card or ungrouped list).
/// `id` is draft-local identity for SwiftUI; `rowID` is the persisted row.
struct PersonChildEntry: Identifiable, Hashable {
    let id = UUID()
    var rowID: Int64?
    var child: PersonRef
}

/// One partner card in the Person editor. `partnershipID` is the stable
/// person_partnership row id (nil until first save).
struct PersonPartnerDraftEntry: Identifiable, Hashable {
    let id = UUID()
    var partnershipID: Int64?
    var partner: PersonRef
    var isMarried = false
    var startText = ""
    var endText = ""
    var children: [PersonChildEntry] = []
    var isChildrenQueryEnabled = false
    /// Edit-mode SRS display for the "Children with" query (nil = never seen).
    var childrenQueryInterval: Int64?
    /// The "Children with" query's own priority (written on save).
    var childrenQueryPriority = QUERY_PRIORITY_DEFAULT
}

/// One office card in the Person editor — one card per STINT (a person may
/// hold the same office multiple times, so two cards may share an officeID).
/// `holdingID` is the persisted person_office row id (nil = a brand-new stint,
/// even when another card already holds the office) and is the card's ONLY
/// stable identity; `officeID` always references an existing office row —
/// offices are created in the DB before entering a draft. Predecessors/
/// successors are peer STINTS (resolved at pick time), unresolved peer
/// instances (peer holds nothing yet — save AUTO-ADDS), or bare names.
/// isOfficeQueryEnabled/officeQueryInterval/officeQueryPriority describe the
/// office's SHARED per-office query — the load path and checklist keep every
/// card of one office in lockstep.
struct PersonOfficeDraftEntry: Identifiable, Hashable {
    let id = UUID()
    var holdingID: Int64?
    var officeID: Int64
    var officeName: String
    var whenBeganText = ""
    var whenEndedText = ""
    var noteText = ""
    var predecessors: [PersonSuccessionPeer] = []
    var successors: [PersonSuccessionPeer] = []
    var isOfficeQueryEnabled = false
    /// Edit-mode SRS display for the per-office query (nil = never seen).
    var officeQueryInterval: Int64?
    var officeQueryPriority = QUERY_PRIORITY_DEFAULT
}

/// What saving an editor draft would write, as one comparable value. Edit
/// mode captures it once the instance has loaded and compares the live draft
/// against it to tell whether closing would lose anything
/// (`InstanceEditorWindowView.hasUnsavedEdits`).
///
/// It holds exactly the save payloads' inputs. Deliberately NOT here: display
/// copies (boundary, person and office names), SRS intervals, and view state
/// (sort modes, the map camera, sticky/collapsed fields) — so an action that
/// writes through at once (a boundary rename, a due-date reset, a sticky pin)
/// or panning a map never reads as an unsaved change. **A new save input
/// belongs here too**, or closing will silently drop edits to it.
struct InstanceEditorSaveState: Equatable {
    /// A BoundaryMap attachment's directions as the save writes them. `id`
    /// is the attachment row for a saved one, the boundary for a new one;
    /// the display name is left out.
    struct Attachment: Equatable {
        let id: Int64
        let forwardEnabled: Bool
        let reverseEnabled: Bool
        let forwardPriority: Int
        let reversePriority: Int
    }

    struct PointMap: Equatable {
        var title = ""
        var description = ""
        /// Checked = the save replaces the default viewport with the current
        /// one, so the box alone counts as a change (the camera itself moves
        /// freely and is not compared).
        var appliesCurrentViewport = false
        var showAllPointsInQuestion = true
        var pointSize: PointMapPointSize = .medium
        /// Which library points the PointMap has, by point id, each with this
        /// PointMap's query settings for it — all the save writes about its
        /// points. A point's own name, hint and coordinates are written when
        /// they are edited and are not here (so editing one is never an
        /// unsaved change), and neither is the list's order.
        var points: [Int64: PointQuerySettings] = [:]
        var boundaryIDs: Set<Int64> = []
    }

    struct BoundaryMap: Equatable {
        var title = ""
        var description = ""
        var appliesCurrentViewport = false
        var showAllBoundariesInQuestion = true
        /// The saved attachments that remain (deleted ones left out).
        var keptAttachments: [Attachment] = []
        var newAttachments: [Attachment] = []
    }

    // Every kind of instance.
    var instancePriority = QUERY_PRIORITY_DEFAULT
    var collectionIDs: Set<Int64> = []

    // Object types and Person.
    /// By field id, normalized as saving stores them.
    var fieldValues: [Int64: String] = [:]
    var queryTypeIDs: Set<Int64> = []
    /// The checked query types' own priorities.
    var queryPriorities: [Int64: Int] = [:]
    var maxInterval: Int64?

    // Person (and its extensions).
    var personRelations: PersonRelationsDraft?
    var personEnabledQueryKinds: Set<PersonQueryKind> = []
    /// The enabled standalone kinds' own priorities.
    var personQueryPriorities: [PersonQueryKind: Int] = [:]

    var pointMap: PointMap?
    var boundaryMap: BoundaryMap?
}

final class InstanceEditorDraft: ObservableObject, Identifiable {
    let id = UUID()

    // MARK: Load requests (consumed by the editor's load path)

    /// Type to select on first load, resolved against the fetched type list.
    @Published var initialTypeID: Int64?
    /// When set, the editor loads this instance's values as a duplicate, then clears it.
    @Published var pendingDuplicateSourceInstanceID: Int64?

    // MARK: Type metadata mirrored from the editor so the draft can compute
    // isDirty/tabTitle without access to the window-level `types` list.

    @Published var selectedTypeIsPointMap = false
    @Published var selectedTypeIsBoundaryMap = false
    @Published var selectedTypeIsPerson = false
    @Published var selectedTypeName: String?

    // MARK: Core editing state

    @Published var selectedTypeID: Int64?
    @Published var loadedTypeID: Int64?
    @Published var loadedInstanceID: Int64?
    @Published var fields: [TypeField] = []
    @Published var queryTypes: [QueryType] = []
    @Published var selectedQueryTypeIDs: Set<Int64> = []
    @Published var queryIntervalsByQueryTypeID: [Int64: Int64] = [:]
    /// Each user query type's own priority (absent = the default). Written on
    /// save for the checked query types only.
    @Published var queryPrioritiesByQueryTypeID: [Int64: Int] = [:]
    /// The instance's own priority (written on save, every type). It only
    /// RAISES its queries' effective priority — never written into them.
    @Published var instancePriority: Int = QUERY_PRIORITY_DEFAULT
    @Published var fieldValues: [Int64: String] = [:]
    @Published var selectedCollectionIDs: Set<Int64> = []
    @Published var stickyFieldIDs: Set<Int64> = []
    /// Fields whose editors render as just the header bar (display preference,
    /// per type+field like stickyFieldIDs; never affects dirtiness).
    @Published var collapsedFieldIDs: Set<Int64> = []
    @Published var maxIntervalText: String = ""

    // MARK: Person relationship state

    @Published var personMother: PersonRef?
    @Published var personFather: PersonRef?
    @Published var personAdoptiveMother: PersonRef?
    @Published var personAdoptiveFather: PersonRef?
    @Published var personPartners: [PersonPartnerDraftEntry] = []
    @Published var personUngroupedChildren: [PersonChildEntry] = []
    @Published var personOffices: [PersonOfficeDraftEntry] = []
    /// Enabled standalone built-in query kinds (childrenWith enablement lives
    /// on each partner entry; per-office enablement on each office entry).
    @Published var personEnabledQueryKinds: Set<PersonQueryKind> = []
    /// Edit-mode SRS display for the standalone kinds (nil interval = never seen).
    @Published var personQueryIntervalsByKind: [PersonQueryKind: Int64] = [:]
    /// The standalone kinds' own priorities (absent = the default).
    @Published var personQueryPrioritiesByKind: [PersonQueryKind: Int] = [:]
    /// Display names + sexes for every instance referenced by the slots (chips,
    /// same-sex child blocking). Grows as the picker adds people.
    @Published var personDisplayNamesByID: [Int64: String] = [:]
    @Published var personSexesByID: [Int64: String] = [:]
    /// TimePeriod values for referenced instances (shown beside grouped-children
    /// chips). Grows as the picker adds people, like the maps above.
    @Published var personTimePeriodsByID: [Int64: String] = [:]
    /// Date labels for succession-peer stints whose owner holds that office
    /// more than once (chips append them to tell two terms of one peer
    /// apart). Keyed by the peer's person_office row id; grows as the term
    /// chooser resolves picks.
    @Published var personStintLabelsByHoldingID: [Int64: String] = [:]

    /// The draft's current Sex value ("Male" unless explicitly set to "Female").
    var personSexValue: String {
        guard let sexField = fields.first(where: { $0.fieldType == .sex }) else { return "Male" }
        return fieldValues[sexField.id] == "Female" ? "Female" : "Male"
    }

    var hasAnyPersonRelationshipData: Bool {
        personMother != nil || personFather != nil
            || personAdoptiveMother != nil || personAdoptiveFather != nil
            || !personPartners.isEmpty || !personUngroupedChildren.isEmpty
            || !personOffices.isEmpty
    }

    func resetPersonState() {
        personMother = nil
        personFather = nil
        personAdoptiveMother = nil
        personAdoptiveFather = nil
        personPartners = []
        personUngroupedChildren = []
        personOffices = []
        personEnabledQueryKinds = []
        personQueryIntervalsByKind = [:]
        personQueryPrioritiesByKind = [:]
        personDisplayNamesByID = [:]
        personSexesByID = [:]
        personTimePeriodsByID = [:]
        personStintLabelsByHoldingID = [:]
    }

    /// The relations payload for savePersonInstance.
    func buildPersonRelationsDraft() -> PersonRelationsDraft {
        PersonRelationsDraft(
            mother: personMother,
            father: personFather,
            adoptiveMother: personAdoptiveMother,
            adoptiveFather: personAdoptiveFather,
            partners: personPartners.map { entry in
                PersonPartnerDraft(
                    partnershipID: entry.partnershipID,
                    partner: entry.partner,
                    isMarried: entry.isMarried,
                    startText: entry.startText,
                    endText: entry.endText,
                    children: entry.children.map { PersonChildDraft(rowID: $0.rowID, child: $0.child) },
                    isChildrenQueryEnabled: entry.isChildrenQueryEnabled,
                    childrenQueryPriority: entry.childrenQueryPriority
                )
            },
            ungroupedChildren: personUngroupedChildren.map {
                PersonChildDraft(rowID: $0.rowID, child: $0.child)
            },
            offices: personOffices.map { entry in
                PersonOfficeDraft(
                    personOfficeID: entry.holdingID,
                    officeID: entry.officeID,
                    whenBegan: entry.whenBeganText,
                    whenEnded: entry.whenEndedText,
                    note: entry.noteText,
                    predecessors: entry.predecessors,
                    successors: entry.successors,
                    isQueryEnabled: entry.isOfficeQueryEnabled,
                    queryPriority: entry.officeQueryPriority
                )
            }
        )
    }

    // MARK: PointMap state

    @Published var pointMapTitle: String = ""
    @Published var pointMapDescription: String = ""
    @Published var pointMapCameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90)
        )
    )
    @Published var pointMapCurrentRegion: MKCoordinateRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
        span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90)
    )
    /// The PointMap's points, in list ("creation") order: the saved ones by
    /// attachment, then the ones added since.
    @Published var pointMapEntries: [PointMapEntryDraft] = []
    /// Saved points removed in this editing session, by point id: the save
    /// detaches exactly these, and adding one back restores its entry — its
    /// attachment, and so its queries' progress, were never touched.
    @Published var pointMapRemovedEntries: [Int64: PointMapEntryDraft] = [:]
    @Published var pointMapSortMode: PointMapSortMode = .creation
    @Published var pointMapExplicitLat: String = ""
    @Published var pointMapExplicitLng: String = ""
    @Published var pointMapExplicitZoom: String = ""
    @Published var pointMapShowAllPointsInQuestion: Bool = true
    @Published var pointMapPointSize: PointMapPointSize = .medium
    @Published var pointMapApplyCurrentViewport: Bool = false
    @Published var pointMapLoadedDefaultCenterLat: Double?
    @Published var pointMapLoadedDefaultCenterLng: Double?
    @Published var pointMapLoadedDefaultZoom: Double?
    @Published var pointMapBoundaryGeometries: [BoundaryGeometry] = []
    let boundaryPickerState = BoundaryPickerState()

    // MARK: BoundaryMap state

    @Published var boundaryMapTitle: String = ""
    @Published var boundaryMapDescription: String = ""
    @Published var boundaryMapCameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90)
        )
    )
    @Published var boundaryMapCurrentRegion: MKCoordinateRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
        span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90)
    )
    @Published var boundaryMapExistingAttachments: [BoundaryMapAttachedBoundary] = []
    @Published var boundaryMapNewAttachments: [BoundaryMapAttachmentDraft] = []
    @Published var boundaryMapDeletedExistingIDs: Set<Int64> = []
    @Published var boundaryMapSortMode: BoundaryMapSortMode = .creation
    @Published var boundaryMapExplicitLat: String = ""
    @Published var boundaryMapExplicitLng: String = ""
    @Published var boundaryMapExplicitZoom: String = ""
    @Published var boundaryMapShowAllBoundariesInQuestion: Bool = true
    @Published var boundaryMapApplyCurrentViewport: Bool = false
    @Published var boundaryMapLoadedDefaultCenterLat: Double?
    @Published var boundaryMapLoadedDefaultCenterLng: Double?
    @Published var boundaryMapLoadedDefaultZoom: Double?
    @Published var boundaryMapGeometries: [BoundaryGeometry] = []
    let boundaryMapPickerState = BoundaryPickerState()

    private var cancellables: Set<AnyCancellable> = []

    init(initialTypeID: Int64? = nil, pendingDuplicateSourceInstanceID: Int64? = nil) {
        self.initialTypeID = initialTypeID
        self.pendingDuplicateSourceInstanceID = pendingDuplicateSourceInstanceID
        // The editor body and the tab bar observe only the draft, so picker-state
        // mutations must surface through the draft's objectWillChange.
        boundaryPickerState.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        boundaryMapPickerState.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// What saving this draft right now would write (see
    /// InstanceEditorSaveState). Mirrors the editor's submit paths — the
    /// PointMap, BoundaryMap, Person and plain ones — field for field; relies
    /// on the mirrored `selectedTypeIs…` flags being in sync.
    var saveState: InstanceEditorSaveState {
        var state = InstanceEditorSaveState()
        state.instancePriority = instancePriority
        state.collectionIDs = selectedCollectionIDs

        if selectedTypeIsPointMap {
            state.pointMap = InstanceEditorSaveState.PointMap(
                title: pointMapTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                description: pointMapDescription,
                appliesCurrentViewport: pointMapApplyCurrentViewport,
                showAllPointsInQuestion: pointMapShowAllPointsInQuestion,
                pointSize: pointMapPointSize,
                points: Dictionary(
                    pointMapEntries.map { ($0.pointID, $0.settings) },
                    uniquingKeysWith: { _, last in last }
                ),
                boundaryIDs: boundaryPickerState.selectedIDs
            )
            return state
        }

        if selectedTypeIsBoundaryMap {
            state.boundaryMap = InstanceEditorSaveState.BoundaryMap(
                title: boundaryMapTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                description: boundaryMapDescription,
                appliesCurrentViewport: boundaryMapApplyCurrentViewport,
                showAllBoundariesInQuestion: boundaryMapShowAllBoundariesInQuestion,
                keptAttachments: boundaryMapExistingAttachments
                    .filter { !boundaryMapDeletedExistingIDs.contains($0.id) }
                    .map { attached in
                        InstanceEditorSaveState.Attachment(
                            id: attached.id,
                            forwardEnabled: attached.forwardEnabled,
                            reverseEnabled: attached.reverseEnabled,
                            forwardPriority: attached.forwardPriority,
                            reversePriority: attached.reversePriority
                        )
                    },
                newAttachments: boundaryMapNewAttachments.map { attachment in
                    InstanceEditorSaveState.Attachment(
                        id: attachment.boundaryID,
                        forwardEnabled: attachment.forwardEnabled,
                        reverseEnabled: attachment.reverseEnabled,
                        forwardPriority: attachment.forwardPriority,
                        reversePriority: attachment.reversePriority
                    )
                }
            )
            return state
        }

        state.fieldValues = Dictionary(
            fields.map { field in
                (field.id, AppDatabase.normalizedFieldValue(fieldValues[field.id] ?? "", kind: field.fieldType))
            },
            uniquingKeysWith: { _, last in last }
        )
        state.queryTypeIDs = selectedQueryTypeIDs
        state.queryPriorities = Dictionary(
            selectedQueryTypeIDs.map { ($0, queryPrioritiesByQueryTypeID[$0] ?? QUERY_PRIORITY_DEFAULT) },
            uniquingKeysWith: { _, last in last }
        )
        state.maxInterval = Int64(maxIntervalText)
        if selectedTypeIsPerson {
            state.personRelations = buildPersonRelationsDraft()
            state.personEnabledQueryKinds = personEnabledQueryKinds
            state.personQueryPriorities = Dictionary(
                personEnabledQueryKinds.map { ($0, personQueryPrioritiesByKind[$0] ?? QUERY_PRIORITY_DEFAULT) },
                uniquingKeysWith: { _, last in last }
            )
        }
        return state
    }

    /// Whether closing this draft would lose data the user typed (add-mode
    /// dirtiness).
    var isDirty: Bool {
        if selectedTypeIsPointMap {
            // Add mode only: every point in the list is one closing the tab
            // would drop from the PointMap being drafted. (The points
            // themselves are in the library already and would stay.)
            return !pointMapEntries.isEmpty
        }
        if selectedTypeIsBoundaryMap {
            return !boundaryMapNewAttachments.isEmpty
        }
        if selectedTypeIsPerson, hasAnyPersonRelationshipData {
            return true
        }
        return fields.contains { field in
            guard !stickyFieldIDs.contains(field.id) else { return false }
            // Sex always carries a value ("Male" by default); it never makes a
            // draft dirty on its own.
            guard field.fieldType != .sex else { return false }
            let value = fieldValues[field.id] ?? ""
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Whether this draft is completely untouched and can be retargeted by an
    /// external open request (preselected type / duplication). Stricter than
    /// `!isDirty`; sticky leftovers are deliberately ignored — a tab holding only
    /// sticky values is reusable, matching post-add behavior.
    var isPristine: Bool {
        guard !isDirty else { return false }
        return selectedCollectionIDs.isEmpty
            && instancePriority == QUERY_PRIORITY_DEFAULT
            && !hasAnyPersonRelationshipData
            && maxIntervalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pointMapTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pointMapDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && boundaryPickerState.selectedIDs.isEmpty
            && boundaryMapTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && boundaryMapDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && boundaryMapPickerState.selectedIDs.isEmpty
    }

    /// Tab label: the first display field's content (raw HTML, shown as-is),
    /// condensed to one line and capped at 64 characters; "New TypeName" while empty.
    var tabTitle: String {
        let raw: String
        if selectedTypeIsPointMap {
            raw = pointMapTitle
        } else if selectedTypeIsBoundaryMap {
            raw = boundaryMapTitle
        } else if let firstField = fields.first {
            raw = fieldValues[firstField.id] ?? ""
        } else {
            raw = ""
        }
        let condensed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if condensed.isEmpty {
            guard let selectedTypeName else { return "New Instance" }
            return "New \(selectedTypeName)"
        }
        return String(condensed.prefix(64))
    }
}
