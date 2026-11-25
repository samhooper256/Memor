//
//  AppDatabase+Offices.swift
//  Memor
//
//  Office CRUD for the Person Offices feature: the office table itself
//  (managed via the "Edit Offices" window and the editor's office picker),
//  plus the db-level holding/succession read helpers used by the Person save
//  engine and the built-in office query rendering.
//

import Foundation
import GRDB

/// One office row plus how many Person instances currently hold it.
nonisolated struct OfficeSummary: Identifiable, Hashable {
    let id: Int64
    /// As stored — HTML, like a field value: it may hold a link.
    let name: String
    let description: String
    let holderCount: Int

    /// What lists and labels show (see `AppDatabase.officeDisplayName`).
    var displayName: String { AppDatabase.officeDisplayName(name) }
}

/// A suggestion row in the editor's office picker.
nonisolated struct OfficeCandidate: Identifiable, Hashable {
    let id: Int64
    /// As stored — HTML, like a field value.
    let name: String

    /// What the picker shows and searches.
    var displayName: String { AppDatabase.officeDisplayName(name) }
}

/// One office stint, as read for rendering and the editor. A person may hold
/// the same office multiple times — one row per stint; `personOfficeID` is
/// the stint's stable identity (succession edges anchor to it).
nonisolated struct PersonOfficeHolding: Hashable {
    let personOfficeID: Int64
    let officeID: Int64
    let officeName: String
    let whenBegan: String
    let whenEnded: String
    let note: String
}

extension AppDatabase {

    // MARK: - Display names

