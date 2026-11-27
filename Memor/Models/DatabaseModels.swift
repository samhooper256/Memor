//
//  DatabaseModels.swift
//  Memor
//
//  Plain-data structs and enums returned by AppDatabase.
//

import CoreLocation
import Foundation
import GRDB

nonisolated let POINTMAP_TYPE_NAME = "PointMap"
nonisolated let BOUNDARYMAP_TYPE_NAME = "BoundaryMap"
nonisolated let PERSON_TYPE_NAME = "Person"

/// The separator between a parent type's name and an extension's own name in
/// the extension's canonical name ("Parent.name"). Type and extension names
/// may not contain it.
nonisolated let TYPE_EXTENSION_NAME_SEPARATOR: Character = "."

struct FlashcardType: Identifiable, FetchableRecord, Decodable, Hashable {
    let id: Int64
    /// The CANONICAL name: a type's own name, or "Parent.name" for a type
    /// extension. It is what every list shows and what `type:` / `qt:` match.
    let name: String
    let description: String
    /// The type's OWN CSS. An extension's instances render with the parent's
    /// CSS followed by this (see `AppDatabase.fetchEffectiveTypeCSS`).
    let css: String
    let isBuiltin: Bool
    /// Instances of exactly this type — a parent's count leaves out its
    /// extensions' instances.
    let instanceCount: Int
    /// The Instances sidebar's pin: pinned types list first there.
    var isPinned: Bool = false
    /// A type extension's parent type; nil for an ordinary type.
    var parentTypeID: Int64? = nil
    /// A type extension's own name (the part after the period); nil for an
    /// ordinary type.
    var extensionName: String? = nil
    /// Whether instances of this type are people: the built-in Person type
    /// or an extension of it.
    var isPerson: Bool = false

    /// A type extension: an extended version of `parentTypeID`'s type, with
    /// its own additional fields, query types and CSS.
    var isExtension: Bool { parentTypeID != nil }

    /// The name without the parent prefix — what a rename edits.
    var ownName: String { extensionName ?? name }
}

// Per-instance marker size for a PointMap. Medium == the historical fixed size.
// highlightedDiameter (answer/hover) is 1.5x normal, matching the original 12/18.
enum PointMapPointSize: String, Codable, CaseIterable, Hashable {
    case small
    case medium
    case large

    var normalDiameter: CGFloat {
        switch self {
        case .small: return 8
        case .medium: return 12
        case .large: return 18
        }
    }

    var highlightedDiameter: CGFloat {
        switch self {
        case .small: return 12
        case .medium: return 18
        case .large: return 27
        }
    }

    var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }
}

struct PointMapInstance: Hashable {
    let instanceID: Int64
    let title: String
    let description: String
    let defaultCenterLat: Double
    let defaultCenterLng: Double
    let defaultZoom: Double
    let showAllPointsInQuestion: Bool
    var pointSize: PointMapPointSize = .medium
}

/// A point's shared, editable properties — the same on every PointMap
/// instance that shows the point. `name`, `description` and `source` are HTML
/// like a field value; `hint` is plain text.
struct PointProperties: Hashable {
    var name: String
    var hint: String = ""
    var latitude: Double
    var longitude: Double
    /// Not shown in Study or the Query Preview (yet).
    var description: String = ""
    var source: String = ""
}

/// A point of the library (`point` table): an app-wide entity that exists
/// apart from the PointMap instances showing it. `id` is the point's OWN id —
/// never a `PointMapPoint.id`, which is an attachment's.
struct LibraryPoint: Identifiable, Hashable {
    let id: Int64
    var properties: PointProperties
}

/// One PointMap instance a point is in.
struct PointMapUsage: Hashable {
    let instanceID: Int64
    let attachmentID: Int64
    let title: String
}

/// A library point with the PointMap instances it is in — a row of the
/// Manage Points list and of the Add Point picker.
struct PointLibraryRow: Identifiable, Hashable {
    let point: LibraryPoint
    let pointMaps: [PointMapUsage]

    var id: Int64 { point.id }
}

