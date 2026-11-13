//
//  AppDatabase+TypeExtensions.swift
//  Memor
//
//  Type extensions: an extension is a `type` row with a parent_type_id — an
//  extended version of that parent with additional fields, additional query
//  types and additional CSS (applied after the parent's). Its canonical name
//  is "Parent.name". Extensions don't nest, Person can be extended, the map
//  types can't.
//
//  Storage: a parent and its extensions (a "family") share the PARENT's
//  type{N} table. An extension's instance is a row of that table whose
//  instance_id_type_id.type_id is the extension; an extension's fields are
//  extra columns of that table (field_index is unique across the family).
//  So a parent's field edits need no propagation, converting an instance
//  between a parent and its extension is a type_id update, and everything
//  that reads the Person table (the relationship engine, the person pickers)
//  sees extended people unchanged.
//
//  The rest of the database layer reaches families through the helpers here:
//  the lineage (parent first, then the type itself), the table name, the
//  effective CSS, and — in AppDatabase.swift — fetchTypeFields /
//  fetchQueryTypes, which return a type's INHERITED fields and query types
//  followed by its own (`typeID` on each says which type owns it).
//

import Foundation
import GRDB

/// One step of a type's lineage: the type's id with its canonical name.
nonisolated struct TypeLineageEntry: Hashable {
    let typeID: Int64
    let typeName: String
}

extension AppDatabase {

    // MARK: - Family helpers

    /// SQL for a type's canonical name ("Parent.name" for an extension), in a
    /// statement that LEFT JOINs `"type"` to its parent as `parent_type`.
    nonisolated static let canonicalTypeNameSQL = """
        CASE WHEN parent_type.id IS NULL THEN "type".name
             ELSE parent_type.name || '\(TYPE_EXTENSION_NAME_SEPARATOR)' || "type".name END
        """

    /// A type extension's parent, or nil for an ordinary (or unknown) type.
    nonisolated static func fetchParentTypeID(db: Database, typeID: Int64) throws -> Int64? {
        try Int64.fetchOne(
            db,
            sql: "SELECT parent_type_id FROM \"type\" WHERE id = ?",
            arguments: [typeID]
        )
    }

    /// The type whose type{N} table holds this type's instances and whose
    /// fields supply the display value: the parent for an extension, the
    /// type itself otherwise.
    nonisolated static func fetchRootTypeID(db: Database, typeID: Int64) throws -> Int64 {
        try fetchParentTypeID(db: db, typeID: typeID) ?? typeID
    }

    /// The type's lineage, root first: `[typeID]`, or `[parent, typeID]` for
    /// an extension. An instance of the type has the fields and may enable
    /// the query types of every type in it.
    nonisolated static func fetchLineageTypeIDs(db: Database, typeID: Int64) throws -> [Int64] {
        if let parentTypeID = try fetchParentTypeID(db: db, typeID: typeID) {
            return [parentTypeID, typeID]
        }
        return [typeID]
    }

    /// The ids of a type's extensions (none for an extension), by id.
    nonisolated static func fetchExtensionTypeIDs(db: Database, parentTypeID: Int64) throws -> [Int64] {
        try Int64.fetchAll(
            db,
            sql: "SELECT id FROM \"type\" WHERE parent_type_id = ? ORDER BY id",
            arguments: [parentTypeID]
        )
    }

    /// The quoted name of the table holding the type's instances — the
    /// family's shared table. Reads and writes of ONE instance by id use it
    /// directly; a scan of the type's instances must also filter by
    /// instance_id_type_id.type_id (see `InstanceSearchTypeInfo.tableSource`).
    nonisolated static func instanceTableName(db: Database, typeID: Int64) throws -> String {
        "\"type\(try fetchRootTypeID(db: db, typeID: typeID))\""
    }

    /// The type's canonical name ("Parent.name" for an extension), or nil for
    /// an unknown type.
    nonisolated static func fetchCanonicalTypeName(db: Database, typeID: Int64) throws -> String? {
        try String.fetchOne(
            db,
            sql: """
                SELECT \(canonicalTypeNameSQL)
                FROM "type"
                LEFT JOIN "type" AS parent_type
                    ON parent_type.id = "type".parent_type_id
                WHERE "type".id = ?
                """,
            arguments: [typeID]
        )
    }

    /// The CSS an instance of the type renders with: the type's own, or —
    /// for an extension — the parent's followed by the extension's, so the
    /// extension overrides on conflict.
    nonisolated static func fetchEffectiveTypeCSS(db: Database, typeID: Int64) throws -> String {
        guard let row = try Row.fetchOne(
            db,
            sql: """
                SELECT COALESCE("type".css, '') AS css, COALESCE(parent_type.css, '') AS parent_css
                FROM "type"
                LEFT JOIN "type" AS parent_type
                    ON parent_type.id = "type".parent_type_id
                WHERE "type".id = ?
                """,
            arguments: [typeID]
        ) else { return "" }
        return Self.combinedTypeCSS(parentCSS: row["parent_css"], extensionCSS: row["css"])
    }