    /// An office's name as everything outside rendered query HTML shows it:
    /// partially rendered like a row label, as plain text — a link's tags
    /// dropped and its text kept. The stored name is HTML (the Manage Offices
    /// rename field takes ⌘K links) and goes into query HTML as is; this is
    /// the form for lists, pickers, labels and query names, and the form the
    /// search language matches (`office:`, `qt:Person:…`) — a stored name
    /// with a link has quotes in it, which a search component can't carry.
    nonisolated static func officeDisplayName(_ name: String) -> String {
        fieldDisplayPlainText(name).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `officeDisplayName` as an SQL function of one argument, registered on
    /// the connection in `AppDatabase.init` — so SQL can filter, match and
    /// sort offices by what the user sees. App-only: the `sqlite3` tool
    /// doesn't have it.
    nonisolated static let officeDisplayNameSQLFunction = "memor_office_display_name"

    /// The SQL test "the office name in `column` answers to `name`": its
    /// display name or, as before names could hold HTML, its stored name;
    /// NOCASE either way. Shared by `office:`, `qt:Person:…` and their
    /// validation so the three can't disagree.
    nonisolated static func officeNameMatchCondition(
        column: String,
        name: String
    ) -> (sql: String, arguments: StatementArguments) {
        (
            "(\(column) = ? COLLATE NOCASE OR \(officeDisplayNameSQLFunction)(\(column)) = ? COLLATE NOCASE)",
            [name, name]
        )
    }

    /// "Office: {name}" — a per-office built-in query's name wherever query
    /// types are listed (Study's header and Shift list, the Query Preview,
    /// query search). Plain text, so the display name.
    nonisolated static func officeQueryName(officeName: String) -> String {
        "Office: \(officeDisplayName(officeName))"
    }

    // MARK: - Office CRUD

    /// Manager list + picker backing: every office (optionally filtered by
    /// display name) with its holder count, in display-name order. nil/blank
    /// query lists all. Holder counts are DISTINCT people — a multi-stint
    /// holder counts once.
    func fetchOffices(matching query: String? = nil) throws -> [OfficeSummary] {
        try dbQueue.read { db in
            var whereClause = ""
            var arguments: [DatabaseValue] = []
            let trimmed = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                whereClause = "WHERE \(Self.officeDisplayNameSQLFunction)(o.name) LIKE ? ESCAPE '\\'"
                arguments.append("%\(Self.escapeSQLiteLikePattern(trimmed))%".databaseValue)
            }
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT o.id, o.name, o.description, COUNT(DISTINCT po.instance_id) AS holderCount
                    FROM office o
                    LEFT JOIN person_office po ON po.office_id = o.id
                    \(whereClause)
                    GROUP BY o.id
                    ORDER BY \(Self.officeDisplayNameSQLFunction)(o.name) COLLATE NOCASE, o.id
                    """,
                arguments: StatementArguments(arguments)
            )
            return rows.map {
                OfficeSummary(id: $0["id"], name: $0["name"], description: $0["description"], holderCount: $0["holderCount"])
            }
        }
    }

    func fetchOffice(officeID: Int64) throws -> OfficeSummary? {
        try dbQueue.read { db in
            try Row.fetchOne(
                db,
                sql: """
                    SELECT o.id, o.name, o.description, COUNT(DISTINCT po.instance_id) AS holderCount
                    FROM office o
                    LEFT JOIN person_office po ON po.office_id = o.id
                    WHERE o.id = ?
                    GROUP BY o.id
                    """,
                arguments: [officeID]
            ).map {
                OfficeSummary(id: $0["id"], name: $0["name"], description: $0["description"], holderCount: $0["holderCount"])
            }
        }
    }

    /// Creates an office. Names are trimmed and unique case-insensitively by
    /// what they display (pre-checked for a friendly error; the unique index
    /// on the stored name backstops races).
    @discardableResult
    func createOffice(name: String, description: String = "") throws -> Int64 {
        try dbQueue.write { db in
            let trimmed = try Self.validatedOfficeName(db: db, name: name, excludingOfficeID: nil)
            try db.execute(
                sql: "INSERT INTO office (name, description) VALUES (?, ?)",
                arguments: [trimmed, description]
            )
            return db.lastInsertedRowID
        }
    }

    /// Renames an office. Does NOT reset any queries — a rename is a text edit
    /// (like editing the office question HTML), not a connection change.
    func renameOffice(officeID: Int64, name: String) throws {
        try dbQueue.write { db in
            let trimmed = try Self.validatedOfficeName(db: db, name: name, excludingOfficeID: officeID)
            try db.execute(
                sql: "UPDATE office SET name = ? WHERE id = ?",
                arguments: [trimmed, officeID]
            )
            if db.changesCount == 0 {
                throw DatabaseError(message: "Office not found.")
            }
        }
    }

    func setOfficeDescription(officeID: Int64, description: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE office SET description = ? WHERE id = ?",
                arguments: [description, officeID]
            )
        }
    }

    /// Deletes an office. FK cascades remove every person's holding of it,
    /// all of its succession edges, and every per-office person_query row
    /// (irreversible SRS loss) — callers show the holder-count confirmation.
    /// Every holder's All Offices answer also changes (it loses a line), so
    /// like every other holding-removal path this participates in
    /// reset-on-connection-change; returns the number of queries reset
    /// (0 when the flag is off).
    @discardableResult
    func deleteOffice(officeID: Int64) throws -> Int {
        try dbQueue.write { db in
            let holderIDs = try Int64.fetchAll(
                db,
                sql: "SELECT DISTINCT instance_id FROM person_office WHERE office_id = ?",
                arguments: [officeID]
            )
            try db.execute(sql: "DELETE FROM office WHERE id = ?", arguments: [officeID])
            // changesCount counts only the direct DELETE, not FK-action cascades.
            if db.changesCount == 0 {
                throw DatabaseError(message: "Office not found.")
            }
            guard try Self.personResetsQueriesOnConnectionChange(db: db), !holderIDs.isEmpty else { return 0 }
            let changes = Set(holderIDs.map {
                PersonRelationChange(instanceID: $0, kind: .allOffices)
            })
            return try Self.resetPersonQueriesForRelationshipChanges(db: db, changes: changes)
        }
    }

    /// Suggestion rows for the editor's office picker, matched and ordered by
    /// display name (the picker shows that, so a match must be visible in
    /// it — and a link's markup must not match "a" or "id"). Empty query
    /// lists all.
    func fetchOfficeCandidates(matching query: String) throws -> [OfficeCandidate] {
        try dbQueue.read { db in
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var whereClause = ""
            var arguments: [DatabaseValue] = []
            if !trimmed.isEmpty {
                whereClause = "WHERE \(Self.officeDisplayNameSQLFunction)(name) LIKE ? ESCAPE '\\'"
                arguments.append("%\(Self.escapeSQLiteLikePattern(trimmed))%".databaseValue)
            }
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, name FROM office
                    \(whereClause)
                    ORDER BY \(Self.officeDisplayNameSQLFunction)(name) COLLATE NOCASE, id
                    LIMIT 100
                    """,
                arguments: StatementArguments(arguments)
            )
            return rows.map { OfficeCandidate(id: $0["id"], name: $0["name"]) }
        }
    }

    /// Trims and validates an office name for create/rename. Both rules are
    /// about what the name DISPLAYS, since that is all a list, a picker or a
    /// search can tell offices apart by: it must show something (markup
    /// around nothing is blank), and no other office may show the same text,
    /// case-insensitively — "Consul" and a "Consul" that is a link are one
    /// name. (Excluding the office being renamed, so adding a link to a name
    /// is allowed.)
    private nonisolated static func validatedOfficeName(
        db: Database,
        name: String,
        excludingOfficeID: Int64?
    ) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = officeDisplayName(trimmed)
        guard !displayName.isEmpty else {
            throw DatabaseError(message: "Office name cannot be blank.")
        }
        var sql = "SELECT id FROM office WHERE \(officeDisplayNameSQLFunction)(name) = ? COLLATE NOCASE"
        var arguments: [DatabaseValue] = [displayName.databaseValue]
        if let excludingOfficeID {
            sql += " AND id != ?"
            arguments.append(excludingOfficeID.databaseValue)
        }
        if try Int64.fetchOne(db, sql: sql, arguments: StatementArguments(arguments)) != nil {
            throw DatabaseError(message: "An office named \u{201C}\(displayName)\u{201D} already exists.")
        }
        return trimmed
    }

    // MARK: - Holdings + succession (db-level reads)

    nonisolated static func fetchOfficeName(db: Database, officeID: Int64) throws -> String? {
        try String.fetchOne(db, sql: "SELECT name FROM office WHERE id = ?", arguments: [officeID])
    }

    /// One person's office stints, in their own office order.
    nonisolated static func fetchPersonOfficeHoldings(db: Database, instanceID: Int64) throws -> [PersonOfficeHolding] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT po.id, po.office_id, o.name, po.when_began, po.when_ended, po.note
                FROM person_office po
                JOIN office o ON o.id = po.office_id
                WHERE po.instance_id = ?
                ORDER BY po.order_index, po.id
                """,
            arguments: [instanceID]
        ).map {
            PersonOfficeHolding(
                personOfficeID: $0["id"],
                officeID: $0["office_id"],
                officeName: $0["name"],
                whenBegan: $0["when_began"],
                whenEnded: $0["when_ended"],
                note: $0["note"]
            )
        }
    }

    /// One person's stints of ONE office, in their own office order — the
    /// stint-disambiguation lookup (succession-peer resolution, chip labels).
    nonisolated static func fetchOfficeStints(db: Database, instanceID: Int64, officeID: Int64) throws -> [PersonOfficeHolding] {
        try fetchPersonOfficeHoldings(db: db, instanceID: instanceID).filter { $0.officeID == officeID }
    }

    /// UI-facing wrapper: the succession-peer picker resolves which stint of
    /// the picked peer an edge should bind to.
    func fetchOfficeStints(instanceID: Int64, officeID: Int64) throws -> [PersonOfficeHolding] {
        try dbQueue.read { db in
            try Self.fetchOfficeStints(db: db, instanceID: instanceID, officeID: officeID)
        }
    }

    /// How a stint is told apart from its siblings in chips and rendered
    /// answers: its dates when it has any, else "term N" (1-based position
    /// among the person's stints of that office).
    nonisolated static func officeStintLabel(_ holding: PersonOfficeHolding, index: Int) -> String {
        let began = holding.whenBegan.trimmingCharacters(in: .whitespacesAndNewlines)
        let ended = holding.whenEnded.trimmingCharacters(in: .whitespacesAndNewlines)
        if began.isEmpty && ended.isEmpty {
            return "term \(index + 1)"
        }
        return "\(began)\u{2013}\(ended)"
    }

    /// One stint's predecessors/successors — peer stints and bare names —
    /// each in edge-creation order (edge row ids are stable — the save engine
    /// only inserts/deletes exact edges, never rewrites surviving ones).
    /// Bare-endpoint edges appear only in the stint endpoint's view.
    nonisolated static func fetchOfficeSuccessionPeers(
        db: Database,
        holdingID: Int64
    ) throws -> (predecessors: [PersonSuccessionPeer], successors: [PersonSuccessionPeer]) {
        func peer(holdingID: Int64?, instanceID: Int64?, bare: String?) -> PersonSuccessionPeer {
            if let holdingID, let instanceID {
                return .holding(holdingID: holdingID, instanceID: instanceID)
            }
            return .bare(bare ?? "")
        }
        let predecessors = try Row.fetchAll(
            db,
            sql: """
                SELECT s.predecessor_holding_id AS holding_id, s.predecessor_bare AS bare, po.instance_id AS peer_id
                FROM person_office_succession s
                LEFT JOIN person_office po ON po.id = s.predecessor_holding_id
                WHERE s.successor_holding_id = ?
                ORDER BY s.id
                """,
            arguments: [holdingID]
        ).map { peer(holdingID: $0["holding_id"], instanceID: $0["peer_id"], bare: $0["bare"]) }
        let successors = try Row.fetchAll(
            db,
            sql: """
                SELECT s.successor_holding_id AS holding_id, s.successor_bare AS bare, po.instance_id AS peer_id
                FROM person_office_succession s
                LEFT JOIN person_office po ON po.id = s.successor_holding_id
                WHERE s.predecessor_holding_id = ?
                ORDER BY s.id
                """,
            arguments: [holdingID]
        ).map { peer(holdingID: $0["holding_id"], instanceID: $0["peer_id"], bare: $0["bare"]) }
        return (predecessors, successors)
    }

    /// Arrow-key succession navigation (Study mode / Query Preview): the
    /// instances to open when ← (predecessor) / → (successor) is pressed on
    /// an eligible Person query. `officeID` scopes to that office's first
    /// stint (per-office queries — no falling back to other offices); nil
    /// uses the person's FIRST listed stint overall. Each side resolves to
    /// the stint's first INSTANCE peer in edge-creation order (bare names
    /// can't be opened, so they're skipped). nil side = nothing to open.
    func fetchOfficeSuccessionNeighborIDs(
        instanceID: Int64,
        officeID: Int64?
    ) throws -> (predecessorID: Int64?, successorID: Int64?) {
        try dbQueue.read { db in
            let holdings = try Self.fetchPersonOfficeHoldings(db: db, instanceID: instanceID)
            let holding = officeID.map { id in holdings.first { $0.officeID == id } } ?? holdings.first
            guard let holding else { return (nil, nil) }
            let peers = try Self.fetchOfficeSuccessionPeers(db: db, holdingID: holding.personOfficeID)
            return (
                peers.predecessors.compactMap(\.instanceID).first,
                peers.successors.compactMap(\.instanceID).first
            )
        }
    }
}