/// A point as one PointMap instance shows it. `id` is the ATTACHMENT id
/// (`pointmap_attachment.id`) — "this point in this PointMap", the id links,
/// study and query targets use — and `pointID` the library point's own id.
struct PointMapPoint: Identifiable, Hashable {
    let id: Int64
    let instanceID: Int64
    let pointID: Int64
    let name: String
    let latitude: Double
    let longitude: Double
    var forwardEnabled: Bool = true
    var reverseEnabled: Bool = false
    var forwardInterval: Int64 = 0
    var reverseInterval: Int64 = 0
    // Each direction's stored query priority (meaningful only while enabled).
    var forwardPriority: Int = QUERY_PRIORITY_DEFAULT
    var reversePriority: Int = QUERY_PRIORITY_DEFAULT
    // Pre-reveal hint shown for Forward point queries in Study mode (default blank).
    var hint: String = ""
}

struct PointMapInstanceWithPoints: Hashable {
    let instance: PointMapInstance
    let points: [PointMapPoint]
    let boundaryIDs: [Int64]
}

/// One row of the move-points picker: a PointMap instance's id and title.
struct PointMapInstanceListItem: Identifiable, Hashable {
    let id: Int64
    let title: String
}

struct BoundaryMapInstance: Hashable {
    let instanceID: Int64
    let title: String
    let description: String
    let defaultCenterLat: Double
    let defaultCenterLng: Double
    let defaultZoom: Double
    let showAllBoundariesInQuestion: Bool
}

struct BoundaryMapAttachedBoundary: Identifiable, Hashable {
    let id: Int64
    let instanceID: Int64
    let boundaryID: Int64
    // A display copy of the boundary's app-wide name; the editor patches it
    // after an in-editor rename.
    var name: String
    var forwardEnabled: Bool = true
    var reverseEnabled: Bool = false
    // Each direction's stored query priority (meaningful only while enabled).
    var forwardPriority: Int = QUERY_PRIORITY_DEFAULT
    var reversePriority: Int = QUERY_PRIORITY_DEFAULT
}

struct BoundaryMapInstanceWithBoundaries: Hashable {
    let instance: BoundaryMapInstance
    let attachments: [BoundaryMapAttachedBoundary]
}

// The kind of a field on an Object type. `text` is a free-text field;
// `boolean` is a checkbox stored as the text "0"/"1" in the type{N} table.
// `sex` is the built-in Person type's Male/Female selector, stored as the
// literal string "Male" or "Female" (so {{Sex}} renders as-is); it is
// seed-only — users cannot create sex fields. A field's kind is fixed at
// creation time and cannot be changed afterward.
enum FieldKind: String, Codable, Hashable {
    case text
    case boolean
    case sex
}

struct TypeField: Identifiable, FetchableRecord, Decodable {
    let id: Int64
    let typeID: Int64
    let name: String
    let fieldIndex: Int
    let fieldDisplayIndex: Int
    let isPrimary: Bool
    let fieldType: FieldKind
    // Built-in Person fields (Sex/TimePeriod/DisplayName): cannot be renamed or deleted.
    let isProtected: Bool

    init(
        id: Int64,
        typeID: Int64,
        name: String,
        fieldIndex: Int,
        fieldDisplayIndex: Int,
        isPrimary: Bool = false,
        fieldType: FieldKind = .text,
        isProtected: Bool = false
    ) {
        self.id = id
        self.typeID = typeID
        self.name = name
        self.fieldIndex = fieldIndex
        self.fieldDisplayIndex = fieldDisplayIndex
        self.isPrimary = isPrimary
        self.fieldType = fieldType
        self.isProtected = isProtected
    }

    // Lenient: a missing, NULL or unrecognized isPrimary / fieldType /
    // isProtected reads as false / .text / false. (Every field list comes from
    // AppDatabase.fetchTypeFields, which projects all three.)
    enum CodingKeys: String, CodingKey {
        case id, typeID, name, fieldIndex, fieldDisplayIndex, isPrimary, fieldType, isProtected
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int64.self, forKey: .id)
        typeID = try c.decode(Int64.self, forKey: .typeID)
        name = try c.decode(String.self, forKey: .name)
        fieldIndex = try c.decode(Int.self, forKey: .fieldIndex)
        fieldDisplayIndex = try c.decode(Int.self, forKey: .fieldDisplayIndex)
        isPrimary = (try? c.decodeIfPresent(Bool.self, forKey: .isPrimary)) ?? false
        fieldType = (try? c.decodeIfPresent(FieldKind.self, forKey: .fieldType)) ?? .text
        isProtected = (try? c.decodeIfPresent(Bool.self, forKey: .isProtected)) ?? false
    }
}