    /// A parent's CSS followed by an extension's (either may be empty).
    nonisolated static func combinedTypeCSS(parentCSS: String, extensionCSS: String) -> String {
        [parentCSS, extensionCSS].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func fetchEffectiveTypeCSS(typeID: Int64) throws -> String {
        try dbQueue.read { db in
            try Self.fetchEffectiveTypeCSS(db: db, typeID: typeID)
        }
    }

    /// Whether instances of the type are people: the built-in Person type or
    /// an extension of it.
    nonisolated static func isPersonFamilyType(db: Database, typeID: Int64) throws -> Bool {
        guard let personTypeID = try? fetchPersonTypeID(db: db) else { return false }
        return try fetchRootTypeID(db: db, typeID: typeID) == personTypeID
    }

    /// Whether the instance is a person (see `isPersonFamilyType`).
    nonisolated static func isPersonInstance(db: Database, instanceID: Int64) throws -> Bool {
        guard let typeID = try fetchTypeID(db: db, instanceID: instanceID) else { return false }
        return try isPersonFamilyType(db: db, typeID: typeID)
    }

    // MARK: - Names

    /// A type's — or, with `parentTypeID`, a type extension's — name,
    /// trimmed; or the error for a blank name, one that starts with a digit
    /// (`type:` reads a leading digit as an id), one containing a period (the
    /// canonical-name separator), or one already taken: among the ordinary
    /// types, or among the parent's extensions (case-insensitively, like
    /// `type:` matches). `excludingTypeID` is the type being renamed.
    nonisolated static func validatedTypeName(
        _ name: String,
        parentTypeID: Int64?,
        excludingTypeID: Int64? = nil,
        db: Database
    ) throws -> String {
        let noun = parentTypeID == nil ? "type" : "type extension"
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw DatabaseError(message: "A \(noun) name cannot be empty.")
        }
        if nameStartsWithDigit(trimmedName) {
            throw DatabaseError(message: "A \(noun) name cannot start with a digit.")
        }
        if trimmedName.contains(TYPE_EXTENSION_NAME_SEPARATOR) {
            throw DatabaseError(message: "A \(noun) name cannot contain a period.")
        }
        let isTaken = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                    SELECT 1 FROM "type"
                    WHERE name = ? COLLATE NOCASE
                        AND parent_type_id IS ?
                        AND id IS NOT ?
                )
                """,
            arguments: [trimmedName, parentTypeID, excludingTypeID]
        ) ?? false
        if isTaken {
            if let parentTypeID,
               let parentName = try String.fetchOne(db, sql: "SELECT name FROM \"type\" WHERE id = ?", arguments: [parentTypeID]) {
                throw DatabaseError(message: "\(parentName) already has an extension named \"\(trimmedName)\".")
            }
            throw DatabaseError(message: "A type named \"\(trimmedName)\" already exists.")
        }

        // Canonical names must stay unique too. New names can't contain a
        // period, but an ordinary type created before that rule may be named
        // like an extension ("Vocab.Verb") — and `type:` would then match
        // both. So an extension's canonical name may not equal an ordinary
        // type's name, whether the extension is being named or its parent
        // renamed.
        let clashingTypeName: String?
        if let parentTypeID {
            clashingTypeName = try String.fetchOne(
                db,
                sql: """
                    SELECT legacy.name
                    FROM "type" AS legacy
                    JOIN "type" AS parent ON parent.id = ?
                    WHERE legacy.parent_type_id IS NULL
                        AND legacy.name = (parent.name || '\(TYPE_EXTENSION_NAME_SEPARATOR)' || ?) COLLATE NOCASE
                    LIMIT 1
                    """,
                arguments: [parentTypeID, trimmedName]
            )
        } else if let excludingTypeID {
            clashingTypeName = try String.fetchOne(
                db,
                sql: """
                    SELECT legacy.name
                    FROM "type" AS legacy
                    JOIN "type" AS extension ON extension.parent_type_id = ?
                    WHERE legacy.parent_type_id IS NULL
                        AND legacy.name = (? || '\(TYPE_EXTENSION_NAME_SEPARATOR)' || extension.name) COLLATE NOCASE
                    LIMIT 1
                    """,
                arguments: [excludingTypeID, trimmedName]
            )
        } else {
            clashingTypeName = nil
        }
        if let clashingTypeName {
            throw DatabaseError(message: "A type named \"\(clashingTypeName)\" already exists.")
        }
        return trimmedName
    }

    /// Throws when `name` is already a field name where it would collide:
    /// in the type's own lineage, or — for a parent — in any of its
    /// extensions, whose instances carry the parent's fields too. (Two
    /// extensions of one parent may each have a field of the same name.)
    /// Field names key the template placeholders, so a duplicate would make
    /// `{{Name}}` ambiguous. `excludingFieldID` is the field being renamed.
    nonisolated static func ensureFieldNameAvailable(
        db: Database,
        typeID: Int64,
        name: String,
        excludingFieldID: Int64? = nil
    ) throws {
        let isTaken = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                    SELECT 1 FROM field
                    WHERE name = ?
                        AND id IS NOT ?
                        AND (
                            type_id = ?
                            OR type_id = (SELECT parent_type_id FROM "type" WHERE id = ?)
                            OR type_id IN (SELECT id FROM "type" WHERE parent_type_id = ?)
                        )
                )
                """,
            arguments: [name, excludingFieldID, typeID, typeID, typeID]
        ) ?? false
        if isTaken {
            throw DatabaseError(message: "A field named \"\(name)\" already exists.")
        }
    }

    // MARK: - Create / delete

    /// Creates an extension of `parentTypeID` named `name` (its canonical
    /// name is "Parent.name"): no fields, query types or CSS of its own yet.
    /// It starts with the parent's editor preferences — collapsed and sticky
    /// fields, pinned collections, query types enabled by default — which
    /// are its own from then on. Only an ordinary type or Person can be
    /// extended: not a map type, not another extension.
    func createTypeExtension(parentTypeID: Int64, name: String) throws -> FlashcardType {
        try dbQueue.write { db in
            guard let parent = try Row.fetchOne(
                db,
                sql: """
                    SELECT name, COALESCE(is_builtin, 0) AS is_builtin, parent_type_id
                    FROM "type"
                    WHERE id = ?
                    """,
                arguments: [parentTypeID]
            ) else {
                throw DatabaseError(message: "Type not found.")
            }
            if (parent["parent_type_id"] as Int64?) != nil {
                throw DatabaseError(message: "A type extension cannot itself be extended.")
            }
            let parentName = parent["name"] as String? ?? ""
            if ((parent["is_builtin"] as Int64?) ?? 0) != 0 && parentName != PERSON_TYPE_NAME {
                throw DatabaseError(message: "The built-in \(parentName) type cannot be extended.")
            }
            let trimmedName = try Self.validatedTypeName(name, parentTypeID: parentTypeID, db: db)

            try db.execute(
                sql: """
                    INSERT INTO "type" (name, css, parent_type_id)
                    VALUES (?, '', ?)
                    """,
                arguments: [trimmedName, parentTypeID]
            )
            let typeID = db.lastInsertedRowID

            for table in ["collapsed_field", "sticky_field"] {
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO \(table) (type_id, field_id)
                        SELECT ?, field_id FROM \(table) WHERE type_id = ?
                        """,
                    arguments: [typeID, parentTypeID]
                )
            }
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO pinned_collection (type_id, collection_id)
                    SELECT ?, collection_id FROM pinned_collection WHERE type_id = ?
                    """,
                arguments: [typeID, parentTypeID]
            )
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO type_query_default (type_id, query_type_id, is_enabled)
                    SELECT ?, query_type_id, is_enabled FROM type_query_default WHERE type_id = ?
                    """,
                arguments: [typeID, parentTypeID]
            )

            guard let created = try Self.fetchType(db: db, typeID: typeID) else {
                throw DatabaseError(message: "Failed to create the type extension.")
            }
            return created
        }
    }

    /// Deletes a type extension: its own fields (their columns leave the
    /// family's table), its query types (with every instance's queries of
    /// them and their SRS progress), its CSS and its editor preferences.
    /// `keepInstances` decides its instances' fate — true: they become plain
    /// instances of the parent type, keeping the parent's field values,
    /// queries, collections and (for people) relationships; false: they are
    /// deleted like any instance (a deleted person's references on other
    /// people become bare names).
    func deleteTypeExtension(typeID: Int64, keepInstances: Bool) throws {
        try dbQueue.write { db in
            try Self.deleteTypeExtension(db: db, typeID: typeID, keepInstances: keepInstances)
        }
    }

    static func deleteTypeExtension(db: Database, typeID: Int64, keepInstances: Bool) throws {
        guard let parentTypeID = try fetchParentTypeID(db: db, typeID: typeID) else {
            throw DatabaseError(message: "Type extension not found.")
        }

        if keepInstances {
            try db.execute(
                sql: "UPDATE instance_id_type_id SET type_id = ? WHERE type_id = ?",
                arguments: [parentTypeID, typeID]
            )
        } else {
            let instanceIDs = try Int64.fetchAll(
                db,
                sql: "SELECT instance_id FROM instance_id_type_id WHERE type_id = ?",
                arguments: [typeID]
            )
            for instanceID in instanceIDs {
                try deleteInstance(db: db, instanceID: instanceID)
            }
        }

        // The query rows of these query types cascade with them — for kept
        // instances that is exactly the extension-only part of their queries.
        try db.execute(sql: "DELETE FROM query_type WHERE type_id = ?", arguments: [typeID])

        let fieldIndices = try Int.fetchAll(
            db,
            sql: "SELECT field_index FROM field WHERE type_id = ? ORDER BY field_index",
            arguments: [typeID]
        )
        for fieldIndex in fieldIndices {
            try db.execute(sql: """
                ALTER TABLE "type\(parentTypeID)"
                DROP COLUMN "field\(fieldIndex)"
                """)
        }
        try db.execute(sql: "DELETE FROM field WHERE type_id = ?", arguments: [typeID])

        // pinned_collection / sticky_field / collapsed_field /
        // type_query_default rows cascade with the type row.
        try db.execute(sql: "DELETE FROM \"type\" WHERE id = ?", arguments: [typeID])
    }
}
