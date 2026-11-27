//
//  AppDatabase+Schema.swift
//  Memor
//
//  Schema creation, run on every launch: idempotent CREATE … IF NOT EXISTS
//  statements, seeds, and shape-guarded one-off repairs of older databases.
//

import Foundation
import GRDB

extension AppDatabase {
    static func createSchema(in dbQueue: DatabaseQueue, isNewDatabase: Bool) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS "type" (
                    id INTEGER PRIMARY KEY,
                    name TEXT,
                    description TEXT,
                    css TEXT,
                    is_builtin INTEGER NOT NULL DEFAULT 0,
                    is_pinned INTEGER NOT NULL DEFAULT 0,
                    parent_type_id INTEGER REFERENCES "type"(id)
                ) STRICT
                """)

            // Type extensions (added November 2026): a type row with a
            // parent_type_id is an EXTENSION of that type — its own `name` is
            // the part after the period of its canonical "Parent.name", its
            // `css` is applied after the parent's, and its field/query_type
            // rows are additions to the parent's. Extensions don't nest (the
            // parent is always an ordinary type or Person, never a map type
            // or another extension). An extension has NO type{N} table: its
            // instances are rows of the PARENT's table, and its fields are
            // extra columns there (field_index is unique across the parent
            // and all its extensions) — see AppDatabase+TypeExtensions.swift.
            // Self-applies to older databases; every existing type stays an
            // ordinary type.
            let typeColumns = try Row.fetchAll(db, sql: "PRAGMA table_info(\"type\")")
                .map { $0["name"] as String }
            if !typeColumns.contains("parent_type_id") {
                try db.execute(sql: """
                    ALTER TABLE "type" ADD COLUMN parent_type_id INTEGER REFERENCES "type"(id)
                    """)
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_type_parent ON "type"(parent_type_id)
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS field (
                    id INTEGER PRIMARY KEY,
                    type_id INTEGER NOT NULL REFERENCES "type"(id),
                    name TEXT,
                    field_index INTEGER,
                    field_display_index INTEGER,
                    is_primary INTEGER NOT NULL DEFAULT 0,
                    field_type TEXT NOT NULL DEFAULT 'text',
                    is_protected INTEGER NOT NULL DEFAULT 0
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS query_type (
                    id INTEGER PRIMARY KEY,
                    type_id INTEGER NOT NULL REFERENCES "type"(id),
                    name TEXT,
                    question_html TEXT,
                    answer_html TEXT
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS globals (
                    name TEXT PRIMARY KEY,
                    value TEXT
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS collection (
                    id INTEGER PRIMARY KEY,
                    name TEXT,
                    description TEXT,
                    visible_before_answer INTEGER NOT NULL DEFAULT 1,
                    default_priority INTEGER NOT NULL DEFAULT 1 CHECK (default_priority BETWEEN 1 AND 10)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS instance_id_type_id (
                    instance_id INTEGER PRIMARY KEY,
                    type_id INTEGER REFERENCES "type"(id),
                    priority INTEGER NOT NULL DEFAULT 1 CHECK (priority BETWEEN 1 AND 10)
                ) STRICT
                """)

            // A type family (a type plus its extensions) shares one type{N}
            // table, so scanning one member's instances filters that table by
            // instance_id_type_id.type_id — this index makes that a lookup.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_instance_type
                    ON instance_id_type_id(type_id)
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS instance_id_collection_id (
                    instance_id INTEGER REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    collection_id INTEGER REFERENCES collection(id) ON DELETE CASCADE
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_instance_collection_instance
                    ON instance_id_collection_id(instance_id, collection_id)
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS query (
                    instance_id INTEGER REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    query_type_id INTEGER REFERENCES query_type(id) ON DELETE CASCADE,
                    query_state INTEGER NOT NULL DEFAULT 0,
                    last_answered_timestamp INTEGER DEFAULT NULL,
                    interval INTEGER NOT NULL DEFAULT 0,
                    max_interval INTEGER DEFAULT NULL,
                    priority INTEGER NOT NULL DEFAULT 1 CHECK (priority BETWEEN 1 AND 10),
                    PRIMARY KEY (instance_id, query_type_id)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS stack (
                    id INTEGER PRIMARY KEY,
                    name TEXT,
                    search TEXT,
                    description TEXT,
                    is_pinned INTEGER NOT NULL DEFAULT 0
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS image_file (
                    id INTEGER PRIMARY KEY,
                    path TEXT UNIQUE,
                    bookmark_data BLOB
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS image_folder (
                    id INTEGER PRIMARY KEY,
                    path TEXT UNIQUE,
                    bookmark_data BLOB
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS pinned_collection (
                    type_id INTEGER NOT NULL REFERENCES "type"(id) ON DELETE CASCADE,
                    collection_id INTEGER NOT NULL REFERENCES collection(id) ON DELETE CASCADE,
                    PRIMARY KEY (type_id, collection_id)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS sticky_field (
                    type_id INTEGER NOT NULL REFERENCES "type"(id) ON DELETE CASCADE,
                    field_id INTEGER NOT NULL,
                    PRIMARY KEY (type_id, field_id)
                ) STRICT
                """)

            // Row existence == that field's editor renders collapsed (header
            // bar only) in the Add/Edit Instance windows. Per (type, field)
            // like sticky_field, so the preference survives across sessions.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS collapsed_field (
                    type_id INTEGER NOT NULL REFERENCES "type"(id) ON DELETE CASCADE,
                    field_id INTEGER NOT NULL,
                    PRIMARY KEY (type_id, field_id)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS type_query_default (
                    type_id INTEGER NOT NULL REFERENCES "type"(id) ON DELETE CASCADE,
                    query_type_id INTEGER NOT NULL REFERENCES query_type(id) ON DELETE CASCADE,
                    is_enabled INTEGER NOT NULL,
                    PRIMARY KEY (type_id, query_type_id)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS pointmap_instance (
                    instance_id INTEGER PRIMARY KEY
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    title TEXT NOT NULL DEFAULT '',
                    description TEXT NOT NULL DEFAULT '',
                    default_center_lat REAL NOT NULL DEFAULT 0,
                    default_center_lng REAL NOT NULL DEFAULT 0,
                    default_zoom REAL NOT NULL DEFAULT 2,
                    show_all_points_in_question INTEGER NOT NULL DEFAULT 1,
                    point_size TEXT NOT NULL DEFAULT 'medium'
                ) STRICT
                """)

            // A point is an app-wide entity, as a boundary is (shared points,
            // November 2026): its name, hint, coordinates, description and
            // source live here once, however many PointMap instances show it.
            // AUTOINCREMENT, unlike the other tables: a deleted id must never
            // come back, because Add Instance drafts hold point ids in memory
            // and a reused id would silently retarget them. Ids start at
            // 1,000,001 (seedPointIDSequence), clear of the attachment ids, so
            // a point id used where an attachment id belongs finds no row
            // instead of the wrong one.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS point (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL DEFAULT '',
                    hint TEXT NOT NULL DEFAULT '',
                    latitude REAL NOT NULL,
                    longitude REAL NOT NULL,
                    description TEXT NOT NULL DEFAULT '',
                    source TEXT NOT NULL DEFAULT ''
                ) STRICT
                """)

            // PointMap mirrors BoundaryMap: a pointmap_attachment is one
            // point's membership of one PointMap instance and the linkable
            // identity entity — its id is what `id:<instance>:<id>` links,
            // StudyQuery ids and QueryTargets carry — and pointmap_query holds
            // its 0, 1 or 2 first-class directional queries (a row's existence
            // == that direction being enabled). Deleting an instance removes
            // its attachments and their queries, never the points; deleting a
            // point removes it from every instance. AUTOINCREMENT so a stored
            // link can never come to mean a later attachment.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS pointmap_attachment (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    instance_id INTEGER NOT NULL
                        REFERENCES pointmap_instance(instance_id) ON DELETE CASCADE,
                    point_id INTEGER NOT NULL
                        REFERENCES point(id) ON DELETE CASCADE,
                    UNIQUE(instance_id, point_id)
                ) STRICT
                """)

            // A no-op on a database that still has the pre-shared-points
            // pointmap_query (keyed by point_id); the migration below rebuilds
            // that one.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS pointmap_query (
                \(pointMapQueryTableBody)
                ) STRICT
                """)

            try migrateLegacyPointMapPoints(db: db)
            try seedPointIDSequence(db: db)

            // After the migration: on the legacy shape there is no
            // attachment_id column to index yet. (instance_id lookups on
            // pointmap_attachment are served by its UNIQUE.)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_pointmap_attachment_point
                    ON pointmap_attachment(point_id)
                """)

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_pointmap_query_attachment
                    ON pointmap_query(attachment_id)
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS boundary_set (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    is_builtin INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS boundary (
                    id INTEGER PRIMARY KEY,
                    boundary_set_id INTEGER NOT NULL REFERENCES boundary_set(id) ON DELETE CASCADE,
                    name TEXT NOT NULL,
                    geometry_json BLOB NOT NULL,
                    color TEXT NOT NULL DEFAULT 'red'
                ) STRICT
                """)

            // The per-boundary border color ('red'/'blue', a closed Swift enum —
            // BoundaryColor) was added July 2026; self-apply to older databases.
            let boundaryColumns = try Row.fetchAll(db, sql: "PRAGMA table_info(boundary)")
                .map { $0["name"] as String }
            if !boundaryColumns.contains("color") {
                try db.execute(sql: "ALTER TABLE boundary ADD COLUMN color TEXT NOT NULL DEFAULT 'red'")
            }

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_boundary_set_id
                    ON boundary(boundary_set_id)
                """)

            // How many points (coordinate pairs, over every ring of every
            // polygon — each ring's repeated closing point included) a
            // boundary's geometry has; Manage Boundaries totals them per set
            // (added November 2026). A side table rather than a column on
            // `boundary`: a column there would sit AFTER geometry_json in the
            // row, and reading a value stored behind a blob of that size
            // means walking the blob's overflow pages — megabytes of I/O per
            // set total. Written with the boundary (insertBoundaries), gone
            // with it (cascade); the geometry never changes after upload, so
            // neither does the count.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS boundary_point_count (
                    boundary_id INTEGER PRIMARY KEY
                        REFERENCES boundary(id) ON DELETE CASCADE,
                    point_count INTEGER NOT NULL
                ) STRICT
                """)
            try backfillBoundaryPointCounts(db: db)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS pointmap_boundary (
                    instance_id INTEGER NOT NULL
                        REFERENCES pointmap_instance(instance_id) ON DELETE CASCADE,
                    boundary_id INTEGER NOT NULL
                        REFERENCES boundary(id) ON DELETE CASCADE,
                    PRIMARY KEY (instance_id, boundary_id)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS boundarymap_instance (
                    instance_id INTEGER PRIMARY KEY
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    title TEXT NOT NULL DEFAULT '',
                    description TEXT NOT NULL DEFAULT '',
                    default_center_lat REAL NOT NULL DEFAULT 0,
                    default_center_lng REAL NOT NULL DEFAULT 0,
                    default_zoom REAL NOT NULL DEFAULT 2,
                    show_all_boundaries_in_question INTEGER NOT NULL DEFAULT 1
                ) STRICT
                """)

            // BoundaryMap mirrors PointMap: a boundarymap_attachment is the
            // linkable identity entity (its id is the stable attachmentID used in
            // links/previews), and boundarymap_query holds 0/1/2 first-class
            // directional queries.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS boundarymap_attachment (
                    id INTEGER PRIMARY KEY,
                    instance_id INTEGER NOT NULL
                        REFERENCES boundarymap_instance(instance_id) ON DELETE CASCADE,
                    boundary_id INTEGER NOT NULL
                        REFERENCES boundary(id) ON DELETE CASCADE,
                    UNIQUE(instance_id, boundary_id)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS boundarymap_query (
                    id INTEGER PRIMARY KEY,
                    attachment_id INTEGER NOT NULL
                        REFERENCES boundarymap_attachment(id) ON DELETE CASCADE,
                    is_reverse INTEGER NOT NULL,
                    interval INTEGER NOT NULL DEFAULT 0,
                    last_answered_timestamp INTEGER DEFAULT NULL,
                    query_state INTEGER NOT NULL DEFAULT 0,
                    priority INTEGER NOT NULL DEFAULT 1 CHECK (priority BETWEEN 1 AND 10),
                    UNIQUE(attachment_id, is_reverse)
                ) STRICT
                """)

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_boundarymap_attachment_instance
                    ON boundarymap_attachment(instance_id)
                """)

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_boundarymap_query_attachment
                    ON boundarymap_query(attachment_id)
                """)

            // MARK: Person relationship tables
            //
            // Relationships between two Person INSTANCES are stored exactly once,
            // so both people's views agree by construction. Bare-name entries
            // (free text standing in for someone without an instance) anchor to
            // the one instance side and carry no reciprocity. Foreign keys
            // reference instance_id_type_id as CASCADE backstops only — the real
            // deletion semantics (convert references to bare names) run in Swift
            // before the generic instance delete.

            // One row per partnership "stint" (duplicates between the same two
            // people are allowed — e.g. married, divorced, remarried). is_married
            // and the freetext start/end are stored once here, so both partners'
            // views are guaranteed consistent. Each side keeps its own position
            // in its own partner list (a_order_index / b_order_index). Row ids
            // are STABLE across edits (UPDATE in place, never delete+reinsert)
            // because person_query's children_with rows anchor SRS state to them.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_partnership (
                    id INTEGER PRIMARY KEY,
                    a_id INTEGER NOT NULL
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    b_id INTEGER
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    b_bare TEXT,
                    is_married INTEGER NOT NULL DEFAULT 0,
                    start_text TEXT NOT NULL DEFAULT '',
                    end_text TEXT NOT NULL DEFAULT '',
                    a_order_index INTEGER NOT NULL DEFAULT 0,
                    b_order_index INTEGER,
                    CHECK ((b_id IS NULL) != (b_bare IS NULL)),
                    CHECK (b_id IS NULL OR b_id != a_id),
                    CHECK ((b_id IS NULL) = (b_order_index IS NULL))
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_partnership_a ON person_partnership(a_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_partnership_b ON person_partnership(b_id)
                """)

            // A child of a partnership: ONE row per grouped child, so the
            // children's order is shared between both parents by construction.
            // An instance child can be grouped at most once globally (one
            // biological mother + father).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_partnership_child (
                    id INTEGER PRIMARY KEY,
                    partnership_id INTEGER NOT NULL
                        REFERENCES person_partnership(id) ON DELETE CASCADE,
                    child_id INTEGER
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    child_bare TEXT,
                    order_index INTEGER NOT NULL DEFAULT 0,
                    CHECK ((child_id IS NULL) != (child_bare IS NULL))
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_partnership_child_unique
                    ON person_partnership_child(child_id) WHERE child_id IS NOT NULL
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_partnership_child_partnership
                    ON person_partnership_child(partnership_id)
                """)

            // The child-side canonical slots: 0-or-1 mother/father/adoptive_mother/
            // adoptive_father per child (DB-enforced by UNIQUE(child_id, role)).
            // Grouping-implied biological parents are MATERIALIZED here by the
            // save routine, so "who is C's mother" is always one indexed lookup.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_parent (
                    id INTEGER PRIMARY KEY,
                    child_id INTEGER NOT NULL
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    role TEXT NOT NULL
                        CHECK (role IN ('mother','father','adoptive_mother','adoptive_father')),
                    parent_id INTEGER
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    parent_bare TEXT,
                    CHECK ((parent_id IS NULL) != (parent_bare IS NULL)),
                    CHECK (parent_id IS NULL OR parent_id != child_id),
                    UNIQUE (child_id, role)
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_parent_parent ON person_parent(parent_id)
                """)

            // Parent-side list of UNGROUPED children (not associated with any
            // partner): holds their order plus bare-name children. For instance
            // children this is a maintained projection of person_parent
            // (invariant: a person_direct_child row exists iff the child's
            // matching person_parent row names this parent and the child is not
            // grouped under any of this parent's partnerships).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_direct_child (
                    id INTEGER PRIMARY KEY,
                    parent_id INTEGER NOT NULL
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    child_id INTEGER
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    child_bare TEXT,
                    order_index INTEGER NOT NULL DEFAULT 0,
                    CHECK ((child_id IS NULL) != (child_bare IS NULL)),
                    CHECK (child_id IS NULL OR child_id != parent_id)
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_direct_child_unique
                    ON person_direct_child(parent_id, child_id) WHERE child_id IS NOT NULL
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_direct_child_parent
                    ON person_direct_child(parent_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_direct_child_child
                    ON person_direct_child(child_id)
                """)

            // MARK: Person office tables

            // User-created offices (e.g. "U.S. President"). Names are unique
            // case-insensitively. Must be created before person_office and
            // before person_query's office_id column (FK targets).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS office (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    description TEXT NOT NULL DEFAULT ''
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_office_name_unique
                    ON office(name COLLATE NOCASE)
                """)

            // One row per office STINT: a person may hold the same office
            // multiple times (Grover Cleveland), each period with its own
            // dates, note, order slot, and succession edges. The row id is the
            // parent key for person_office_succession's holding FKs, so ids
            // are STABLE across edits (kept stints UPDATE in place, matched to
            // drafts by row id). order_index is the person's own office
            // display/study order across ALL of their stints. The definition
            // body is shared with the one-off rebuild below so the two can't
            // drift.
            let personOfficeTableBody = """
                    id INTEGER PRIMARY KEY,
                    instance_id INTEGER NOT NULL
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    office_id INTEGER NOT NULL
                        REFERENCES office(id) ON DELETE CASCADE,
                    when_began TEXT NOT NULL DEFAULT '',
                    when_ended TEXT NOT NULL DEFAULT '',
                    note TEXT NOT NULL DEFAULT '',
                    order_index INTEGER NOT NULL DEFAULT 0
                """
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_office (
                \(personOfficeTableBody)
                ) STRICT
                """)

            // One row per directed succession fact, stored ONCE (reciprocity by
            // construction, like person_partnership): "predecessor precedes
            // successor in office". Each endpoint is a specific STINT
            // (person_office row) OR a bare name (exactly one of holding/bare
            // per side); at least one side must be a stint — that side owns
            // the edge (a bare peer has no view of its own). The holding FKs
            // mean an endpoint can only exist while that exact stint exists
            // (a NULL holding id disables its FK), and deleting a stint — or,
            // transitively, its office or person — cascades exactly that
            // stint's edges; sibling stints' edges survive. (A,B) and (B,A)
            // may coexist (Cleveland/Harrison); exact duplicate edges
            // (including bare ones, via the two partial unique indexes)
            // cannot. Edges between two stints of the SAME person are blocked
            // in Swift draft validation (a person cannot be their own
            // predecessor/successor); the CHECK here only blocks a stint
            // linking to itself. The definition body is shared with the
            // one-off rebuild below so the two can't drift.
            let successionTableBody = """
                    id INTEGER PRIMARY KEY,
                    predecessor_holding_id INTEGER
                        REFERENCES person_office(id) ON DELETE CASCADE,
                    predecessor_bare TEXT,
                    successor_holding_id INTEGER
                        REFERENCES person_office(id) ON DELETE CASCADE,
                    successor_bare TEXT,
                    CHECK ((predecessor_holding_id IS NULL) != (predecessor_bare IS NULL)),
                    CHECK ((successor_holding_id IS NULL) != (successor_bare IS NULL)),
                    CHECK (predecessor_holding_id IS NOT NULL OR successor_holding_id IS NOT NULL),
                    CHECK (predecessor_holding_id != successor_holding_id),
                    UNIQUE (predecessor_holding_id, successor_holding_id)
                """
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_office_succession (
                \(successionTableBody)
                ) STRICT
                """)

            // Multi-stint holdings shipped August 2026: person_office lost its
            // UNIQUE(instance_id, office_id) and succession endpoints were
            // rekeyed from (person, office) composite FKs to person_office row
            // ids. Neither a UNIQUE nor FK/CHECK shapes can be ALTERed away,
            // so older databases rebuild both tables once, preserving BOTH
            // tables' row ids (holding ids are the new FK anchors; edges
            // render in creation order). The old succession rows are read into
            // memory and the old table dropped FIRST — with foreign keys on,
            // dropping person_office would run an implicit DELETE whose old
            // composite-FK cascade silently wipes every edge. This also
            // absorbs the July-2026 bare-endpoint rebuild: a pre-bare database
            // (NOT NULL endpoint ids, no *_bare columns) takes the same path
            // with its bare values read as NULL. Old instance endpoints map to
            // the peer's single holding of the edge's office — unique under
            // the old constraint.
            let successionColumns = try Row.fetchAll(db, sql: "PRAGMA table_info(person_office_succession)")
                .map { $0["name"] as String }
            if !successionColumns.contains("predecessor_holding_id") {
                let hasBareColumns = successionColumns.contains("predecessor_bare")
                let oldEdges = try Row.fetchAll(
                    db,
                    sql: hasBareColumns
                        ? """
                          SELECT id, office_id, predecessor_id, predecessor_bare, successor_id, successor_bare
                          FROM person_office_succession ORDER BY id
                          """
                        : """
                          SELECT id, office_id, predecessor_id, NULL AS predecessor_bare,
                                 successor_id, NULL AS successor_bare
                          FROM person_office_succession ORDER BY id
                          """
                )
                try db.execute(sql: "DROP TABLE person_office_succession")

                let personOfficeSQL = try String.fetchOne(
                    db,
                    sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'person_office'"
                ) ?? ""
                if personOfficeSQL.contains("UNIQUE") {
                    try db.execute(sql: """
                        CREATE TABLE person_office_new (
                        \(personOfficeTableBody)
                        ) STRICT
                        """)
                    try db.execute(sql: """
                        INSERT INTO person_office_new (id, instance_id, office_id, when_began, when_ended, note, order_index)
                        SELECT id, instance_id, office_id, when_began, when_ended, note, order_index FROM person_office
                        """)
                    try db.execute(sql: "DROP TABLE person_office")
                    try db.execute(sql: "ALTER TABLE person_office_new RENAME TO person_office")
                }

                try db.execute(sql: """
                    CREATE TABLE person_office_succession (
                    \(successionTableBody)
                    ) STRICT
                    """)
                for edge in oldEdges {
                    func holdingID(ofPerson personID: Int64?, officeID: Int64) throws -> Int64? {
                        guard let personID else { return nil }
                        return try Int64.fetchOne(
                            db,
                            sql: "SELECT id FROM person_office WHERE instance_id = ? AND office_id = ? ORDER BY id LIMIT 1",
                            arguments: [personID, officeID]
                        )
                    }
                    let officeID = edge["office_id"] as Int64
                    let predecessorID = edge["predecessor_id"] as Int64?
                    let successorID = edge["successor_id"] as Int64?
                    let predecessorHoldingID = try holdingID(ofPerson: predecessorID, officeID: officeID)
                    let successorHoldingID = try holdingID(ofPerson: successorID, officeID: officeID)
                    // An instance endpoint without a holding row would have
                    // violated the old composite FK; skip rather than crash
                    // the launch on an inconsistent database.
                    if predecessorID != nil && predecessorHoldingID == nil { continue }
                    if successorID != nil && successorHoldingID == nil { continue }
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO person_office_succession
                                (id, predecessor_holding_id, predecessor_bare, successor_holding_id, successor_bare)
                            VALUES (?, ?, ?, ?, ?)
                            """,
                        arguments: [
                            edge["id"] as Int64,
                            predecessorHoldingID,
                            predecessorHoldingID == nil ? edge["predecessor_bare"] as String? : nil,
                            successorHoldingID,
                            successorHoldingID == nil ? edge["successor_bare"] as String? : nil,
                        ]
                    )
                }
            }

            // person_office's old UNIQUE doubled as the (instance_id, ...)
            // lookup index; keep per-person fetches indexed explicitly.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_office_instance
                    ON person_office(instance_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_office_office
                    ON person_office(office_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_office_succession_pred_holding
                    ON person_office_succession(predecessor_holding_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_office_succession_succ_holding
                    ON person_office_succession(successor_holding_id)
                """)
            // UNIQUE treats NULLs as distinct, so the table-level UNIQUE only
            // covers stint-stint edges; these cover the two bare shapes.
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_office_succession_unique_bare_pred2
                    ON person_office_succession(successor_holding_id, predecessor_bare)
                    WHERE predecessor_holding_id IS NULL
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_office_succession_unique_bare_succ2
                    ON person_office_succession(predecessor_holding_id, successor_bare)
                    WHERE successor_holding_id IS NULL
                """)

            // Built-in Person queries (Mother/Father/Parents/Adoptive Mother/
            // Adoptive Father/Partners/Children/Children with {partner}/Full
            // Siblings/Office: {office}/All Offices). A row's existence == that
            // query being enabled for that instance (mirrors pointmap_query).
            // partnership_id is non-NULL exactly for kind = 'children_with';
            // office_id is non-NULL exactly for kind = 'office' (one row per
            // DISTINCT held office, however many stints). The kind set is a
            // closed Swift enum (PersonQueryKind) —
            // no CHECK constraint, since SQLite CHECKs can't be altered later.
            // Must be created after person_partnership and office (FK targets).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS person_query (
                    id INTEGER PRIMARY KEY,
                    instance_id INTEGER NOT NULL
                        REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    partnership_id INTEGER
                        REFERENCES person_partnership(id) ON DELETE CASCADE,
                    office_id INTEGER
                        REFERENCES office(id) ON DELETE CASCADE,
                    interval INTEGER NOT NULL DEFAULT 0,
                    last_answered_timestamp INTEGER DEFAULT NULL,
                    query_state INTEGER NOT NULL DEFAULT 0,
                    priority INTEGER NOT NULL DEFAULT 1 CHECK (priority BETWEEN 1 AND 10)
                ) STRICT
                """)
            // SQLite UNIQUE treats NULLs as distinct, so a single
            // UNIQUE(instance_id, kind, partnership_id, office_id) would allow
            // duplicate rows; three partial unique indexes cover the three row
            // shapes (INSERT OR IGNORE respects partial unique indexes).
            // (The standalone index's "2" suffix is historical.)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_query_unique_standalone2
                    ON person_query(instance_id, kind)
                    WHERE partnership_id IS NULL AND office_id IS NULL
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_query_unique_partner
                    ON person_query(instance_id, kind, partnership_id) WHERE partnership_id IS NOT NULL
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_person_query_unique_office
                    ON person_query(instance_id, kind, office_id) WHERE office_id IS NOT NULL
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_query_instance ON person_query(instance_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_query_partnership ON person_query(partnership_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_person_query_office ON person_query(office_id)
                """)

            // Study priority (1–10, default 1; added October 2026): one column
            // on the instance row and one on each of the four query tables.
            // Self-applies to older databases — every existing row lands on 1.
            for table in ["instance_id_type_id", "query", "pointmap_query", "boundarymap_query", "person_query"] {
                try addPriorityColumnIfMissing(db: db, table: table, column: "priority")
            }
            // A collection's default priority: joining the collection raises
            // an instance's priority to it (never lowers). Every existing
            // collection lands on 1, which raises nothing.
            try addPriorityColumnIfMissing(db: db, table: "collection", column: "default_priority")
            // The Instances sidebar's type pin (added October 2026): pinned
            // types list first there. Existing databases land unpinned.
            try addFlagColumnIfMissing(db: db, table: "\"type\"", column: "is_pinned")

            // Seed the built-in PointMap type (idempotent)
            let existingPointMapTypeID = try Int64.fetchOne(
                db,
                sql: """
                    SELECT id FROM "type" WHERE name = ? AND is_builtin = 1
                    """,
                arguments: [POINTMAP_TYPE_NAME]
            )
            if existingPointMapTypeID == nil {
                try db.execute(
                    sql: """
                        INSERT INTO "type" (name, css, is_builtin)
                        VALUES (?, ?, 1)
                        """,
                    arguments: [POINTMAP_TYPE_NAME, ""]
                )
            }

            // Seed the built-in BoundaryMap type (idempotent)
            let existingBoundaryMapTypeID = try Int64.fetchOne(
                db,
                sql: """
                    SELECT id FROM "type" WHERE name = ? AND is_builtin = 1
                    """,
                arguments: [BOUNDARYMAP_TYPE_NAME]
            )
            if existingBoundaryMapTypeID == nil {
                try db.execute(
                    sql: """
                        INSERT INTO "type" (name, css, is_builtin)
                        VALUES (?, ?, 1)
                        """,
                    arguments: [BOUNDARYMAP_TYPE_NAME, ""]
                )
            }

            try seedPersonType(db: db)
            try migratePersonTimePeriodField(db: db)
            try migratePersonDisplayNameField(db: db)

            // Every-launch consistency repair (idempotent, normally a no-op):
            // group any child whose biological parents form an existing
            // partnership. Pre-invariant databases hold ungrouped rows from
            // child-side saves; saves enforce this at write time now, so this
            // only ever fires on legacy rows. Change entries are discarded —
            // this is a repair, not a user edit, so it never resets queries.
            var discardedChanges: Set<PersonRelationChange> = []
            let regrouped = try reconcileChildGroupings(db: db, changes: &discardedChanges)
            if regrouped > 0 {
                print("Grouped \(regrouped) existing child\(regrouped == 1 ? "" : "ren") under their parents' partnerships.")
            }

            if isNewDatabase {
                try db.execute(
                    sql: """
                        INSERT INTO globals (name, value)
                        VALUES (?, ?), (?, ?), (?, ?)
                        """,
                    arguments: [
                        "global_query_html",
                        """
                        <main>
                            {{#Content}}
                        </main>
                        """,
                        "global_query_css",
                        """
                        main {
                            display: flex;
                            flex-direction: column;
                            flex-wrap: nowrap;
                            justify-content: center;
                            text-align: center;
                            font-family: Arial;
                            color: white;
                            padding: 16px;
                        }

                        hr {
                            margin-left: 0;
                            margin-right: 0;
                        }
                        
                        img {
                            max-height: 500px;
                            width: auto;
                        }
                        
                        e {
                            color: gray
                        }
                        """,
                        "stacks_last_updated_timestamp",
                        String(Int(Date().timeIntervalSince1970))
                    ]
                )

                try db.execute(
                    sql: """
                        INSERT INTO "type" (name, css)
                        VALUES (?, ?)
                        """,
                    arguments: ["Front+Back", ""]
                )
                let frontBackTypeID = db.lastInsertedRowID

                try db.execute(
                    sql: """
                        INSERT INTO field (type_id, name, field_index, field_display_index)
                        VALUES (?, ?, ?, ?), (?, ?, ?, ?)
                        """,
                    arguments: [frontBackTypeID, "Front", 1, 1, frontBackTypeID, "Back", 2, 2]
                )

                try db.execute(
                    sql: """
                        INSERT INTO query_type (type_id, name, question_html, answer_html)
                        VALUES (?, ?, ?, ?)
                        """,
                    arguments: [
                        frontBackTypeID,
                        "Front->Back",
                        "<div>{{Front}}</div>",
                        uniteQuestionAndAnswerWithDefaultSeparator(questionHTML: "{{#QuestionContent}}", answerHTML: "<div>{{Back}}</div>")
                    ]
                )
                
                // Make table for the Front+Back type. Columns are named by
                // field_index (1 and 2 above), as everywhere — never by the
                // field rows' ids, which the Person seed has already pushed
                // past 2 by the time this runs.
                try db.execute(sql: """
                    CREATE TABLE IF NOT EXISTS "type\(frontBackTypeID)" (
                        id INTEGER PRIMARY KEY,
                        field1 TEXT,
                        field2 TEXT,
                        FOREIGN KEY (id) REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE
                    ) STRICT
                    """)

            }

            // Runs on every launch; early-returns when a built-in set already
            // exists, so this is effectively one-shot per database.
            try seedBuiltinCountryBoundaries(in: db)
        }
    }

    /// Counts the points of every boundary that has no boundary_point_count
    /// row yet — the boundaries that predate the table, on the first launch
    /// with it — in SQL, straight from the stored GeoJSON (the stored shape
    /// is always `{"type": "MultiPolygon", "coordinates": [polygon[ring[[lng,
    /// lat]]]]}`, so the count is the sum of the rings' lengths). Runs on
    /// every launch and is a no-op once every boundary has its row. A row
    /// whose geometry doesn't parse is skipped rather than failing the
    /// launch: it simply contributes no points and is looked at again next
    /// time. The CASE is there for its evaluation order: an already-counted
    /// boundary must never reach json_valid, which would read and parse its
    /// whole geometry (tens of megabytes across the Countries set) on every
    /// launch — and SQLite is free to evaluate the terms of a plain AND in
    /// either order.
    private static func backfillBoundaryPointCounts(db: Database) throws {
        do {
            try db.execute(sql: """
                INSERT INTO boundary_point_count (boundary_id, point_count)
                SELECT
                    b.id,
                    (
                        SELECT COALESCE(SUM(json_array_length(ring.value)), 0)
                        FROM json_each(CAST(b.geometry_json AS TEXT), '$.coordinates') AS polygon,
                             json_each(polygon.value) AS ring
                    )
                FROM boundary AS b
                WHERE CASE
                        WHEN EXISTS (
                            SELECT 1 FROM boundary_point_count AS counted
                            WHERE counted.boundary_id = b.id
                        ) THEN 0
                        ELSE json_valid(CAST(b.geometry_json AS TEXT))
                    END
                """)
        } catch {
            // Display-only data: never worth blocking the launch over.
            print("Failed to count boundary points: \(error)")
        }
    }

    // MARK: - Shared points (November 2026)

    /// The columns of `pointmap_query`, shared by createSchema's CREATE and
    /// the migration's rebuild so the two can't drift apart.
    private static let pointMapQueryTableBody = """
            id INTEGER PRIMARY KEY,
            attachment_id INTEGER NOT NULL
                REFERENCES pointmap_attachment(id) ON DELETE CASCADE,
            is_reverse INTEGER NOT NULL,
            interval INTEGER NOT NULL DEFAULT 0,
            last_answered_timestamp INTEGER DEFAULT NULL,
            query_state INTEGER NOT NULL DEFAULT 0,
            priority INTEGER NOT NULL DEFAULT 1 CHECK (priority BETWEEN 1 AND 10),
            UNIQUE(attachment_id, is_reverse)
        """

    /// Library point ids start above this on every database, and a migrated
    /// point's id is its old `pointmap_point` id plus this — which keeps point
    /// ids and attachment ids in ranges that never overlap.
    static let pointIDBase: Int64 = 1_000_000

    /// The copy `backUpBeforeSharedPointsMigration` writes beside the database.
    static let sharedPointsBackupFileName = "Memor-backup-pre-shared-points.sqlite"

    /// Writes a full copy of a database that is about to go through
    /// `migrateLegacyPointMapPoints`, beside it, before createSchema opens its
    /// transaction (VACUUM INTO can't run inside one). A database already in
    /// the new shape, or a new one, is left alone. Throwing here stops the
    /// launch with nothing migrated — never migrate without the copy. The copy
    /// is written under a temporary name first, so a failed attempt can't
    /// leave a truncated file under the real one, and a copy from an earlier
    /// attempt is replaced: the database as it is now is the one to protect.
    static func backUpBeforeSharedPointsMigration(
        dbQueue: DatabaseQueue,
        databaseURL: URL,
        fileManager: FileManager
    ) throws {
        let hasLegacyPoints = try dbQueue.read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'pointmap_point')"
            ) ?? false
        }
        guard hasLegacyPoints else { return }

        let directoryURL = databaseURL.deletingLastPathComponent()
        let backupURL = directoryURL.appendingPathComponent(sharedPointsBackupFileName, isDirectory: false)
        let partialURL = directoryURL.appendingPathComponent(sharedPointsBackupFileName + ".partial", isDirectory: false)
        if fileManager.fileExists(atPath: partialURL.path(percentEncoded: false)) {
            try fileManager.removeItem(at: partialURL)
        }
        try dbQueue.vacuum(into: partialURL.path(percentEncoded: false))
        if fileManager.fileExists(atPath: backupURL.path(percentEncoded: false)) {
            try fileManager.removeItem(at: backupURL)
        }
        try fileManager.moveItem(at: partialURL, to: backupURL)
    }

    /// Until November 2026 a point was a row of `pointmap_point`, owned by one
    /// PointMap instance, with `pointmap_query.point_id` hanging off it. This
    /// moves such a database to shared points, once, inside createSchema's
    /// transaction: every old point becomes a `point` (id + pointIDBase) plus
    /// a `pointmap_attachment` that KEEPS the old id — the id stored
    /// hyperlinks, study and search already use for "this point in this
    /// PointMap" — and every query row is copied with its own id and all its
    /// study progress onto that attachment.
    ///
    /// How it avoids losing a query:
    /// - The rows are copied by SQLite, column by named column, never through
    ///   Swift values (a never-answered query's NULL timestamp stays NULL, and
    ///   an old database's column order differs from the CREATE above).
    /// - The old query table is renamed aside and compared with its copy, row
    ///   for row and in both directions, while both exist; so are the points.
    ///   Any difference throws, which rolls the whole launch transaction back
    ///   and leaves the database exactly as it was.
    /// - Plain INSERTs, so a conflict fails instead of dropping a row.
    /// - With foreign keys on, DROP TABLE deletes the table's rows first and
    ///   that fires ON DELETE CASCADE. By the time `pointmap_point` is dropped
    ///   the only table still referring to it is the renamed copy, dropped
    ///   just before it.
    ///
    /// Rows no screen could show — a point whose instance is gone, a query
    /// whose point is gone; foreign keys make both impossible unless the file
    /// was edited by hand — are left behind rather than failing every launch.
    static func migrateLegacyPointMapPoints(db: Database) throws {
        func tableExists(_ name: String) throws -> Bool {
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?)",
                arguments: [name]
            ) ?? false
        }
        func count(_ sql: String) throws -> Int {
            try Int.fetchOne(db, sql: sql) ?? 0
        }
        func columns(of table: String) throws -> [String] {
            try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { $0["name"] as String }
        }
        func failure(_ reason: String) -> DatabaseError {
            DatabaseError(message: """
                The shared-points migration stopped and changed nothing: \(reason). \
                A copy of the database from just before it is in \(sharedPointsBackupFileName), \
                beside the database.
                """)
        }

        guard try tableExists("pointmap_point") else { return }

        guard try columns(of: "pointmap_query").contains("point_id") else {
            throw failure("pointmap_point exists but pointmap_query is already keyed by attachment")
        }
        guard try count("SELECT COUNT(*) FROM point") == 0,
              try count("SELECT COUNT(*) FROM pointmap_attachment") == 0
        else {
            throw failure("pointmap_point exists beside points that are already shared")
        }
        // Both columns are newer than the table; an old enough database lacks them.
        try addPriorityColumnIfMissing(db: db, table: "pointmap_query", column: "priority")
        let hintSQL = try columns(of: "pointmap_point").contains("hint") ? "p.hint" : "''"

        // The old rows a screen could show: points of an instance that exists,
        // and queries of those points.
        let liveLegacyPoints = """
            pointmap_point AS p
            JOIN pointmap_instance AS i ON i.instance_id = p.instance_id
            """
        let liveLegacyQueries = """
            pointmap_query_legacy AS q
            JOIN pointmap_point AS p ON p.id = q.point_id
            JOIN pointmap_instance AS i ON i.instance_id = p.instance_id
            """

        try db.execute(sql: """
            INSERT INTO point (id, name, hint, latitude, longitude)
            SELECT p.id + \(pointIDBase), p.name, \(hintSQL), p.latitude, p.longitude
            FROM \(liveLegacyPoints)
            """)
        try db.execute(sql: """
            INSERT INTO pointmap_attachment (id, instance_id, point_id)
            SELECT p.id, p.instance_id, p.id + \(pointIDBase)
            FROM \(liveLegacyPoints)
            """)

        try db.execute(sql: "ALTER TABLE pointmap_query RENAME TO pointmap_query_legacy")
        try db.execute(sql: """
            CREATE TABLE pointmap_query (
            \(pointMapQueryTableBody)
            ) STRICT
            """)
        try db.execute(sql: """
            INSERT INTO pointmap_query (id, attachment_id, is_reverse, interval, last_answered_timestamp, query_state, priority)
            SELECT q.id, q.point_id, q.is_reverse, q.interval, q.last_answered_timestamp, q.query_state, q.priority
            FROM \(liveLegacyQueries)
            """)

        let oldQueryColumns = "q.id, q.point_id, q.is_reverse, q.interval, q.last_answered_timestamp, q.query_state, q.priority"
        let newQueryColumns = "id, attachment_id, is_reverse, interval, last_answered_timestamp, query_state, priority"
        let oldPointColumns = "p.id, p.instance_id, p.name, \(hintSQL), p.latitude, p.longitude"
        let newPoints = """
            SELECT a.id, a.instance_id, pt.name, pt.hint, pt.latitude, pt.longitude
            FROM pointmap_attachment AS a JOIN point AS pt ON pt.id = a.point_id
            """
        // EXCEPT compares NULLs as equal, which is what a row-for-row check needs.
        let differences: [(what: String, sql: String)] = [
            ("a query is missing from the copy", """
                SELECT COUNT(*) FROM (
                    SELECT \(oldQueryColumns) FROM \(liveLegacyQueries)
                    EXCEPT SELECT \(newQueryColumns) FROM pointmap_query
                )
                """),
            ("the copy has a query the original lacks", """
                SELECT COUNT(*) FROM (
                    SELECT \(newQueryColumns) FROM pointmap_query
                    EXCEPT SELECT \(oldQueryColumns) FROM \(liveLegacyQueries)
                )
                """),
            ("a point is missing from the copy", """
                SELECT COUNT(*) FROM (
                    SELECT \(oldPointColumns) FROM \(liveLegacyPoints)
                    EXCEPT \(newPoints)
                )
                """),
            ("the copy has a point the original lacks", """
                SELECT COUNT(*) FROM (
                    \(newPoints)
                    EXCEPT SELECT \(oldPointColumns) FROM \(liveLegacyPoints)
                )
                """),
        ]
        for difference in differences {
            guard try count(difference.sql) == 0 else {
                throw failure(difference.what)
            }
        }
        let pointCount = try count("SELECT COUNT(*) FROM \(liveLegacyPoints)")
        let queryCount = try count("SELECT COUNT(*) FROM \(liveLegacyQueries)")
        guard try count("SELECT COUNT(*) FROM point") == pointCount,
              try count("SELECT COUNT(*) FROM pointmap_attachment") == pointCount,
              try count("SELECT COUNT(*) FROM pointmap_query") == queryCount
        else {
            throw failure("the copied row counts differ from the originals")
        }

        // Child first: dropping pointmap_point deletes its rows, and that
        // cascades into whatever still references it.
        try db.execute(sql: "DROP TABLE pointmap_query_legacy")
        try db.execute(sql: "DROP TABLE pointmap_point")

        guard try count("SELECT COUNT(*) FROM pointmap_query") == queryCount,
              try count("SELECT COUNT(*) FROM pointmap_attachment") == pointCount,
              try count("SELECT COUNT(*) FROM pragma_foreign_key_check('pointmap_query')") == 0,
              try count("SELECT COUNT(*) FROM pragma_foreign_key_check('pointmap_attachment')") == 0
        else {
            throw failure("rows were lost when the old tables were dropped")
        }
    }

    /// Starts `point`'s AUTOINCREMENT sequence at pointIDBase on a database
    /// that has never held a point (a migrated database's sequence is already
    /// past it). `sqlite_sequence` exists once any AUTOINCREMENT table does,
    /// and SQLite documents it as writable with ordinary statements.
    private static func seedPointIDSequence(db: Database) throws {
        try db.execute(sql: """
            INSERT INTO sqlite_sequence (name, seq)
            SELECT 'point', \(pointIDBase)
            WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'point')
            """)
    }

    /// Adds a 0/1 flag column (default 0) to `table` unless it already exists.
    /// Table/column names are code constants, safe to interpolate.
    private static func addFlagColumnIfMissing(db: Database, table: String, column: String) throws {
        let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
            .map { $0["name"] as String }
        guard !columns.contains(column) else { return }
        try db.execute(sql: "ALTER TABLE \(table) ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 0")
    }

    /// Adds a 1–10 priority column (default 1) to `table` unless it already
    /// exists. Table/column names are code constants, safe to interpolate.
    private static func addPriorityColumnIfMissing(db: Database, table: String, column: String) throws {
        let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
            .map { $0["name"] as String }
        guard !columns.contains(column) else { return }
        try db.execute(sql: """
            ALTER TABLE \(table)
            ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 1 CHECK (\(column) BETWEEN 1 AND 10)
            """)
    }

    // Seeds the built-in Person type (idempotent, PointMap pattern): the type
    // row, its fields — deletable Name/Description plus protected
    // Sex/TimePeriod/DisplayName (DisplayName: an optional prettier/shorter
    // name preferred over Name as link text in computed Person query HTML;
    // display slot 2, seeded COLLAPSED via a collapsed_field row) — the
    // dynamic type{N} table, and one premade (ordinary, deletable) "Name"
    // query type. Runs on every launch; no-ops once the type exists.
    private static func seedPersonType(db: Database) throws {
        let existingPersonTypeID = try Int64.fetchOne(
            db,
            sql: """
                SELECT id FROM "type" WHERE name = ? AND is_builtin = 1
                """,
            arguments: [PERSON_TYPE_NAME]
        )
        guard existingPersonTypeID == nil else { return }

        try db.execute(
            sql: """
                INSERT INTO "type" (name, css, is_builtin)
                VALUES (?, ?, 1)
                """,
            arguments: [PERSON_TYPE_NAME, ""]
        )
        let personTypeID = db.lastInsertedRowID

        // DisplayName's field_index (5) is out of display order deliberately:
        // Sex must stay field2 (the NOT NULL DEFAULT column below), so the
        // later-added field takes the next free index while its
        // field_display_index slots it between Name and Sex — matching the
        // shape the one-off migration produces on older databases.
        try db.execute(
            sql: """
                INSERT INTO field (type_id, name, field_index, field_display_index, field_type, is_protected)
                VALUES
                    (?, 'Name',        1, 1, 'text', 0),
                    (?, 'DisplayName', 5, 2, 'text', 1),
                    (?, 'Sex',         2, 3, 'sex',  1),
                    (?, 'TimePeriod',  3, 4, 'text', 1),
                    (?, 'Description', 4, 5, 'text', 0)
                """,
            arguments: [personTypeID, personTypeID, personTypeID, personTypeID, personTypeID]
        )

        // DisplayName starts collapsed — it's optional and shouldn't take
        // space or Tab stops until the user opts in by expanding it.
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO collapsed_field (type_id, field_id)
                SELECT type_id, id FROM field WHERE type_id = ? AND name = 'DisplayName'
                """,
            arguments: [personTypeID]
        )

        // Sex is required with default Male; the NOT NULL DEFAULT guarantees a
        // value even for rows written before a caller knew about the field.
        try db.execute(sql: """
            CREATE TABLE "type\(personTypeID)" (
                id INTEGER PRIMARY KEY,
                field1 TEXT,
                field2 TEXT NOT NULL DEFAULT 'Male',
                field3 TEXT,
                field4 TEXT,
                field5 TEXT,
                FOREIGN KEY (id) REFERENCES instance_id_type_id(instance_id) ON DELETE CASCADE
            ) STRICT
            """)

        try db.execute(
            sql: """
                INSERT INTO query_type (type_id, name, question_html, answer_html)
                VALUES (?, ?, ?, ?)
                """,
            arguments: [
                personTypeID,
                "Name",
                "<div class=\"Name\">{{Name}}</div>",
                uniteQuestionAndAnswerWithDefaultSeparator(
                    questionHTML: "{{#QuestionContent}}",
                    answerHTML: """
                    <div class="Description">{{Description}}</div>
                    <div class="TimePeriod">{{TimePeriod}}</div>
                    """
                )
            ]
        )
    }

    // Person's protected WhenBorn/WhenDied fields were merged into a single
    // protected TimePeriod field in July 2026. Fresh databases seed the new
    // shape; this one-off migrates existing ones in place: WhenBorn's column
    // takes "born–died" (en dash; a row where both sides are blank stays
    // blank), WhenBorn's field row is renamed to TimePeriod (keeping its id,
    // field_index, display slot, and protection), and WhenDied's column and
    // row are dropped, compacting display indices like deleteField does.
    // Query HTML that referenced {{WhenBorn}}/{{WhenDied}} is intentionally
    // NOT rewritten (the user edits it by hand). Guarded by the field table's
    // state — once WhenBorn/WhenDied are gone it no-ops forever.
    private static func migratePersonTimePeriodField(db: Database) throws {
        guard let personTypeID = try Int64.fetchOne(
            db,
            sql: """
                SELECT id FROM "type" WHERE name = ? AND is_builtin = 1
                """,
            arguments: [PERSON_TYPE_NAME]
        ) else { return }

        func protectedField(named name: String) throws -> Row? {
            try Row.fetchOne(
                db,
                sql: """
                    SELECT id, field_index, field_display_index FROM field
                    WHERE type_id = ? AND name = ? AND is_protected = 1
                    """,
                arguments: [personTypeID, name]
            )
        }
        guard let born = try protectedField(named: "WhenBorn"),
              let died = try protectedField(named: "WhenDied") else { return }
        let bornIndex = born["field_index"] as Int64
        let diedIndex = died["field_index"] as Int64

        try db.execute(sql: """
            UPDATE "type\(personTypeID)"
            SET "field\(bornIndex)" =
                CASE WHEN COALESCE("field\(bornIndex)", '') = '' AND COALESCE("field\(diedIndex)", '') = ''
                     THEN "field\(bornIndex)"
                     ELSE COALESCE("field\(bornIndex)", '') || '–' || COALESCE("field\(diedIndex)", '')
                END
            """)
        try db.execute(
            sql: "UPDATE field SET name = 'TimePeriod' WHERE id = ?",
            arguments: [born["id"] as Int64]
        )
        try db.execute(sql: """
            ALTER TABLE "type\(personTypeID)" DROP COLUMN "field\(diedIndex)"
            """)
        try db.execute(
            sql: "DELETE FROM field WHERE id = ?",
            arguments: [died["id"] as Int64]
        )
        try db.execute(
            sql: """
                UPDATE field
                SET field_display_index = field_display_index - 1
                WHERE type_id = ? AND field_display_index > ?
                """,
            arguments: [personTypeID, died["field_display_index"] as Int64]
        )
    }

    // Person gained a protected DisplayName field in July 2026: an optional
    // prettier/shorter name preferred over Name for the link text of computed
    // Person query HTML (see personEntryHTML). Fresh databases seed it; this
    // one-off adds it to existing ones — display slot 2 (between Name and
    // Sex, everything from Sex down shifts one), a fresh field_index (next
    // free; existing columns never renumber), and a collapsed_field row so it
    // starts collapsed. Guarded by the field's absence, so it no-ops forever
    // after; must run after the TimePeriod migration so display indices are
    // already compacted.
    private static func migratePersonDisplayNameField(db: Database) throws {
        guard let personTypeID = try Int64.fetchOne(
            db,
            sql: """
                SELECT id FROM "type" WHERE name = ? AND is_builtin = 1
                """,
            arguments: [PERSON_TYPE_NAME]
        ) else { return }

        let existingID = try Int64.fetchOne(
            db,
            sql: "SELECT id FROM field WHERE type_id = ? AND name = 'DisplayName'",
            arguments: [personTypeID]
        )
        guard existingID == nil else { return }

        let nextIndex = (try Int64.fetchOne(
            db,
            sql: "SELECT COALESCE(MAX(field_index), 0) FROM field WHERE type_id = ?",
            arguments: [personTypeID]
        ) ?? 0) + 1

        try db.execute(sql: """
            ALTER TABLE "type\(personTypeID)" ADD COLUMN "field\(nextIndex)" TEXT
            """)
        try db.execute(
            sql: """
                UPDATE field
                SET field_display_index = field_display_index + 1
                WHERE type_id = ? AND field_display_index >= 2
                """,
            arguments: [personTypeID]
        )
        try db.execute(
            sql: """
                INSERT INTO field (type_id, name, field_index, field_display_index, field_type, is_protected)
                VALUES (?, 'DisplayName', ?, 2, 'text', 1)
                """,
            arguments: [personTypeID, nextIndex]
        )
        try db.execute(
            sql: "INSERT OR IGNORE INTO collapsed_field (type_id, field_id) VALUES (?, ?)",
            arguments: [personTypeID, db.lastInsertedRowID]
        )
    }

}