struct QueryType: Identifiable, FetchableRecord, Decodable {
    let id: Int64
    let typeID: Int64
    let name: String
    let questionHTML: String
    let answerHTML: String
}

struct Collection: Identifiable, FetchableRecord, Decodable, Hashable {
    let id: Int64
    let name: String
    let description: String
    let visibleBeforeAnswer: Bool
    let instanceCount: Int
    /// Joining this collection raises an instance's priority to this value
    /// (never lowers it).
    let defaultPriority: Int
}

/// A collection plus how many instances of some given set it holds.
struct CollectionMembershipCount: Identifiable, Hashable {
    let id: Int64
    let name: String
    let memberCount: Int
}

struct CollectionChecklistItem: Identifiable, Hashable {
    let id: Int64
    let name: String
    let isPinned: Bool
}

struct ImageFolderAccess: Identifiable, FetchableRecord, Decodable, Hashable {
    let id: Int64
    let path: String
}

struct Stack: Identifiable, FetchableRecord, Decodable, Hashable {
    let id: Int64
    let name: String
    let search: String
    let description: String
    let isPinned: Bool
    let blueQueryCount: Int
    let redQueryCount: Int
    let greenQueryCount: Int
    let magentaQueryCount: Int
}

struct CollectionInstanceSummary: Identifiable, Hashable {
    let id: Int64
    let displayValue: String
    /// The Collection detail page's duplicate item says "without relationship
    /// links" for a Person.
    let isPerson: Bool
}

struct InstanceSearchSection: Identifiable, Hashable {
    let typeID: Int64
    /// The canonical type name ("Parent.name" for a type extension).
    let typeName: String
    let instances: [InstanceSearchResult]
    /// The Person type or an extension of it.
    var isPerson: Bool = false

    var id: Int64 { typeID }
}

struct InstanceSearchResult: Identifiable, Hashable {
    let id: Int64
    let displayValue: String
}

struct QuerySearchSection: Identifiable, Hashable {
    let typeID: Int64
    /// The canonical type name ("Parent.name" for a type extension).
    let typeName: String
    let queries: [QuerySearchResult]
    /// The Person type or an extension of it.
    var isPerson: Bool = false

    var id: Int64 { typeID }
}

struct QuerySearchResult: Identifiable, Hashable {
    let instanceID: Int64
    let queryTypeID: Int64
    let displayValue: String
    let queryTypeName: String
    // Map queries only: distinguishes a point/boundary's forward query from its
    // reverse query. Standard queries are always forward. Included in `id` so the
    // two directions are distinct, selectable rows.
    var isReverse: Bool = false
    // Built-in Person queries only (queryTypeID is 0 for them). The kind
    // disambiguates the discriminator: childrenWith rows carry a partnership
    // id, office rows an office id, all other kinds neither.
    var personKind: PersonQueryKind? = nil
    var personPartnershipID: Int64? = nil
    var personOfficeID: Int64? = nil

    var id: String {
        if let personKind {
            return "p:\(instanceID):\(personKind.rawValue):\(personPartnershipID ?? personOfficeID ?? 0)"
        }
        return "\(instanceID):\(queryTypeID):\(isReverse ? "r" : "f")"
    }
}

enum MapElementKind: String, Hashable {
    case point
    case boundary
}

struct MapElementSearchSection: Identifiable, Hashable {
    let typeID: Int64
    let typeName: String
    let elements: [MapElementSearchResult]

    var id: Int64 { typeID }
}

struct MapElementSearchResult: Identifiable, Hashable {
    let instanceID: Int64
    let elementID: Int64       // the PointMap or BoundaryMap attachment id
    let displayValue: String   // instance title
    let elementName: String    // point/boundary name
    let kind: MapElementKind

    var id: String { "\(instanceID):\(elementID):\(kind.rawValue)" }
}

enum QueryTargetKind: Hashable {
    case standard   // `query` table, by (instance_id, query_type_id)
    case point      // `pointmap_query`, by (attachment_id, is_reverse)
    case boundary   // `boundarymap_query`, by (attachment_id, is_reverse)
    case person     // `person_query`, by (instance_id, personKind, personPartnershipID, personOfficeID)
}

