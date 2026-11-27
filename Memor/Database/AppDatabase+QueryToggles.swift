//
//  AppDatabase+QueryToggles.swift
//  Memor
//
//  Study mode's Shift list of an instance's query types: the rows
//  (fetchQueryTypeToggles) and the single-query enable/disable behind their
//  checkboxes (setQueryEnabled(_:target:)).
//

import Foundation
import GRDB

extension AppDatabase {

    /// Every query the instance behind `query` could have, with whether it
    /// is enabled, in the instance editor's order: the type's query types by
    /// name; for a Person, then the built-in relationship kinds ("Children
    /// with …" rows between Children and Full Siblings), the held offices,
    /// and All Offices. For a PointMap query the rows are the shown point's
    /// two directions — a map's queries are per point, not per instance.
    /// BoundaryMap queries get none: Shift is the boundary finder there.
    func fetchQueryTypeToggles(for query: StudyQuery) throws -> [QueryTypeToggle] {
        let instanceID = query.instanceID
        return try dbQueue.read { db in
            switch query.kind {
            case .boundaryMap:
                return []

            case .pointMap:
                let attachmentID = query.queryTypeID
                let enabledDirections = Set(try Bool.fetchAll(
                    db,
                    sql: "SELECT is_reverse FROM pointmap_query WHERE attachment_id = ?",
                    arguments: [attachmentID]
                ))
                return [false, true].map { isReverse in
                    QueryTypeToggle(
                        target: QueryTarget(instanceID: instanceID, queryTypeID: attachmentID, isReverse: isReverse, kind: .point),
                        name: isReverse ? "Reverse" : "Forward",
                        isEnabled: enabledDirections.contains(isReverse)
                    )
                }

            case .standard:
                guard let typeID = try Self.fetchTypeID(db: db, instanceID: instanceID) else { return [] }
                // For an instance of a type extension: the parent's query
                // types first, then the extension's own (as in the editor).
                var toggles = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT qt.id, qt.name, q.query_type_id IS NOT NULL AS is_enabled
                        FROM query_type AS qt
                        LEFT JOIN query AS q
                            ON q.query_type_id = qt.id AND q.instance_id = ?
                        WHERE qt.type_id = ?
                            OR qt.type_id = (SELECT parent_type_id FROM "type" WHERE id = ?)
                        ORDER BY (qt.type_id = ?), qt.name COLLATE NOCASE, qt.id
                        """,
                    arguments: [instanceID, typeID, typeID, typeID]
                ).map { row in
                    QueryTypeToggle(
                        target: QueryTarget(instanceID: instanceID, queryTypeID: row["id"], isReverse: false, kind: .standard),
                        name: row["name"],
                        isEnabled: row["is_enabled"]
                    )
                }
                guard try Self.isPersonFamilyType(db: db, typeID: typeID) else { return toggles }

                let infos = try Self.fetchPersonBuiltinQueryInfos(db: db, instanceID: instanceID)
                let sections: [(PersonQueryKind) -> Bool] = [
                    { ![.childrenWith, .fullSiblings, .office, .allOffices].contains($0) },
                    { $0 == .childrenWith },
                    { $0 == .fullSiblings },
                    { $0 == .office },
                    { $0 == .allOffices },
                ]
                for belongs in sections {
                    toggles += infos.filter { belongs($0.kind) }.map { info in
                        QueryTypeToggle(
                            target: QueryTarget(
                                instanceID: instanceID,
                                queryTypeID: 0,
                                isReverse: false,
                                kind: .person,
                                personKind: info.kind,
                                personPartnershipID: info.partnershipID,
                                personOfficeID: info.officeID
                            ),
                            name: info.displayName,
                            isEnabled: info.enabled,
                            nameRevealsRelations: info.kind == .childrenWith || info.kind == .office
                        )
                    }
                }
                return toggles
            }
        }
    }

    /// Enables or disables one query. A query's row IS its enablement:
    /// enabling adds the row as a new query (one that already exists keeps
    /// its progress), disabling deletes the row and its SRS progress with
    /// it — what unchecking the query in the instance editor and saving
    /// does. A target that no longer exists (its query type, point,
    /// partnership or office holding was removed meanwhile) is left alone.
    func setQueryEnabled(_ isEnabled: Bool, target: QueryTarget) throws {
        guard isEnabled else {
            try disableQueries(targets: [target])
            return
        }
        try dbQueue.write { db in
            switch target.kind {
            case .standard:
                // Only a query type of the instance's own type — or, for an
                // instance of a type extension, of the parent type.
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO query (instance_id, query_type_id)
                        SELECT i.instance_id, qt.id
                        FROM instance_id_type_id AS i
                        JOIN "type" AS t ON t.id = i.type_id
                        JOIN query_type AS qt
                            ON qt.type_id = t.id OR qt.type_id = t.parent_type_id
                        WHERE i.instance_id = ? AND qt.id = ?
                        """,
                    arguments: [target.instanceID, target.queryTypeID]
                )
            case .point:
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO pointmap_query (attachment_id, is_reverse)
                        SELECT id, ? FROM pointmap_attachment WHERE id = ? AND instance_id = ?
                        """,
                    arguments: [target.isReverse ? 1 : 0, target.queryTypeID, target.instanceID]
                )
            case .boundary:
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO boundarymap_query (attachment_id, is_reverse)
                        SELECT id, ? FROM boundarymap_attachment WHERE id = ? AND instance_id = ?
                        """,
                    arguments: [target.isReverse ? 1 : 0, target.queryTypeID, target.instanceID]
                )
            case .person:
                // The built-in list is the authority on which rows may exist:
                // a per-office row only while the person holds the office, a
                // "Children with" row only for one of their partnerships.
                guard let personKind = target.personKind,
                      try Self.fetchPersonBuiltinQueryInfos(db: db, instanceID: target.instanceID).contains(where: {
                          $0.kind == personKind
                              && $0.partnershipID == target.personPartnershipID
                              && $0.officeID == target.personOfficeID
                      })
                else { return }
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO person_query (instance_id, kind, partnership_id, office_id)
                        VALUES (?, ?, ?, ?)
                        """,
                    arguments: [target.instanceID, personKind.rawValue, target.personPartnershipID, target.personOfficeID]
                )
            }
        }
    }
}
