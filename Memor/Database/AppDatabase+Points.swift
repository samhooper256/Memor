//
//  AppDatabase+Points.swift
//  Memor
//
//  The point library: points as app-wide entities (the `point` table), apart
//  from the PointMap instances that show them — reads, create / update /
//  delete, where a point is used, and attaching points to a PointMap. The
//  PointMap instance's own save path (which points it has, their query
//  directions and priorities) stays in AppDatabase.swift.
//

import Foundation
import GRDB

extension AppDatabase {
    // MARK: - Validation

    struct PointValidationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// A point's properties as they are stored: the name trimmed and required,
    /// the description and source trimmed, the coordinates in range. The one
    /// check behind the point form and the MCP tools. (The hint is stored as
    /// typed, as it always was.)
    static func validatedPointProperties(_ properties: PointProperties) throws -> PointProperties {
        var validated = properties
        validated.name = properties.name.trimmingCharacters(in: .whitespacesAndNewlines)
        validated.description = properties.description.trimmingCharacters(in: .whitespacesAndNewlines)
        validated.source = properties.source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !validated.name.isEmpty else {
            throw PointValidationError(message: "Name is required.")
        }
        guard properties.latitude.isFinite, (-90.0...90.0).contains(properties.latitude) else {
            throw PointValidationError(message: "Invalid latitude.")
        }
        guard properties.longitude.isFinite, (-180.0...180.0).contains(properties.longitude) else {
            throw PointValidationError(message: "Invalid longitude.")
        }
        return validated
    }

    // MARK: - Reads

    private static let pointColumns = "id, name, hint, latitude, longitude, description, source"

    private static func libraryPoint(from row: Row) -> LibraryPoint {
        LibraryPoint(
            id: row["id"] as Int64? ?? 0,
            properties: PointProperties(
                name: row["name"] as String? ?? "",
                hint: row["hint"] as String? ?? "",
                latitude: row["latitude"] as Double? ?? 0,
                longitude: row["longitude"] as Double? ?? 0,
                description: row["description"] as String? ?? "",
                source: row["source"] as String? ?? ""
            )
        )
    }