// Identifies a single studyable query (a specific direction for map queries) so
// it can be reset or disabled. `queryTypeID` is a query_type id for standard
// queries, an attachment id for points and for boundaries, or 0 for
// built-in Person queries (which are keyed by personKind plus the kind's
// discriminator: personPartnershipID for childrenWith, personOfficeID for office).
struct QueryTarget: Hashable {
    let instanceID: Int64
    let queryTypeID: Int64
    let isReverse: Bool
    let kind: QueryTargetKind
    var personKind: PersonQueryKind? = nil
    var personPartnershipID: Int64? = nil
    var personOfficeID: Int64? = nil
}

/// One row of Study mode's Shift list of query types: a query the shown
/// instance could have — a user query type, a Person built-in, or (on a
/// PointMap query) one direction of the shown point — and whether it is
/// enabled.
struct QueryTypeToggle: Identifiable, Hashable {
    let target: QueryTarget
    let name: String
    var isEnabled: Bool
    /// The name is built from the instance's own relationships — a partner
    /// ("Children with Alice") or a held office — so showing it before the
    /// answer could give another query's answer away.
    var nameRevealsRelations = false

    var id: QueryTarget { target }
}

struct TypeInstancesPageData {
    let displayFieldName: String
    let queryTypes: [QueryType]
    var rows: [TypeInstancesPageRow]
}

struct TypeInstancesPageRow: Identifiable, Hashable {
    let id: Int64
    let displayValue: String
    let enabledQueryTypeIDs: Set<Int64>
}

struct InstanceEditorData: Hashable {
    let instanceID: Int64
    let typeID: Int64
    let fieldValuesByFieldID: [Int64: String]
    let enabledQueryTypeIDs: Set<Int64>
    let maxInterval: Int64?
}

// Per-query SRS state for one instance, used by the MCP get_instance tool.
struct QuerySRSInfo: Hashable {
    let queryTypeID: Int64
    let interval: Int64
    let queryState: QueryState
    let lastAnsweredTimestamp: Int64?
    let maxInterval: Int64?
}

nonisolated struct StackQueryCounts: Hashable {
    let blueQueryCount: Int
    let redQueryCount: Int
    let greenQueryCount: Int
    let magentaQueryCount: Int
    /// Highest effective priority among the DUE (blue/red/green) queries —
    /// the set a Study session loads. nil when nothing is due.
    var maxDuePriority: Int? = nil
}

// Everything the Stacks page shows after a refresh, computed in one database
// round trip. A nil counts value means that stack's search failed to parse or
// validate.
nonisolated struct StacksRefreshData {
    let queryCountsByStackID: [Int64: StackQueryCounts?]
    let lastUpdatedTimestamp: Date
    let averageQueryInterval: Double?
}

enum StudyResponseRating: CaseIterable, Hashable {
    case again
    case hard
    case good
    case easy
}

enum StudyQueryKind: Hashable {
    case standard
    case pointMap
    case boundaryMap
}

struct PointMapStudyPayload: Hashable {
    /// The queried point's ATTACHMENT in this PointMap (`pointmap_attachment.id`,
    /// what `points[].id` holds too) — not the library point's id. 0 when a
    /// preview highlights no point.
    let attachmentID: Int64
    let pointName: String
    let instanceTitle: String
    let points: [PointMapPoint]
    let defaultCenterLat: Double
    let defaultCenterLng: Double
    let defaultZoom: Double
    let showAllPointsInQuestion: Bool
    var showHighlight: Bool = true
    // Overlay boundaries. Study pools carry this EMPTY (parsing every due
    // instance's geometry up front was the session-start stall);
    // `AppDatabase.resolvingMapGeometry` fills it for the query about to be
    // shown. Previews fill it eagerly.
    var boundaries: [BoundaryGeometry] = []
    var isReverse: Bool = false
    // The answer point's hint, shown before reveal on Forward queries (default blank).
    var hint: String = ""
    // Per-instance marker size for rendering the points on the map.
    var pointSize: PointMapPointSize = .medium
}

struct BoundaryMapStudyPayload: Hashable {
    let attachmentID: Int64
    let boundaryID: Int64
    let boundaryName: String
    let instanceTitle: String
    // Every attached boundary's geometry. Study pools carry this EMPTY;
    // `AppDatabase.resolvingMapGeometry` fills it for the query about to be
    // shown (see PointMapStudyPayload.boundaries). Previews fill it eagerly.
    var geometries: [BoundaryGeometry]
    /// Boundaries with at least one enabled query (forward or reverse). Only
    /// these are clickable candidates during a reverse question — query-less
    /// boundaries behave like empty map (no hover tint, clicks pan).
    var queryableBoundaryIDs: Set<Int64> = []
    let defaultCenterLat: Double
    let defaultCenterLng: Double
    let defaultZoom: Double
    let showAllBoundariesInQuestion: Bool
    var showHighlight: Bool = true
    var isReverse: Bool = false
}

struct BoundarySet: Identifiable, Hashable {
    let id: Int64
    let name: String
    let isBuiltin: Bool
    let createdAt: Int64
    let boundaryCount: Int
    /// The points (coordinate pairs) in all of the set's boundaries together
    /// — summed from `boundary_point_count`.
    var pointCount: Int = 0
}

// The border color a boundary renders with when it is not the current query's
// highlighted boundary. A property of the boundary itself (stored on the
// `boundary` row), so the same boundary shows the same color on every PointMap
// and BoundaryMap instance it appears on.
enum BoundaryColor: String, Codable, Hashable, CaseIterable {
    case red
    case blue

    var displayName: String {
        switch self {
        case .red: return "Red"
        case .blue: return "Blue"
        }
    }
}

struct Boundary: Identifiable, Hashable {
    let id: Int64
    let boundarySetID: Int64
    let name: String
    let color: BoundaryColor
}

struct BoundaryWithSet: Identifiable, Hashable {
    let boundary: Boundary
    let setName: String
    let isBuiltin: Bool

    var id: Int64 { boundary.id }
}

struct ParsedMultiPolygon: Hashable {
    // Outer index = polygon; next index = ring (0 = outer, 1+ = holes); innermost = coordinate list.
    let rings: [[[Coordinate]]]

    struct Coordinate: Hashable {
        let latitude: Double
        let longitude: Double

        var clLocation: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }
}

struct BoundaryGeometry: Identifiable, Hashable {
    let id: Int64
    let name: String
    let geometry: ParsedMultiPolygon
    let color: BoundaryColor
}

struct StudyQuery: Identifiable, Hashable {
    let instanceID: Int64
    let queryTypeID: Int64
    let interval: Int64
    let maxInterval: Int64?
    let lastAnsweredTimestamp: Int64?
    let queryState: QueryState
    let typeName: String
    let queryTypeName: String
    let questionHTML: String
    let answerHTML: String
    let typeCSS: String
    let fieldValuesByName: [String: String]
    // Names of the instance's boolean fields, so the template renderer can map
    // {{Name}} → "true"/"false" and {{Name:bit}} → "1"/"0". Empty for map queries.
    var booleanFieldNames: Set<String> = []
    var kind: StudyQueryKind = .standard
    var pointMapPayload: PointMapStudyPayload? = nil
    var boundaryMapPayload: BoundaryMapStudyPayload? = nil
    // Map queries only: distinguishes a point/boundary's forward card from its
    // reverse card. Standard queries are always forward. Included in `id` so the
    // two directions are distinct cards for study selection, undo, and dedup.
    var isReverse: Bool = false
    // Built-in Person queries: non-nil kind identifies them (the
    // question/answer HTML is computed from relationship/office data at
    // assembly time; `kind` stays .standard so rendering flows through
    // QueryHTMLView). personPartnershipID is set exactly for .childrenWith,
    // personOfficeID exactly for .office. queryTypeID is 0.
    var personQueryKind: PersonQueryKind? = nil
    var personPartnershipID: Int64? = nil
    var personOfficeID: Int64? = nil
    // EFFECTIVE study priority: max(the query's own priority, its instance's).
    // Set by the Study bucket loaders; previews leave the default.
    var priority: Int = QUERY_PRIORITY_DEFAULT
    // Whether the instance is a person — of the built-in Person type or an
    // extension of it (whose `typeName` is "Person.name").
    var isPerson: Bool = false

    var id: String {
        if let personQueryKind {
            return "p:\(instanceID):\(personQueryKind.rawValue):\(personPartnershipID ?? personOfficeID ?? 0)"
        }
        return "\(instanceID):\(queryTypeID):\(isReverse ? "r" : "f")"
    }

    /// The instance's row id, or nil for an Add-mode draft preview (whose
    /// `instanceID` is the placeholder 0 — real row ids start at 1).
    var persistedInstanceID: Int64? {
        instanceID == 0 ? nil : instanceID
    }