    /// Every point of the library, by name.
    func fetchPoints() throws -> [LibraryPoint] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT \(Self.pointColumns) FROM point ORDER BY name COLLATE NOCASE, id"
            ).map(Self.libraryPoint(from:))
        }
    }

    /// The points with these ids that still exist, by id — how an editor
    /// draft refreshes its display copies and learns which points are gone.
    func fetchPoints(ids: [Int64]) throws -> [Int64: LibraryPoint] {
        guard !ids.isEmpty else { return [:] }
        return try dbQueue.read { db in
            let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
            let points = try Row.fetchAll(
                db,
                sql: "SELECT \(Self.pointColumns) FROM point WHERE id IN (\(placeholders))",
                arguments: StatementArguments(ids)
            ).map(Self.libraryPoint(from:))
            return Dictionary(points.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Every point with the PointMap instances it is in (by title) — the
    /// Manage Points list and the Add Point picker.
    func fetchPointLibraryRows() throws -> [PointLibraryRow] {
        try dbQueue.read { db in
            let points = try Row.fetchAll(
                db,
                sql: "SELECT \(Self.pointColumns) FROM point ORDER BY name COLLATE NOCASE, id"
            ).map(Self.libraryPoint(from:))

            var usagesByPointID: [Int64: [PointMapUsage]] = [:]
            let usageRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT a.point_id AS point_id, a.id AS attachment_id, a.instance_id AS instance_id,
                           COALESCE(pi.title, '') AS title
                    FROM pointmap_attachment AS a
                    JOIN pointmap_instance AS pi ON pi.instance_id = a.instance_id
                    ORDER BY pi.title COLLATE NOCASE, a.instance_id
                    """
            )
            for row in usageRows {
                let pointID = row["point_id"] as Int64? ?? 0
                usagesByPointID[pointID, default: []].append(
                    PointMapUsage(
                        instanceID: row["instance_id"] as Int64? ?? 0,
                        attachmentID: row["attachment_id"] as Int64? ?? 0,
                        title: row["title"] as String? ?? ""
                    )
                )
            }

            return points.map { PointLibraryRow(point: $0, pointMaps: usagesByPointID[$0.id] ?? []) }
        }
    }

    /// The PointMap instances one point is in, by title — the point form's
    /// "Also in" line.
    func fetchPointMapUsages(pointID: Int64) throws -> [PointMapUsage] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT a.id AS attachment_id, a.instance_id AS instance_id, COALESCE(pi.title, '') AS title
                    FROM pointmap_attachment AS a
                    JOIN pointmap_instance AS pi ON pi.instance_id = a.instance_id
                    WHERE a.point_id = ?
                    ORDER BY pi.title COLLATE NOCASE, a.instance_id
                    """,
                arguments: [pointID]
            ).map { row in
                PointMapUsage(
                    instanceID: row["instance_id"] as Int64? ?? 0,
                    attachmentID: row["attachment_id"] as Int64? ?? 0,
                    title: row["title"] as String? ?? ""
                )
            }
        }
    }

    /// Where points are in use — what deleting them cascades through, for the
    /// confirmation message.
    struct PointUsage {
        /// PointMap instances showing at least one of the points.
        let pointMapInstanceCount: Int
        /// Enabled Forward/Reverse queries (with their study progress) on them.
        let queryCount: Int

        var isEmpty: Bool { pointMapInstanceCount == 0 }
    }

    func fetchPointUsage(pointIDs: [Int64]) throws -> PointUsage {
        guard !pointIDs.isEmpty else { return PointUsage(pointMapInstanceCount: 0, queryCount: 0) }
        return try dbQueue.read { db in
            let placeholders = pointIDs.map { _ in "?" }.joined(separator: ", ")
            let arguments = StatementArguments(pointIDs)
            let instanceCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(DISTINCT instance_id) FROM pointmap_attachment WHERE point_id IN (\(placeholders))",
                arguments: arguments
            ) ?? 0
            let queryCount = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM pointmap_query
                    WHERE attachment_id IN (
                        SELECT id FROM pointmap_attachment WHERE point_id IN (\(placeholders))
                    )
                    """,
                arguments: arguments
            ) ?? 0
            return PointUsage(pointMapInstanceCount: instanceCount, queryCount: queryCount)
        }
    }

    // MARK: - Create / update / delete

    /// Adds a point to the library (in no PointMap yet) and returns its id.
    @discardableResult
    func createPoint(_ properties: PointProperties) throws -> Int64 {
        let validated = try Self.validatedPointProperties(properties)
        return try dbQueue.write { db in
            try Self.insertPoint(db: db, validated)
        }
    }

    /// `properties` must already be validated.
    static func insertPoint(db: Database, _ properties: PointProperties) throws -> Int64 {
        try db.execute(
            sql: """
                INSERT INTO point (name, hint, latitude, longitude, description, source)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                properties.name, properties.hint, properties.latitude, properties.longitude,
                properties.description, properties.source,
            ]
        )
        return db.lastInsertedRowID
    }

    /// Rewrites a point's shared properties — on every PointMap that shows it.
    /// Throws when the point no longer exists.
    func updatePoint(id: Int64, _ properties: PointProperties) throws {
        let validated = try Self.validatedPointProperties(properties)
        try dbQueue.write { db in
            try Self.updatePoint(db: db, id: id, validated)
        }
    }

    /// `properties` must already be validated.
    static func updatePoint(db: Database, id: Int64, _ properties: PointProperties) throws {
        try db.execute(
            sql: """
                UPDATE point
                SET name = ?, hint = ?, latitude = ?, longitude = ?, description = ?, source = ?
                WHERE id = ?
                """,
            arguments: [
                properties.name, properties.hint, properties.latitude, properties.longitude,
                properties.description, properties.source, id,
            ]
        )
        guard db.changesCount > 0 else {
            throw DatabaseError(message: "No point with id \(id).")
        }
    }

    /// Deletes points outright: each leaves every PointMap instance that shows
    /// it, and its queries there go with their study progress (the foreign
    /// keys cascade). Irreversible.
    func deletePoints(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try dbQueue.write { db in
            let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
            try db.execute(
                sql: "DELETE FROM point WHERE id IN (\(placeholders))",
                arguments: StatementArguments(ids)
            )
        }
    }

    // MARK: - Attaching to a PointMap

    /// Finds or creates the attachment of a point to a PointMap instance and
    /// returns its id — nil when the point no longer exists. An existing
    /// attachment (and its queries' progress) is left as it is.
    ///
    /// Looks before it inserts, rather than INSERT OR IGNORE: the table is
    /// AUTOINCREMENT, and an insert that a constraint turns away still uses
    /// up an id — one per point on every save of a PointMap, which would walk
    /// the attachment ids up into the point ids' range.
    static func ensurePointAttachment(db: Database, instanceID: Int64, pointID: Int64) throws -> Int64? {
        if let existing = try Int64.fetchOne(
            db,
            sql: "SELECT id FROM pointmap_attachment WHERE instance_id = ? AND point_id = ?",
            arguments: [instanceID, pointID]
        ) {
            return existing
        }
        // Inserts nothing (and takes no id) when the point is gone.
        try db.execute(
            sql: """
                INSERT INTO pointmap_attachment (instance_id, point_id)
                SELECT ?, id FROM point WHERE id = ?
                """,
            arguments: [instanceID, pointID]
        )
        return db.changesCount > 0 ? db.lastInsertedRowID : nil
    }

    /// Adds existing points to a PointMap instance at once, each — unless
    /// told otherwise — with its Forward query enabled and Reverse off, the
    /// Add Point form's defaults. Points the instance already has are left
    /// alone and reported back.
    func attachPoints(
        pointIDs: [Int64],
        toPointMap instanceID: Int64,
        forwardEnabled: Bool = true,
        reverseEnabled: Bool = false
    ) throws -> (attached: [Int64], alreadyThere: [Int64]) {
        try dbQueue.write { db in
            let isPointMapInstance = try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM pointmap_instance WHERE instance_id = ?",
                arguments: [instanceID]
            ) != nil
            guard isPointMapInstance else {
                throw DatabaseError(message: "No PointMap instance with id \(instanceID).")
            }

            var attached: [Int64] = []
            var alreadyThere: [Int64] = []
            for pointID in pointIDs {
                let existing = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM pointmap_attachment WHERE instance_id = ? AND point_id = ?",
                    arguments: [instanceID, pointID]
                )
                if existing != nil {
                    alreadyThere.append(pointID)
                    continue
                }
                guard let attachmentID = try Self.ensurePointAttachment(db: db, instanceID: instanceID, pointID: pointID) else {
                    continue
                }
                try Self.setMapQueryEnabled(
                    db: db, table: "pointmap_query", parentColumn: "attachment_id",
                    parentID: attachmentID, isReverse: false, enabled: forwardEnabled
                )
                try Self.setMapQueryEnabled(
                    db: db, table: "pointmap_query", parentColumn: "attachment_id",
                    parentID: attachmentID, isReverse: true, enabled: reverseEnabled
                )
                attached.append(pointID)
            }
            return (attached, alreadyThere)
        }
    }
}