    /// This query as the enable/disable/reset APIs address it. (For a map
    /// query `queryTypeID` already is the point/attachment id.)
    var queryTarget: QueryTarget {
        if let personQueryKind {
            return QueryTarget(
                instanceID: instanceID,
                queryTypeID: 0,
                isReverse: false,
                kind: .person,
                personKind: personQueryKind,
                personPartnershipID: personPartnershipID,
                personOfficeID: personOfficeID
            )
        }
        let targetKind: QueryTargetKind
        switch kind {
        case .standard: targetKind = .standard
        case .pointMap: targetKind = .point
        case .boundaryMap: targetKind = .boundary
        }
        return QueryTarget(instanceID: instanceID, queryTypeID: queryTypeID, isReverse: isReverse, kind: targetKind)
    }

    func withFieldValues(_ newFieldValuesByName: [String: String]) -> StudyQuery {
        StudyQuery(
            instanceID: instanceID,
            queryTypeID: queryTypeID,
            interval: interval,
            maxInterval: maxInterval,
            lastAnsweredTimestamp: lastAnsweredTimestamp,
            queryState: queryState,
            typeName: typeName,
            queryTypeName: queryTypeName,
            questionHTML: questionHTML,
            answerHTML: answerHTML,
            typeCSS: typeCSS,
            fieldValuesByName: newFieldValuesByName,
            booleanFieldNames: booleanFieldNames,
            kind: kind,
            pointMapPayload: pointMapPayload,
            boundaryMapPayload: boundaryMapPayload,
            isReverse: isReverse,
            personQueryKind: personQueryKind,
            personPartnershipID: personPartnershipID,
            personOfficeID: personOfficeID,
            priority: priority,
            isPerson: isPerson
        )
    }

    /// Copy with updated SRS fields after a study response. Carries every other
    /// field so pool re-insertion can't silently drop newer optional fields
    /// (a memberwise copy once dropped personQueryKind, converting a Person
    /// card into a broken standard card; personOfficeID is equally load-bearing,
    /// and a dropped priority would silently demote the query in selection).
    func withStudyOutcome(
        interval: Int64,
        lastAnsweredTimestamp: Int64?,
        queryState: QueryState
    ) -> StudyQuery {
        StudyQuery(
            instanceID: instanceID,
            queryTypeID: queryTypeID,
            interval: interval,
            maxInterval: maxInterval,
            lastAnsweredTimestamp: lastAnsweredTimestamp,
            queryState: queryState,
            typeName: typeName,
            queryTypeName: queryTypeName,
            questionHTML: questionHTML,
            answerHTML: answerHTML,
            typeCSS: typeCSS,
            fieldValuesByName: fieldValuesByName,
            booleanFieldNames: booleanFieldNames,
            kind: kind,
            pointMapPayload: pointMapPayload,
            boundaryMapPayload: boundaryMapPayload,
            isReverse: isReverse,
            personQueryKind: personQueryKind,
            personPartnershipID: personPartnershipID,
            personOfficeID: personOfficeID,
            priority: priority,
            isPerson: isPerson
        )
    }

    /// Copy with the PointMap payload's overlay boundaries filled in (Study
    /// pools carry them empty — see `AppDatabase.resolvingMapGeometry`).
    /// Every other field is carried over; a query without that payload is
    /// returned unchanged.
    func withPointMapBoundaries(_ boundaries: [BoundaryGeometry]) -> StudyQuery {
        var copy = self
        copy.pointMapPayload?.boundaries = boundaries
        return copy
    }

    /// Copy with the BoundaryMap payload's attached geometries filled in
    /// (the BoundaryMap counterpart of `withPointMapBoundaries`).
    func withBoundaryMapGeometries(_ geometries: [BoundaryGeometry]) -> StudyQuery {
        var copy = self
        copy.boundaryMapPayload?.geometries = geometries
        return copy
    }
}

struct StudyQueryBuckets: Hashable {
    let blueQueries: [StudyQuery]
    let redQueries: [StudyQuery]
    let greenQueries: [StudyQuery]
}

struct GraphNode: Hashable {
    let instanceID: Int64
    let label: String
}

struct GraphEdge: Hashable {
    let fromInstanceID: Int64
    let toInstanceID: Int64
}

struct GraphData: Hashable {
    let nodes: [GraphNode]
    let sourceNodeIDs: Set<Int64>
    let edges: [GraphEdge]
}

/// One `typename:fieldname` entry of the Graph tab's field filter, as typed.
nonisolated struct GraphFieldFilterEntry: Hashable {
    let typeName: String
    let fieldName: String
}
