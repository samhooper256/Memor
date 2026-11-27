import Foundation
import GRDB
import MCP

enum MemorMCPTools {

    static func register(on server: Server, appDatabase: AppDatabase) async {
        let tools = allTools()

        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: tools)
        }

        await server.withMethodHandler(CallTool.self) { params in
            do {
                return try await dispatch(name: params.name, arguments: params.arguments ?? [:], appDatabase: appDatabase)
            } catch let error as MemorMCPToolError {
                return CallTool.Result(content: [.text(text: error.message, annotations: nil, _meta: nil)], isError: true)
            } catch let error as DatabaseError where error.message != nil {
                // AppDatabase's own validation throws (user-facing sentences) —
                // surface them as-is instead of the "SQLite error 1:" wrapper.
                return CallTool.Result(content: [.text(text: error.message ?? "", annotations: nil, _meta: nil)], isError: true)
            } catch {
                return CallTool.Result(content: [.text(text: "Unexpected error: \(error.localizedDescription)", annotations: nil, _meta: nil)], isError: true)
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    // MARK: - Dispatch

    private static func dispatch(name: String, arguments: [String: Value], appDatabase: AppDatabase) async throws -> CallTool.Result {
        switch name {

        // Types
        case "list_types":
            return try jsonResult(listTypes(appDatabase: appDatabase))
        case "get_type":
            let typeID = try arguments.requireInt64("type_id")
            let includeCode = try arguments.optionalBool("include_code") ?? false
            return try jsonResult(getType(typeID: typeID, includeCode: includeCode, appDatabase: appDatabase))
        case "update_type_css":
            return try updateTypeCSSTool(arguments: arguments, appDatabase: appDatabase)
        case "get_query_type":
            return try getQueryTypeTool(arguments: arguments, appDatabase: appDatabase)
        case "create_query_type":
            return try createQueryTypeTool(arguments: arguments, appDatabase: appDatabase)
        case "update_query_type":
            return try updateQueryTypeTool(arguments: arguments, appDatabase: appDatabase)
        case "delete_query_type":
            return try deleteQueryTypeTool(arguments: arguments, appDatabase: appDatabase)

        // Instances
        case "create_instance":
            let typeID = try arguments.requireInt64("type_id")
            let fieldValuesByID = try arguments.optionalInt64KeyedStringMap("field_values_by_field_id")
            let fieldValuesByName = try arguments.optionalStringKeyedStringMap("field_values_by_field_name")
            let queryTypeIDs = try arguments.optionalInt64Array("query_type_ids") ?? []
            let placement = try resolveNewInstancePlacement(arguments, appDatabase: appDatabase)
            let created = try createInstanceCore(
                typeID: typeID,
                fieldValuesByID: fieldValuesByID,
                fieldValuesByName: fieldValuesByName,
                queryTypeIDs: Set(queryTypeIDs),
                placement: placement,
                appDatabase: appDatabase
            )
            postDatabaseChange()
            return try jsonResult(created)
        case "create_instances":
            let items = try arguments.requireObjectArray("instances")
            // Resolved once, before the batch: a bad collection or priority
            // fails the whole call with nothing created.
            let placement = try resolveNewInstancePlacement(arguments, appDatabase: appDatabase)
            return try jsonResult(createInstances(items: items, placement: placement, appDatabase: appDatabase))
        case "update_instance":
            let instanceID = try arguments.requireInt64("instance_id")
            let fieldValuesByID = try arguments.optionalInt64KeyedStringMap("field_values_by_field_id")
            let fieldValuesByName = try arguments.optionalStringKeyedStringMap("field_values_by_field_name")
            let queryTypeIDs = try arguments.optionalInt64Array("query_type_ids").map(Set.init)
            return try jsonResult(updateInstance(
                instanceID: instanceID,
                fieldValuesByID: fieldValuesByID,
                fieldValuesByName: fieldValuesByName,
                queryTypeIDs: queryTypeIDs,
                appDatabase: appDatabase
            ))
        case "delete_instance":
            let instanceID = try arguments.requireInt64("instance_id")
            return try jsonResult(deleteInstance(instanceID: instanceID, appDatabase: appDatabase))
        case "get_instance":
            let instanceID = try arguments.requireInt64("instance_id")
            return try getInstanceResult(instanceID: instanceID, appDatabase: appDatabase)
        case "search_instances":
            let query = try arguments.requireString("query")
            return try jsonResult(searchInstances(
                query: query,
                limit: Int(try arguments.optionalInt64("limit") ?? 50),
                includeFieldValues: try arguments.optionalBool("include_field_values") ?? false,
                appDatabase: appDatabase
            ))
        case "change_instance_type":
            return try changeInstanceTypeTool(arguments: arguments, appDatabase: appDatabase)

        // Person
        case "update_person_relations":
            return try updatePersonRelations(arguments: arguments, appDatabase: appDatabase)
        case "update_person_offices":
            return try updatePersonOffices(arguments: arguments, appDatabase: appDatabase)

        // Offices
        case "list_offices":
            return try listOffices(arguments: arguments, appDatabase: appDatabase)
        case "create_office":
            return try createOfficeTool(arguments: arguments, appDatabase: appDatabase)
        case "update_office":
            return try updateOfficeTool(arguments: arguments, appDatabase: appDatabase)
        case "delete_office":
            return try deleteOfficeTool(arguments: arguments, appDatabase: appDatabase)

        // PointMap
        case "create_pointmap_instance":
            return try jsonResult(createPointMapInstance(
                title: try arguments.requireString("title"),
                description: try arguments.optionalString("description") ?? "",
                defaultCenterLat: try arguments.optionalDouble("default_center_lat") ?? 0,
                defaultCenterLng: try arguments.optionalDouble("default_center_lng") ?? 0,
                defaultZoom: try arguments.optionalDouble("default_zoom") ?? 2,
                showAllPointsInQuestion: try arguments.optionalBool("show_all_points_in_question") ?? true,
                pointSize: try parsePointSize(arguments.optionalString("point_size")) ?? .medium,
                pointItems: try arguments.optionalObjectArray("points") ?? [],
                boundaryIDs: try arguments.optionalInt64Array("boundary_ids") ?? [],
                appDatabase: appDatabase
            ))
        case "update_pointmap_instance":
            return try jsonResult(updatePointMapInstance(
                instanceID: try arguments.requireInt64("instance_id"),
                title: try arguments.optionalString("title"),
                description: try arguments.optionalString("description"),
                defaultCenterLat: try arguments.optionalDouble("default_center_lat"),
                defaultCenterLng: try arguments.optionalDouble("default_center_lng"),
                defaultZoom: try arguments.optionalDouble("default_zoom"),
                showAllPointsInQuestion: try arguments.optionalBool("show_all_points_in_question"),
                pointSize: try parsePointSize(arguments.optionalString("point_size")),
                boundaryIDs: try arguments.optionalInt64Array("boundary_ids"),
                appDatabase: appDatabase
            ))
        case "add_pointmap_point":
            return try jsonResult(addPointMapPoint(
                instanceID: try arguments.requireInt64("instance_id"),
                item: arguments,
                appDatabase: appDatabase
            ))
        case "update_pointmap_point":
            return try jsonResult(updatePointMapPoint(
                instanceID: try arguments.requireInt64("instance_id"),
                pointID: try arguments.optionalInt64("point_id"),
                attachmentID: try arguments.optionalInt64("attachment_id"),
                edits: try parsePointEdits(arguments),
                forwardEnabled: try arguments.optionalBool("forward_enabled"),
                reverseEnabled: try arguments.optionalBool("reverse_enabled"),
                appDatabase: appDatabase
            ))
        case "remove_pointmap_point":
            return try jsonResult(removePointMapPoint(
                instanceID: try arguments.requireInt64("instance_id"),
                pointID: try arguments.optionalInt64("point_id"),
                attachmentID: try arguments.optionalInt64("attachment_id"),
                appDatabase: appDatabase
            ))

        // Point library
        case "list_points":
            return try jsonResult(listPoints(
                search: try arguments.optionalString("search"),
                unusedOnly: try arguments.optionalBool("unused_only") ?? false,
                limit: Int(try arguments.optionalInt64("limit") ?? 200),
                appDatabase: appDatabase
            ))
        case "create_point":
            return try jsonResult(createPoint(
                properties: try parseNewPointProperties(arguments),
                appDatabase: appDatabase
            ))
        case "update_point":
            return try jsonResult(updatePoint(
                pointID: try arguments.requireInt64("point_id"),
                edits: try parsePointEdits(arguments),
                appDatabase: appDatabase
            ))
        case "delete_point":
            return try jsonResult(deletePoint(
                pointID: try arguments.requireInt64("point_id"),
                appDatabase: appDatabase
            ))

        // BoundaryMap
        case "create_boundarymap_instance":
            return try jsonResult(createBoundaryMapInstance(
                title: try arguments.requireString("title"),
                description: try arguments.optionalString("description") ?? "",
                defaultCenterLat: try arguments.optionalDouble("default_center_lat") ?? 0,
                defaultCenterLng: try arguments.optionalDouble("default_center_lng") ?? 0,
                defaultZoom: try arguments.optionalDouble("default_zoom") ?? 2,
                showAllBoundariesInQuestion: try arguments.optionalBool("show_all_boundaries_in_question") ?? true,
                boundaryItems: try arguments.optionalObjectArray("boundaries") ?? [],
                appDatabase: appDatabase
            ))
        case "update_boundarymap_instance":
            return try jsonResult(updateBoundaryMapInstance(
                instanceID: try arguments.requireInt64("instance_id"),
                title: try arguments.optionalString("title"),
                description: try arguments.optionalString("description"),
                defaultCenterLat: try arguments.optionalDouble("default_center_lat"),
                defaultCenterLng: try arguments.optionalDouble("default_center_lng"),
                defaultZoom: try arguments.optionalDouble("default_zoom"),
                showAllBoundariesInQuestion: try arguments.optionalBool("show_all_boundaries_in_question"),
                addBoundaryItems: try arguments.optionalObjectArray("add_boundaries"),
                removeAttachmentIDs: try arguments.optionalInt64Array("remove_attachment_ids"),
                setEnabledItems: try arguments.optionalObjectArray("set_enabled"),
                appDatabase: appDatabase
            ))
        case "list_boundary_sets":
            return try jsonResult(listBoundarySets(appDatabase: appDatabase))
        case "list_boundaries":
            return try jsonResult(listBoundaries(
                boundarySetID: try arguments.requireInt64("boundary_set_id"),
                nameContains: try arguments.optionalString("name_contains"),
                appDatabase: appDatabase
            ))
        case "set_boundary_color":
            return try jsonResult(setBoundaryColor(
                boundaryID: try arguments.requireInt64("boundary_id"),
                colorRaw: try arguments.requireString("color"),
                appDatabase: appDatabase
            ))
        case "create_boundary_set":
            return try jsonResult(createBoundarySet(
                name: try arguments.requireString("name"),
                features: try parseGeoJSONFeatures(arguments, key: "features", required: false),
                appDatabase: appDatabase
            ))
        case "rename_boundary_set":
            return try jsonResult(renameBoundarySet(
                boundarySetID: try arguments.requireInt64("boundary_set_id"),
                name: try arguments.requireString("name"),
                appDatabase: appDatabase
            ))
        case "delete_boundary_set":
            return try jsonResult(deleteBoundarySet(
                boundarySetID: try arguments.requireInt64("boundary_set_id"),
                appDatabase: appDatabase
            ))
        case "add_boundaries":
            return try jsonResult(addBoundaries(
                boundarySetID: try arguments.requireInt64("boundary_set_id"),
                features: try parseGeoJSONFeatures(arguments, key: "features", required: true),
                appDatabase: appDatabase
            ))
        case "rename_boundary":
            return try jsonResult(renameBoundary(
                boundaryID: try arguments.requireInt64("boundary_id"),
                name: try arguments.requireString("name"),
                appDatabase: appDatabase
            ))
        case "delete_boundary":
            return try jsonResult(deleteBoundary(
                boundaryID: try arguments.requireInt64("boundary_id"),
                appDatabase: appDatabase
            ))

        // Collections
        case "list_collections":
            return try jsonResult(listCollections(appDatabase: appDatabase))
        case "get_collection":
            let collectionID = try arguments.requireInt64("collection_id")
            return try jsonResult(getCollection(collectionID: collectionID, appDatabase: appDatabase))
        case "create_collection":
            let name = try arguments.requireString("name")
            return try jsonResult(createCollection(
                name: name,
                defaultPriority: try arguments.optionalInt64("default_priority"),
                appDatabase: appDatabase
            ))
        case "set_collection_default_priority":
            return try jsonResult(setCollectionDefaultPriorityTool(
                collectionID: try arguments.requireInt64("collection_id"),
                priority: try arguments.requireInt64("priority"),
                appDatabase: appDatabase
            ))
        case "delete_collection":
            let collectionID = try arguments.requireInt64("collection_id")
            return try jsonResult(deleteCollection(collectionID: collectionID, appDatabase: appDatabase))
        case "rename_collection":
            let collectionID = try arguments.requireInt64("collection_id")
            let newName = try arguments.requireString("new_name")
            return try jsonResult(renameCollection(collectionID: collectionID, newName: newName, appDatabase: appDatabase))
        case "add_instance_to_collection":
            let instanceID = try arguments.requireInt64("instance_id")
            let collectionID = try arguments.requireInt64("collection_id")
            return try jsonResult(addInstanceToCollection(instanceID: instanceID, collectionID: collectionID, appDatabase: appDatabase))
        case "add_instances_to_collection":
            let instanceIDs = try arguments.requireInt64Array("instance_ids")
            let collectionID = try arguments.requireInt64("collection_id")
            return try jsonResult(addInstancesToCollection(instanceIDs: instanceIDs, collectionID: collectionID, appDatabase: appDatabase))
        case "remove_instance_from_collection":
            let instanceID = try arguments.requireInt64("instance_id")
            let collectionID = try arguments.requireInt64("collection_id")
            return try jsonResult(removeInstanceFromCollection(instanceID: instanceID, collectionID: collectionID, appDatabase: appDatabase))

        // Queries
        case "search_queries":
            let query = try arguments.requireString("query")
            return try jsonResult(searchQueries(
                query: query,
                limit: Int(try arguments.optionalInt64("limit") ?? 50),
                appDatabase: appDatabase
            ))
        case "reset_due_dates":
            return try jsonResult(resetDueDates(
                search: try arguments.optionalString("search"),
                queryItems: try arguments.optionalObjectArray("queries"),
                appDatabase: appDatabase
            ))
        case "set_queries_enabled":
            return try jsonResult(setQueriesEnabled(
                enabled: try arguments.requireBool("enabled"),
                queryItems: try arguments.requireObjectArray("queries"),
                appDatabase: appDatabase
            ))
        case "set_query_priority":
            return try jsonResult(setQueryPriorityTool(
                priority: try arguments.requireInt64("priority"),
                search: try arguments.optionalString("search"),
                queryItems: try arguments.optionalObjectArray("queries"),
                appDatabase: appDatabase
            ))
        case "set_instance_priority":
            return try jsonResult(setInstancePriorityTool(
                priority: try arguments.requireInt64("priority"),
                search: try arguments.optionalString("search"),
                instanceIDs: try arguments.optionalInt64Array("instance_ids"),
                appDatabase: appDatabase
            ))
        case "set_max_interval":
            return try jsonResult(setMaxIntervalTool(
                instanceID: try arguments.requireInt64("instance_id"),
                maxInterval: try arguments.optionalInt64("max_interval"),
                appDatabase: appDatabase
            ))
        case "render_query":
            return try jsonResult(renderQuery(
                instanceID: try arguments.requireInt64("instance_id"),
                queryTypeID: try arguments.optionalInt64("query_type_id"),
                personKindRaw: try arguments.optionalString("person_kind"),
                personPartnershipID: try arguments.optionalInt64("partnership_id"),
                personOfficeID: try arguments.optionalInt64("office_id"),
                appDatabase: appDatabase
            ))
        case "describe_search_syntax":
            return try jsonResult(SearchSyntaxDTO(documentation: searchSyntaxDocumentation))

        // Stacks
        case "list_stacks":
            return try jsonResult(listStacks(
                includeCounts: try arguments.optionalBool("include_counts") ?? false,
                appDatabase: appDatabase
            ))
        case "create_stack":
            let name = try arguments.requireString("name")
            let search = try arguments.requireString("search")
            return try jsonResult(createStack(name: name, search: search, appDatabase: appDatabase))
        case "update_stack":
            let stackID = try arguments.requireInt64("stack_id")
            let newName = try arguments.optionalString("name")
            let newSearch = try arguments.optionalString("search")
            return try jsonResult(updateStack(stackID: stackID, name: newName, search: newSearch, appDatabase: appDatabase))
        case "delete_stack":
            let stackID = try arguments.requireInt64("stack_id")
            return try jsonResult(deleteStack(stackID: stackID, appDatabase: appDatabase))

        default:
            return CallTool.Result(content: [.text(text: "Unknown tool: \(name)", annotations: nil, _meta: nil)], isError: true)
        }
    }

    private static func jsonResult<T: Encodable>(_ value: T) throws -> CallTool.Result {
        let data = try encoder.encode(value)
        let string = String(data: data, encoding: .utf8) ?? "{}"
        return CallTool.Result(content: [.text(text: string, annotations: nil, _meta: nil)], isError: false)
    }

    // MARK: - Type tools

    private static func listTypes(appDatabase: AppDatabase) throws -> [TypeSummaryDTO] {
        let types = try appDatabase.fetchTypes()
        return types.map { TypeSummaryDTO($0) }
    }

    private static func getType(typeID: Int64, includeCode: Bool, appDatabase: AppDatabase) throws -> TypeDetailDTO {
        guard let type = try appDatabase.fetchType(typeID: typeID) else {
            throw MemorMCPToolError(message: "Type not found: \(typeID).")
        }
        // For a type extension both lists carry the inherited entries first.
        let fields = try appDatabase.fetchFields(forTypeID: typeID)
        let queryTypes = try appDatabase.fetchQueryTypes(forTypeID: typeID)
        let extensionTypeIDs = try appDatabase.fetchTypes().filter { $0.parentTypeID == type.id }.map(\.id)
        let inheritedCSS: String?
        if includeCode, let parentTypeID = type.parentTypeID {
            inheritedCSS = try appDatabase.fetchType(typeID: parentTypeID)?.css
        } else {
            inheritedCSS = nil
        }
        return TypeDetailDTO(
            id: type.id,
            name: type.name,
            description: type.description,
            isBuiltin: type.isBuiltin,
            isPointMap: type.name == POINTMAP_TYPE_NAME,
            isBoundaryMap: type.name == BOUNDARYMAP_TYPE_NAME,
            isPerson: type.isPerson,
            instanceCount: type.instanceCount,
            parentTypeID: type.parentTypeID,
            extensionTypeIDs: extensionTypeIDs.isEmpty ? nil : extensionTypeIDs,
            css: includeCode ? type.css : nil,
            inheritedCSS: inheritedCSS,
            fields: fields.map { FieldDTO($0) },
            queryTypes: queryTypes.map { QueryTypeDTO($0, includeCode: includeCode) },
            builtinQueryKinds: type.isPerson ? PersonQueryKind.allCases.map(\.rawValue) : nil
        )
    }

    // MARK: - Type code tools (CSS + query types)

    /// The type whose CSS / query types an agent may edit: any Object type or
    /// Person — not the map types, whose queries are fixed and don't use either
    /// (their type detail page is read-only too).
    private static func requireCodeEditableType(_ typeID: Int64, appDatabase: AppDatabase) throws -> FlashcardType {
        guard let type = try appDatabase.fetchType(typeID: typeID) else {
            throw MemorMCPToolError(message: "Type not found: \(typeID).")
        }
        if type.isBuiltin && !type.isPerson {
            throw MemorMCPToolError(message: "\(type.name) is a built-in map type: its queries are fixed, so it has no editable CSS or query types.")
        }
        return type
    }

    private static func requireQueryType(_ queryTypeID: Int64, appDatabase: AppDatabase) throws -> QueryType {
        guard let queryType = try appDatabase.fetchQueryType(queryTypeID: queryTypeID) else {
            throw MemorMCPToolError(message: "Query type not found: \(queryTypeID).")
        }
        return queryType
    }

    /// Trimmed and non-empty, like the Types page's name fields.
    private static func requireQueryTypeName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw MemorMCPToolError(message: "Query type name must not be empty.")
        }
        return name
    }

    private static func updateTypeCSSTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let type = try requireCodeEditableType(try arguments.requireInt64("type_id"), appDatabase: appDatabase)
        let css = try arguments.requireString("css")
        try appDatabase.updateTypeCSS(typeID: type.id, css: css)
        postDatabaseChange()
        return try jsonResult(["ok": Value.bool(true), "type_id": Value.int(Int(type.id))])
    }

    private static func getQueryTypeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let queryType = try requireQueryType(try arguments.requireInt64("query_type_id"), appDatabase: appDatabase)
        return try jsonResult(QueryTypeDetailDTO(queryType))
    }

    private static func createQueryTypeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let type = try requireCodeEditableType(try arguments.requireInt64("type_id"), appDatabase: appDatabase)
        let name = try requireQueryTypeName(try arguments.requireString("name"))
        let questionHTML = try arguments.optionalString("question_html")
        let answerHTML = try arguments.optionalString("answer_html")

        let created: QueryType
        if let sourceID = try arguments.optionalInt64("copy_from_query_type_id") {
            let source = try requireQueryType(sourceID, appDatabase: appDatabase)
            // The type's own query types, or — for a type extension — one it
            // inherits from its parent; the copy belongs to `type` either way.
            guard source.typeID == type.id || source.typeID == type.parentTypeID else {
                throw MemorMCPToolError(message: "copy_from_query_type_id \(sourceID) belongs to a different type (\(source.typeID)); it must be a query type of type \(type.id)\(type.isExtension ? " or of its parent type" : "").")
            }
            created = try appDatabase.duplicateQueryType(sourceQueryTypeID: sourceID, name: name, intoTypeID: type.id)
        } else {
            created = try appDatabase.createQueryType(forTypeID: type.id, name: name)
        }
        // Explicit HTML overrides the generated default / the copied source.
        if let questionHTML {
            try appDatabase.updateQuestionHTML(forQueryTypeID: created.id, questionHTML: questionHTML)
        }
        if let answerHTML {
            try appDatabase.updateAnswerHTML(forQueryTypeID: created.id, answerHTML: answerHTML)
        }
        postDatabaseChange()
        return try jsonResult(QueryTypeDetailDTO(try requireQueryType(created.id, appDatabase: appDatabase)))
    }

    private static func updateQueryTypeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let queryType = try requireQueryType(try arguments.requireInt64("query_type_id"), appDatabase: appDatabase)
        _ = try requireCodeEditableType(queryType.typeID, appDatabase: appDatabase)
        let name = try arguments.optionalString("name").map { try requireQueryTypeName($0) }
        let questionHTML = try arguments.optionalString("question_html")
        let answerHTML = try arguments.optionalString("answer_html")
        guard name != nil || questionHTML != nil || answerHTML != nil else {
            throw MemorMCPToolError(message: "Provide at least one of name / question_html / answer_html.")
        }
        if let name {
            try appDatabase.renameQueryType(queryTypeID: queryType.id, to: name)
        }
        if let questionHTML {
            try appDatabase.updateQuestionHTML(forQueryTypeID: queryType.id, questionHTML: questionHTML)
        }
        if let answerHTML {
            try appDatabase.updateAnswerHTML(forQueryTypeID: queryType.id, answerHTML: answerHTML)
        }
        postDatabaseChange()
        return try jsonResult(QueryTypeDetailDTO(try requireQueryType(queryType.id, appDatabase: appDatabase)))
    }

    private static func deleteQueryTypeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let queryType = try requireQueryType(try arguments.requireInt64("query_type_id"), appDatabase: appDatabase)
        _ = try requireCodeEditableType(queryType.typeID, appDatabase: appDatabase)
        let removedQueryCount = try appDatabase.fetchQueryCount(forQueryTypeID: queryType.id)
        try appDatabase.deleteQueryType(queryTypeID: queryType.id)
        postDatabaseChange()
        return try jsonResult([
            "ok": Value.bool(true),
            "removed_query_count": Value.int(removedQueryCount),
        ])
    }

    // MARK: - Instance tools

    /// Creates one instance without posting a database-change notification, so
    /// `create_instances` can batch many creations behind a single post.
    private static func createInstanceCore(
        typeID: Int64,
        fieldValuesByID: [Int64: String]?,
        fieldValuesByName: [String: String]?,
        queryTypeIDs: Set<Int64>,
        placement: NewInstancePlacement,
        appDatabase: AppDatabase
    ) throws -> CreatedInstanceDTO {
        guard let type = try appDatabase.fetchType(typeID: typeID) else {
            throw MemorMCPToolError(message: "Type not found: \(typeID).")
        }
        if type.name == POINTMAP_TYPE_NAME {
            throw MemorMCPToolError(message: "Use create_pointmap_instance to create PointMap instances.")
        }
        if type.name == BOUNDARYMAP_TYPE_NAME {
            throw MemorMCPToolError(message: "Use create_boundarymap_instance to create BoundaryMap instances.")
        }
        if fieldValuesByID == nil && fieldValuesByName == nil {
            throw MemorMCPToolError(message: "Provide at least one of `field_values_by_field_id` or `field_values_by_field_name`.")
        }
        let fieldValues = try resolveFieldValues(
            typeID: typeID,
            byID: fieldValuesByID,
            byName: fieldValuesByName,
            appDatabase: appDatabase
        )
        if type.isPerson {
            try validatePersonSexValues(typeID: typeID, fieldValues: fieldValues, appDatabase: appDatabase)
        }
        let instanceID = try appDatabase.makeInstance(
            forTypeID: typeID,
            fieldValuesByFieldID: fieldValues,
            queryTypeIDs: queryTypeIDs
        )
        let priority = try applyPlacement(placement, to: instanceID, appDatabase: appDatabase)
        return CreatedInstanceDTO(
            instanceID: instanceID,
            typeID: typeID,
            priority: priority,
            collectionIds: placement.collectionIDs
        )
    }

    /// Where create_instance(s) put a new instance and at what priority.
    /// Resolved once per call, before anything is created, so an unknown
    /// collection or a bad priority creates nothing.
    private struct NewInstancePlacement {
        var collectionIDs: [Int64]
        var priority: Int?
    }

    private static func resolveNewInstancePlacement(
        _ arguments: [String: Value],
        appDatabase: AppDatabase
    ) throws -> NewInstancePlacement {
        let priority = try arguments.optionalInt64("priority").map { try validatedPriority($0) }
        let ids = try arguments.optionalInt64Array("collection_ids") ?? []
        let names = try arguments.optionalStringArray("collection_names") ?? []
        var collectionIDs: [Int64] = []
        if !ids.isEmpty || !names.isEmpty {
            let collections = try appDatabase.fetchCollections()
            for id in ids {
                guard collections.contains(where: { $0.id == id }) else {
                    throw MemorMCPToolError(message: "Collection not found: \(id).")
                }
                if !collectionIDs.contains(id) { collectionIDs.append(id) }
            }
            for name in names {
                guard let match = collections.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw MemorMCPToolError(message: "Collection not found: \"\(name)\".")
                }
                if !collectionIDs.contains(match.id) { collectionIDs.append(match.id) }
            }
        }
        return NewInstancePlacement(collectionIDs: collectionIDs, priority: priority)
    }

    /// Adds the new instance to the placement's collections (each new
    /// membership raises its priority to the collection's default) and then
    /// sets the explicit priority, when given, as the final word — as in the
    /// editor, where a priority lowered after checking a collection stays
    /// lowered. Returns the instance's resulting priority.
    private static func applyPlacement(
        _ placement: NewInstancePlacement,
        to instanceID: Int64,
        appDatabase: AppDatabase
    ) throws -> Int {
        for collectionID in placement.collectionIDs {
            try appDatabase.addInstance(instanceID, toCollectionID: collectionID)
        }
        if let priority = placement.priority {
            _ = try appDatabase.setInstancePriority(instanceIDs: [instanceID], priority: priority)
            return priority
        }
        return try appDatabase.fetchInstancePriority(instanceID: instanceID)
    }

    private static func createInstances(
        items: [[String: Value]],
        placement: NewInstancePlacement,
        appDatabase: AppDatabase
    ) throws -> [BatchCreateResultDTO] {
        if items.isEmpty {
            throw MemorMCPToolError(message: "`instances` must contain at least one item.")
        }
        var results: [BatchCreateResultDTO] = []
        results.reserveCapacity(items.count)
        var anySucceeded = false
        for (index, item) in items.enumerated() {
            do {
                let typeID = try item.requireInt64("type_id")
                let fieldValuesByID = try item.optionalInt64KeyedStringMap("field_values_by_field_id")
                let fieldValuesByName = try item.optionalStringKeyedStringMap("field_values_by_field_name")
                let queryTypeIDs = Set(try item.optionalInt64Array("query_type_ids") ?? [])
                let created = try createInstanceCore(
                    typeID: typeID,
                    fieldValuesByID: fieldValuesByID,
                    fieldValuesByName: fieldValuesByName,
                    queryTypeIDs: queryTypeIDs,
                    placement: placement,
                    appDatabase: appDatabase
                )
                anySucceeded = true
                results.append(BatchCreateResultDTO(
                    index: index,
                    ok: true,
                    instanceID: created.instanceID,
                    typeID: created.typeID,
                    error: nil
                ))
            } catch {
                results.append(BatchCreateResultDTO(
                    index: index,
                    ok: false,
                    instanceID: nil,
                    typeID: nil,
                    error: toolErrorMessage(from: error)
                ))
            }
        }
        if anySucceeded {
            postDatabaseChange()
        }
        return results
    }

    private static func updateInstance(
        instanceID: Int64,
        fieldValuesByID: [Int64: String]?,
        fieldValuesByName: [String: String]?,
        queryTypeIDs: Set<Int64>?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        // Map instances have no field table, so detect them before
        // fetchInstanceEditorData (which would throw an unhelpful SQL error).
        if try appDatabase.fetchPointMapInstanceTitle(instanceID: instanceID) != nil {
            throw MemorMCPToolError(message: "Use update_pointmap_instance / update_pointmap_point to edit PointMap instances.")
        }
        if try appDatabase.fetchBoundaryMapInstanceTitle(instanceID: instanceID) != nil {
            throw MemorMCPToolError(message: "Use update_boundarymap_instance to edit BoundaryMap instances.")
        }
        let current = try appDatabase.fetchInstanceEditorData(instanceID: instanceID)

        var mergedFieldValues = current.fieldValuesByFieldID
        if fieldValuesByID != nil || fieldValuesByName != nil {
            let updates = try resolveFieldValues(
                typeID: current.typeID,
                byID: fieldValuesByID,
                byName: fieldValuesByName,
                appDatabase: appDatabase
            )
            mergedFieldValues.merge(updates) { _, new in new }
        }
        let mergedQueryTypeIDs = queryTypeIDs ?? current.enabledQueryTypeIDs

        // Person field edits must run through savePersonInstance: a Sex change
        // flips the person's role on their children (or is blocked as a
        // contradiction), which the generic field write would silently skip.
        let type = try appDatabase.fetchType(typeID: current.typeID)
        if type?.isPerson == true {
            try validatePersonSexValues(typeID: current.typeID, fieldValues: mergedFieldValues, appDatabase: appDatabase)
            let personData = try appDatabase.fetchPersonEditorData(instanceID: instanceID)
            do {
                _ = try appDatabase.savePersonInstance(
                    instanceID: instanceID,
                    fieldValuesByFieldID: mergedFieldValues,
                    queryTypeIDs: mergedQueryTypeIDs,
                    relations: personData.relations,
                    builtinEnabledKinds: personData.enabledStandaloneBuiltinKinds
                )
            } catch let error as PersonSaveError {
                let messages = error.conflicts
                    .map { "\($0.displayName): \($0.kind.description)" }
                    .joined(separator: "; ")
                throw MemorMCPToolError(message: "The change contradicts existing relationship data; nothing was saved. \(messages)")
            }
            postDatabaseChange()
            return OkDTO()
        }

        try appDatabase.updateInstance(
            instanceID: instanceID,
            fieldValuesByFieldID: mergedFieldValues,
            queryTypeIDs: mergedQueryTypeIDs
        )
        postDatabaseChange()
        return OkDTO()
    }

    private static func deleteInstance(instanceID: Int64, appDatabase: AppDatabase) throws -> OkDTO {
        try appDatabase.deleteInstance(instanceID: instanceID)
        postDatabaseChange()
        return OkDTO()
    }

    private static func changeInstanceTypeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let instanceIDs = try arguments.requireInt64Array("instance_ids")
        if instanceIDs.isEmpty {
            throw MemorMCPToolError(message: "`instance_ids` must contain at least one instance.")
        }
        if let duplicate = firstDuplicate(in: instanceIDs) {
            throw MemorMCPToolError(message: "`instance_ids` contains instance \(duplicate) more than once.")
        }
        let destTypeID = try arguments.requireInt64("dest_type_id")

        // Infer the source type from the first instance; changeInstanceType verifies
        // every other instance matches it.
        guard let sourceTypeID = try appDatabase.fetchTypeID(instanceID: instanceIDs[0]) else {
            throw MemorMCPToolError(message: "Instance not found: \(instanceIDs[0]).")
        }
        if let expected = try arguments.optionalInt64("source_type_id"), expected != sourceTypeID {
            throw MemorMCPToolError(message: "Instance \(instanceIDs[0]) is of type \(sourceTypeID), not the given source_type_id \(expected).")
        }
        guard let sourceType = try appDatabase.fetchType(typeID: sourceTypeID) else {
            throw MemorMCPToolError(message: "Type not found: \(sourceTypeID).")
        }
        guard let destType = try appDatabase.fetchType(typeID: destTypeID) else {
            throw MemorMCPToolError(message: "Type not found: \(destTypeID).")
        }
        if sourceType.isMapType {
            throw MemorMCPToolError(message: "\(sourceType.name) instances cannot be converted to another type.")
        }
        if destType.isMapType {
            throw MemorMCPToolError(message: "Instances cannot be converted to \(destType.name). Valid destinations are Object types, Person, and their extensions.")
        }
        // A person stays a person: Person <-> its extensions only.
        if sourceType.isPerson && !destType.isPerson {
            throw MemorMCPToolError(message: "\(sourceType.name) instances are people and can only be converted between Person and its extensions, not to \(destType.name).")
        }

        let sourceFields = try appDatabase.fetchFields(forTypeID: sourceTypeID)
        let destFields = try appDatabase.fetchFields(forTypeID: destTypeID)
        let fieldMapping = try resolveIDMapping(
            byID: try arguments.optionalInt64KeyedInt64Map("field_mapping_by_field_id"),
            byName: try arguments.optionalStringKeyedStringMap("field_mapping_by_field_name"),
            destOptions: destFields.map { (id: $0.id, name: $0.name) },
            sourceOptions: sourceFields.map { (id: $0.id, name: $0.name) },
            byIDArgName: "field_mapping_by_field_id",
            byNameArgName: "field_mapping_by_field_name",
            noun: "field"
        )

        let enabledQueryTypeIDs = Set(try arguments.optionalInt64Array("query_type_ids") ?? [])
        let destQueryTypes = try appDatabase.fetchQueryTypes(forTypeID: destTypeID)
        for queryTypeID in enabledQueryTypeIDs.sorted() where !destQueryTypes.contains(where: { $0.id == queryTypeID }) {
            throw MemorMCPToolError(message: "Unknown destination query type id \(queryTypeID) in `query_type_ids`.")
        }
        let sourceQueryTypes = try appDatabase.fetchQueryTypes(forTypeID: sourceTypeID)
        let copyDataSources = try resolveIDMapping(
            byID: try arguments.optionalInt64KeyedInt64Map("copy_data_from_by_query_type_id"),
            byName: try arguments.optionalStringKeyedStringMap("copy_data_from_by_query_type_name"),
            destOptions: destQueryTypes.map { (id: $0.id, name: $0.name) },
            sourceOptions: sourceQueryTypes.map { (id: $0.id, name: $0.name) },
            byIDArgName: "copy_data_from_by_query_type_id",
            byNameArgName: "copy_data_from_by_query_type_name",
            noun: "query type"
        )
        for destQueryTypeID in copyDataSources.keys.sorted() where !enabledQueryTypeIDs.contains(destQueryTypeID) {
            let name = destQueryTypes.first { $0.id == destQueryTypeID }?.name ?? String(destQueryTypeID)
            throw MemorMCPToolError(message: "copy_data_from names destination query type `\(name)`, which is not enabled — include it in `query_type_ids` or drop the entry.")
        }

        try appDatabase.changeInstanceType(
            instanceIDs: instanceIDs,
            sourceTypeID: sourceTypeID,
            destTypeID: destTypeID,
            fieldMapping: fieldMapping.mapValues { Optional($0) },
            enabledDestQueryTypeIDs: enabledQueryTypeIDs,
            queryDataSources: copyDataSources,
            removeFromCollections: try arguments.optionalBool("remove_from_collections") ?? false
        )
        postDatabaseChange()
        return try jsonResult(ChangeTypeResultDTO(
            convertedCount: instanceIDs.count,
            sourceTypeID: sourceTypeID,
            destTypeID: destTypeID
        ))
    }

    private static func getInstanceResult(instanceID: Int64, appDatabase: AppDatabase) throws -> CallTool.Result {
        if let pointMap = try appDatabase.fetchPointMapInstance(instanceID: instanceID) {
            var dto = PointMapInstanceDTO(
                pointMap,
                pointsByID: try appDatabase.fetchPoints(ids: pointMap.points.map(\.pointID))
            )
            dto.priority = try appDatabase.fetchInstancePriority(instanceID: instanceID)
            return try jsonResult(dto)
        }
        if let boundaryMap = try appDatabase.fetchBoundaryMapInstance(instanceID: instanceID) {
            var dto = BoundaryMapInstanceDTO(boundaryMap)
            dto.priority = try appDatabase.fetchInstancePriority(instanceID: instanceID)
            return try jsonResult(dto)
        }
        return try jsonResult(getInstance(instanceID: instanceID, appDatabase: appDatabase))
    }

    private static func getInstance(instanceID: Int64, appDatabase: AppDatabase) throws -> InstanceDetailDTO {
        let data = try appDatabase.fetchInstanceEditorData(instanceID: instanceID)
        guard let type = try appDatabase.fetchType(typeID: data.typeID) else {
            throw MemorMCPToolError(message: "Type not found: \(data.typeID).")
        }
        let fields = try appDatabase.fetchFields(forTypeID: data.typeID)
        let fieldRows = fields.map { field in
            InstanceFieldValueDTO(
                fieldID: field.id,
                name: field.name,
                value: data.fieldValuesByFieldID[field.id] ?? ""
            )
        }

        let queryTypes = try appDatabase.fetchQueryTypes(forTypeID: data.typeID)
        let srsInfoByQueryTypeID = Dictionary(
            uniqueKeysWithValues: try appDatabase.fetchQuerySRSInfo(forInstanceID: instanceID).map { ($0.queryTypeID, $0) }
        )
        let instancePriority = try appDatabase.fetchInstancePriority(instanceID: instanceID)
        let queryPriorities = try appDatabase.fetchQueryPriorities(forInstanceID: instanceID)
        let queries = queryTypes.map { queryType in
            let srs = srsInfoByQueryTypeID[queryType.id]
            let ownPriority = queryPriorities[queryType.id]
            return InstanceQueryInfoDTO(
                queryTypeID: queryType.id,
                name: queryType.name,
                enabled: data.enabledQueryTypeIDs.contains(queryType.id),
                interval: srs?.interval,
                queryState: srs?.queryState.rawValue,
                lastAnsweredTimestamp: srs?.lastAnsweredTimestamp,
                priority: ownPriority,
                effectivePriority: ownPriority.map { max($0, instancePriority) }
            )
        }

        var relations: PersonRelationsDTO? = nil
        var builtinQueries: [PersonBuiltinQueryDTO]? = nil
        if type.isPerson {
            let personData = try appDatabase.fetchPersonEditorData(instanceID: instanceID)
            relations = PersonRelationsDTO(
                relations: personData.relations,
                displayNames: personData.displayNamesByInstanceID,
                officeNames: personData.officeNamesByID
            )
            builtinQueries = try appDatabase.fetchPersonBuiltinQueryInfos(instanceID: instanceID)
                .map { PersonBuiltinQueryDTO($0, instancePriority: instancePriority) }
        }

        return InstanceDetailDTO(
            instanceID: data.instanceID,
            typeID: data.typeID,
            typeName: type.name,
            priority: instancePriority,
            maxInterval: data.maxInterval,
            fields: fieldRows,
            enabledQueryTypeIds: data.enabledQueryTypeIDs.sorted(),
            queries: queries,
            relations: relations,
            builtinQueries: builtinQueries
        )
    }

    private static func searchInstances(
        query: String,
        limit: Int,
        includeFieldValues: Bool,
        appDatabase: AppDatabase
    ) throws -> [InstanceSearchSectionDTO] {
        guard limit >= 1 else {
            throw MemorMCPToolError(message: "`limit` must be at least 1.")
        }
        let sections = try appDatabase.searchInstances(query: query)
        var remaining = limit
        return try sections.map { section in
            let totalCount = section.instances.count
            let taken = Array(section.instances.prefix(remaining))
            remaining -= taken.count

            // Map types have no text fields, so fetchFields returns [] for them
            // and we skip the per-instance value lookups.
            var typeFields: [TypeField] = []
            if includeFieldValues, !taken.isEmpty {
                typeFields = try appDatabase.fetchFields(forTypeID: section.typeID)
            }

            let instances = try taken.map { instance -> InstanceSearchResultDTO in
                var fields: [InstanceFieldValueDTO]? = nil
                if !typeFields.isEmpty {
                    let data = try appDatabase.fetchInstanceEditorData(instanceID: instance.id)
                    fields = typeFields.map { field in
                        InstanceFieldValueDTO(
                            fieldID: field.id,
                            name: field.name,
                            value: data.fieldValuesByFieldID[field.id] ?? ""
                        )
                    }
                }
                return InstanceSearchResultDTO(id: instance.id, displayValue: instance.displayValue, fields: fields)
            }

            return InstanceSearchSectionDTO(
                typeID: section.typeID,
                typeName: section.typeName,
                totalCount: totalCount,
                truncated: instances.count < totalCount,
                instances: instances
            )
        }
    }

    // MARK: - Person tools

    /// Rejects Person sex values the normalizer would otherwise silently
    /// coerce (anything but male/female, case-insensitive).
    private static func validatePersonSexValues(
        typeID: Int64,
        fieldValues: [Int64: String],
        appDatabase: AppDatabase
    ) throws {
        let sexFieldIDs = try appDatabase.fetchFields(forTypeID: typeID)
            .filter { $0.fieldType == .sex }
            .map(\.id)
        for fieldID in sexFieldIDs {
            guard let raw = fieldValues[fieldID] else { continue }
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !v.isEmpty && v != "male" && v != "female" {
                throw MemorMCPToolError(message: "Sex must be \"Male\" or \"Female\" (got \"\(raw)\").")
            }
        }
    }

    /// Parses a slot value: {"instance_id": n} | {"name": "..."} | null.
    private static func parsePersonRef(_ value: Value, argumentLabel: String) throws -> PersonRef? {
        if value.isNull { return nil }
        if let obj = value.objectValue {
            if let idValue = obj["instance_id"], let id = idValue.intValue {
                return .instance(Int64(id))
            }
            if let nameValue = obj["name"], let name = nameValue.stringValue {
                return .bare(name)
            }
        }
        throw MemorMCPToolError(message: "`\(argumentLabel)` must be {\"instance_id\": n}, {\"name\": \"...\"}, or null.")
    }

    /// Parses one entry of a person list (children, predecessors, successors):
    /// an integer instance id, a bare-name string, or the object form used by
    /// slots.
    private static func parsePersonListRef(_ value: Value, argumentLabel: String) throws -> PersonRef {
        if let id = value.intValue { return .instance(Int64(id)) }
        if let name = value.stringValue { return .bare(name) }
        if let obj = value.objectValue {
            if let idValue = obj["instance_id"], let id = idValue.intValue { return .instance(Int64(id)) }
            if let nameValue = obj["name"], let name = nameValue.stringValue { return .bare(name) }
        }
        throw MemorMCPToolError(message: "Every entry in `\(argumentLabel)` must be an instance id, a name string, or {\"instance_id\"}/{\"name\"}.")
    }

    /// Parses one succession entry: an integer instance id (stint resolved at
    /// save — AUTO-ADD / single stint / error when ambiguous), a bare-name
    /// string, or an object form; {"instance_id", "person_office_id"} names a
    /// specific stint of the peer.
    private static func parseSuccessionPeer(_ value: Value, argumentLabel: String) throws -> PersonSuccessionPeer {
        if let id = value.intValue { return .instance(Int64(id)) }
        if let name = value.stringValue { return .bare(name) }
        if let obj = value.objectValue {
            if let idValue = obj["instance_id"], let id = idValue.intValue {
                // A PRESENT person_office_id must parse (string ints coerce,
                // like optionalInt64) — silently dropping a malformed one
                // would degrade the entry to the ambiguous .instance
                // shorthand and discard the caller's explicit stint.
                if let holdingValue = obj["person_office_id"] {
                    guard let holdingID = holdingValue.intValue
                        ?? holdingValue.stringValue.flatMap({ Int($0) }) else {
                        throw MemorMCPToolError(message: "`\(argumentLabel)`: person_office_id must be an integer (the peer's person_office row id from get_instance).")
                    }
                    return .holding(holdingID: Int64(holdingID), instanceID: Int64(id))
                }
                return .instance(Int64(id))
            }
            if let nameValue = obj["name"], let name = nameValue.stringValue { return .bare(name) }
        }
        throw MemorMCPToolError(message: "Every entry in `\(argumentLabel)` must be an instance id, a name string, {\"instance_id\"}/{\"name\"}, or {\"instance_id\", \"person_office_id\"} naming a specific stint of the peer.")
    }

    /// Parses an optional array of succession entries (nil = key absent).
    private static func parseSuccessionPeerArray(
        _ item: [String: Value],
        key: String,
        label: String
    ) throws -> [PersonSuccessionPeer]? {
        guard let value = item[key] else { return nil }
        guard let values = value.arrayValue else {
            throw MemorMCPToolError(message: "`\(label).\(key)` must be an array of instance ids, name strings, and/or {\"instance_id\", \"person_office_id\"} objects.")
        }
        return try values.map { try parseSuccessionPeer($0, argumentLabel: "\(label).\(key)") }
    }

    /// Full-state relationship editor: a present key replaces that slot; an
    /// absent key keeps it. A present `partnerships` array is the COMPLETE list
    /// (omitted existing ids are removed; items without partnership_id create).
    /// Runs the same save routine as the UI, so propagation and contradiction
    /// blocking behave identically; conflicts come back as a structured error.
    private static func updatePersonRelations(
        arguments: [String: Value],
        appDatabase: AppDatabase
    ) throws -> CallTool.Result {
        let instanceID = try arguments.requireInt64("instance_id")
        let current = try appDatabase.fetchPersonEditorData(instanceID: instanceID)
        var relations = current.relations

        if let value = arguments["mother"] {
            relations.mother = try parsePersonRef(value, argumentLabel: "mother")
        }
        if let value = arguments["father"] {
            relations.father = try parsePersonRef(value, argumentLabel: "father")
        }
        if let value = arguments["adoptive_mother"] {
            relations.adoptiveMother = try parsePersonRef(value, argumentLabel: "adoptive_mother")
        }
        if let value = arguments["adoptive_father"] {
            relations.adoptiveFather = try parsePersonRef(value, argumentLabel: "adoptive_father")
        }

        if let items = try arguments.optionalObjectArray("partnerships") {
            var newPartners: [PersonPartnerDraft] = []
            for (index, item) in items.enumerated() {
                let label = "partnerships[\(index)]"
                let partnershipID = try item.optionalInt64("partnership_id")
                let existing = partnershipID.flatMap { id in
                    current.relations.partners.first { $0.partnershipID == id }
                }
                if partnershipID != nil && existing == nil {
                    throw MemorMCPToolError(message: "\(label): partnership_id \(partnershipID!) does not belong to instance \(instanceID).")
                }
                var partner: PersonRef
                if let value = item["partner"] {
                    guard let parsed = try parsePersonRef(value, argumentLabel: "\(label).partner") else {
                        throw MemorMCPToolError(message: "\(label).partner cannot be null.")
                    }
                    partner = parsed
                } else if let existing {
                    partner = existing.partner
                } else {
                    throw MemorMCPToolError(message: "\(label): new partnerships require `partner`.")
                }
                var children: [PersonChildDraft]
                if let childValues = item["children"]?.arrayValue {
                    children = try childValues.map {
                        PersonChildDraft(rowID: nil, child: try parsePersonListRef($0, argumentLabel: "\(label).children"))
                    }
                } else {
                    children = existing?.children ?? []
                }
                newPartners.append(PersonPartnerDraft(
                    partnershipID: partnershipID,
                    partner: partner,
                    isMarried: try item.optionalBool("is_married") ?? existing?.isMarried ?? false,
                    startText: try item.optionalString("start") ?? existing?.startText ?? "",
                    endText: try item.optionalString("end") ?? existing?.endText ?? "",
                    children: children,
                    isChildrenQueryEnabled: try item.optionalBool("children_query_enabled")
                        ?? existing?.isChildrenQueryEnabled ?? false
                ))
            }
            relations.partners = newPartners
        }

        if let childValues = arguments["ungrouped_children"]?.arrayValue {
            relations.ungroupedChildren = try childValues.map {
                PersonChildDraft(rowID: nil, child: try parsePersonListRef($0, argumentLabel: "ungrouped_children"))
            }
        }

        return try savePersonRelations(relations, current: current, appDatabase: appDatabase)
    }

    /// The shared tail of update_person_relations and update_person_offices:
    /// saves the edited relations over the person's current fields and query
    /// enablement, then returns the refreshed relations — or, when the save
    /// is blocked, the structured `contradictions` error with nothing written.
    /// (Office edits alone can't contradict anything, but field/relationship
    /// state rides the same save, so both tools report it alike.)
    private static func savePersonRelations(
        _ relations: PersonRelationsDraft,
        current: PersonEditorData,
        appDatabase: AppDatabase
    ) throws -> CallTool.Result {
        do {
            let result = try appDatabase.savePersonInstance(
                instanceID: current.instanceID,
                fieldValuesByFieldID: current.fieldValuesByFieldID,
                queryTypeIDs: current.enabledQueryTypeIDs,
                relations: relations,
                builtinEnabledKinds: current.enabledStandaloneBuiltinKinds
            )
            postDatabaseChange()
            let updated = try appDatabase.fetchPersonEditorData(instanceID: current.instanceID)
            return try jsonResult(UpdatePersonRelationsResultDTO(
                instanceId: result.instanceID,
                resetQueryCount: result.resetQueryCount,
                relations: PersonRelationsDTO(
                    relations: updated.relations,
                    displayNames: updated.displayNamesByInstanceID,
                    officeNames: updated.officeNamesByID
                )
            ))
        } catch let error as PersonSaveError {
            let conflicts = error.conflicts.map { conflict in
                PersonConflictDTO(
                    instanceId: conflict.instanceID,
                    displayName: conflict.displayName,
                    message: conflict.kind.description
                )
            }
            let data = try encoder.encode(["contradictions": conflicts])
            let text = String(data: data, encoding: .utf8) ?? "{}"
            return CallTool.Result(
                content: [.text(text: "The change contradicts existing relationship data; nothing was saved. \(text)", annotations: nil, _meta: nil)],
                isError: true
            )
        }
    }

    /// Full-state office editing for one Person: `offices` is the COMPLETE
    /// ordered list of STINTS (a person may hold the same office multiple
    /// times; an omitted stint is REMOVED with its succession links, and the
    /// office's shared per-office query SRS dies with its LAST stint).
    /// Items name an EXISTING office by office_id or office_name and match an
    /// existing stint by person_office_id — items without one consume the
    /// person's remaining unmatched stints of that office positionally, and
    /// left-over items create new stints. Absent sub-keys inherit from the
    /// MATCHED stint. Predecessors/successors are instance ids, bare-name
    /// strings, and/or explicit peer-stint objects; a plain instance id
    /// AUTO-ADDS the office to a non-holder and errors when the peer is a
    /// multi-stint holder (bare names carry no reciprocity).
    private static func updatePersonOffices(
        arguments: [String: Value],
        appDatabase: AppDatabase
    ) throws -> CallTool.Result {
        let instanceID = try arguments.requireInt64("instance_id")
        let current = try appDatabase.fetchPersonEditorData(instanceID: instanceID)
        var relations = current.relations

        guard let items = try arguments.optionalObjectArray("offices") else {
            throw MemorMCPToolError(message: "`offices` is required (pass [] to remove every office).")
        }

        let allOffices = try appDatabase.fetchOffices()
        var itemOfficeIDs: [Int64] = []
        for (index, item) in items.enumerated() {
            let label = "offices[\(index)]"
            if let id = try item.optionalInt64("office_id") {
                guard allOffices.contains(where: { $0.id == id }) else {
                    throw MemorMCPToolError(message: "\(label): office_id \(id) does not exist. Use list_offices or create_office first.")
                }
                itemOfficeIDs.append(id)
            } else if let name = try item.optionalString("office_name") {
                // The stored name or what it displays (a name may hold HTML).
                guard let office = allOffices.first(where: {
                    $0.name.caseInsensitiveCompare(name) == .orderedSame
                        || $0.displayName.caseInsensitiveCompare(name) == .orderedSame
                }) else {
                    throw MemorMCPToolError(message: "\(label): no office named \u{201C}\(name)\u{201D} exists. Use create_office first (offices are never created implicitly).")
                }
                itemOfficeIDs.append(office.id)
            } else {
                throw MemorMCPToolError(message: "\(label): exactly one of office_id / office_name is required.")
            }
        }

        // Match items to existing stints. Pass 1: explicit person_office_id
        // claims (validated against this person + the item's office). Pass 2:
        // id-less items consume the remaining unmatched stints of their
        // office positionally; left-overs become new stints.
        var claimedHoldingIDs: Set<Int64> = []
        var matchedByItemIndex: [Int: PersonOfficeDraft] = [:]
        for (index, item) in items.enumerated() {
            let label = "offices[\(index)]"
            guard let holdingID = try item.optionalInt64("person_office_id") else { continue }
            guard let existing = current.relations.offices.first(where: { $0.personOfficeID == holdingID }) else {
                throw MemorMCPToolError(message: "\(label): person_office_id \(holdingID) is not one of this person's office stints (see get_instance).")
            }
            guard existing.officeID == itemOfficeIDs[index] else {
                throw MemorMCPToolError(message: "\(label): person_office_id \(holdingID) belongs to a different office than the item names.")
            }
            guard claimedHoldingIDs.insert(holdingID).inserted else {
                throw MemorMCPToolError(message: "\(label): person_office_id \(holdingID) is listed twice.")
            }
            matchedByItemIndex[index] = existing
        }
        for (index, item) in items.enumerated() {
            guard try item.optionalInt64("person_office_id") == nil else { continue }
            let officeID = itemOfficeIDs[index]
            guard let existing = current.relations.offices.first(where: {
                $0.officeID == officeID
                    && $0.personOfficeID != nil
                    && !claimedHoldingIDs.contains($0.personOfficeID!)
            }) else { continue }
            claimedHoldingIDs.insert(existing.personOfficeID!)
            matchedByItemIndex[index] = existing
        }

        var newOffices: [PersonOfficeDraft] = []
        for (index, item) in items.enumerated() {
            let label = "offices[\(index)]"
            let existing = matchedByItemIndex[index]
            newOffices.append(PersonOfficeDraft(
                personOfficeID: existing?.personOfficeID,
                officeID: itemOfficeIDs[index],
                whenBegan: try item.optionalString("when_began") ?? existing?.whenBegan ?? "",
                whenEnded: try item.optionalString("when_ended") ?? existing?.whenEnded ?? "",
                note: try item.optionalString("note") ?? existing?.note ?? "",
                predecessors: try parseSuccessionPeerArray(item, key: "predecessors", label: label) ?? existing?.predecessors ?? [],
                successors: try parseSuccessionPeerArray(item, key: "successors", label: label) ?? existing?.successors ?? [],
                isQueryEnabled: try item.optionalBool("query_enabled") ?? existing?.isQueryEnabled ?? false
            ))
        }
        relations.offices = newOffices

        return try savePersonRelations(relations, current: current, appDatabase: appDatabase)
    }

    // MARK: - Office tools

    private static func listOffices(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let query = try arguments.optionalString("query")
        let offices = try appDatabase.fetchOffices(matching: query)
        return try jsonResult(offices.map { OfficeSummaryDTO($0) })
    }

    private static func createOfficeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let name = try arguments.requireString("name")
        let description = try arguments.optionalString("description") ?? ""
        let officeID = try appDatabase.createOffice(name: name, description: description)
        postDatabaseChange()
        guard let office = try appDatabase.fetchOffice(officeID: officeID) else {
            throw MemorMCPToolError(message: "Failed to fetch the created office.")
        }
        return try jsonResult(OfficeSummaryDTO(office))
    }

    private static func updateOfficeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let officeID = try arguments.requireInt64("office_id")
        let name = try arguments.optionalString("name")
        let description = try arguments.optionalString("description")
        guard name != nil || description != nil else {
            throw MemorMCPToolError(message: "Provide at least one of name / description.")
        }
        if let name {
            try appDatabase.renameOffice(officeID: officeID, name: name)
        }
        if let description {
            try appDatabase.setOfficeDescription(officeID: officeID, description: description)
        }
        postDatabaseChange()
        guard let office = try appDatabase.fetchOffice(officeID: officeID) else {
            throw MemorMCPToolError(message: "Office \(officeID) not found.")
        }
        return try jsonResult(OfficeSummaryDTO(office))
    }

    private static func deleteOfficeTool(arguments: [String: Value], appDatabase: AppDatabase) throws -> CallTool.Result {
        let officeID = try arguments.requireInt64("office_id")
        let holderCount = try appDatabase.fetchOffice(officeID: officeID)?.holderCount ?? 0
        let resetCount = try appDatabase.deleteOffice(officeID: officeID)
        postDatabaseChange()
        return try jsonResult([
            "ok": Value.bool(true),
            "removed_holder_count": Value.int(holderCount),
            "reset_query_count": Value.int(resetCount),
        ])
    }

    // MARK: - PointMap tools

    private static func validateCoordinates(latitude: Double, longitude: Double) throws {
        guard latitude >= -90, latitude <= 90 else {
            throw MemorMCPToolError(message: "latitude must be between -90 and 90.")
        }
        guard longitude >= -180, longitude <= 180 else {
            throw MemorMCPToolError(message: "longitude must be between -180 and 180.")
        }
    }

    /// Runs the database layer's point validation, with its failures reworded
    /// for a tool caller (argument names instead of form labels).
    private static func validatedPointProperties(_ properties: PointProperties) throws -> PointProperties {
        try validateCoordinates(latitude: properties.latitude, longitude: properties.longitude)
        do {
            return try AppDatabase.validatedPointProperties(properties)
        } catch let error as AppDatabase.PointValidationError {
            throw MemorMCPToolError(
                message: error.message == "Name is required." ? "`name` must not be empty." : error.message
            )
        }
    }

    /// A NEW point's fields, from a tool's arguments or a `points` item: name
    /// and coordinates required; hint, description and source optional.
    private static func parseNewPointProperties(_ item: [String: Value]) throws -> PointProperties {
        try validatedPointProperties(PointProperties(
            name: try item.requireString("name"),
            hint: try item.optionalString("hint") ?? "",
            latitude: try item.requireDouble("latitude"),
            longitude: try item.requireDouble("longitude"),
            description: try item.optionalString("description") ?? "",
            source: try item.optionalString("source") ?? ""
        ))
    }

    /// The point fields an update tool was given; nil = leave as it is.
    private struct PointEdits {
        var name: String?
        var hint: String?
        var latitude: Double?
        var longitude: Double?
        var description: String?
        var source: String?

        var isEmpty: Bool {
            name == nil && hint == nil && latitude == nil && longitude == nil && description == nil && source == nil
        }

        func applied(to properties: PointProperties) -> PointProperties {
            var edited = properties
            if let name { edited.name = name }
            if let hint { edited.hint = hint }
            if let latitude { edited.latitude = latitude }
            if let longitude { edited.longitude = longitude }
            if let description { edited.description = description }
            if let source { edited.source = source }
            return edited
        }
    }

    private static func parsePointEdits(_ arguments: [String: Value]) throws -> PointEdits {
        PointEdits(
            name: try arguments.optionalString("name"),
            hint: try arguments.optionalString("hint"),
            latitude: try arguments.optionalDouble("latitude"),
            longitude: try arguments.optionalDouble("longitude"),
            description: try arguments.optionalString("description"),
            source: try arguments.optionalString("source")
        )
    }

    /// The keys that describe a NEW point. An item naming an existing point by
    /// `point_id` must carry none of them: which one would win is not for the
    /// tool to guess.
    private static let newPointFieldKeys = ["name", "latitude", "longitude", "hint", "description", "source"]

    private static func rejectNewPointFields(in item: [String: Value]) throws {
        let given = newPointFieldKeys.filter { item[$0] != nil }
        guard given.isEmpty else {
            throw MemorMCPToolError(message: "Give either `point_id` (an existing point) or a new point's fields (\(given.joined(separator: ", "))), not both. To change an existing point use update_point.")
        }
    }

    /// The attachment a per-PointMap point tool addresses — by `attachment_id`
    /// (the point's id on that instance) or by the library `point_id` it
    /// shows. Exactly one.
    private static func resolvePointAttachment(
        instanceID: Int64,
        pointID: Int64?,
        attachmentID: Int64?,
        appDatabase: AppDatabase
    ) throws -> PointMapPoint {
        guard (pointID == nil) != (attachmentID == nil) else {
            throw MemorMCPToolError(message: "Give exactly one of `point_id` (the point's library id) or `attachment_id` (its id on this PointMap instance).")
        }
        guard let current = try appDatabase.fetchPointMapInstance(instanceID: instanceID) else {
            throw MemorMCPToolError(message: "No PointMap instance with id \(instanceID).")
        }
        if let attachmentID {
            guard let attached = current.points.first(where: { $0.id == attachmentID }) else {
                throw MemorMCPToolError(message: "No point with attachment_id \(attachmentID) on PointMap instance \(instanceID).")
            }
            return attached
        }
        guard let attached = current.points.first(where: { $0.pointID == pointID }) else {
            throw MemorMCPToolError(message: "Point \(pointID ?? 0) is not on PointMap instance \(instanceID).")
        }
        return attached
    }

    // Parses an optional point_size argument ("small"/"medium"/"large") into the enum.
    // Returns nil when the argument is absent (so update can preserve the current value);
    // throws on an unrecognized value.
    private static func parsePointSize(_ raw: String?) throws -> PointMapPointSize? {
        guard let raw else { return nil }
        guard let size = PointMapPointSize(rawValue: raw) else {
            throw MemorMCPToolError(message: "`point_size` must be one of: small, medium, large.")
        }
        return size
    }

    private static func validateBoundaryIDs(_ boundaryIDs: [Int64], appDatabase: AppDatabase) throws {
        guard !boundaryIDs.isEmpty else { return }
        let knownIDs = Set(try appDatabase.fetchAllBoundaryOptions().map(\.id))
        let unknownIDs = boundaryIDs.filter { !knownIDs.contains($0) }
        if !unknownIDs.isEmpty {
            throw MemorMCPToolError(message: "Unknown boundary id(s): \(unknownIDs.map(String.init).joined(separator: ", ")). Use list_boundary_sets and list_boundaries to discover boundaries.")
        }
    }

    private static func createPointMapInstance(
        title: String,
        description: String,
        defaultCenterLat: Double,
        defaultCenterLng: Double,
        defaultZoom: Double,
        showAllPointsInQuestion: Bool,
        pointSize: PointMapPointSize,
        pointItems: [[String: Value]],
        boundaryIDs: [Int64],
        appDatabase: AppDatabase
    ) throws -> CreatedPointMapInstanceDTO {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemorMCPToolError(message: "`title` must not be empty.")
        }
        // Each item is an existing library point (`point_id`) to attach, or a
        // new point's fields to create and attach. Everything is checked
        // before anything is written.
        var existingPoints: [AppDatabase.PointMapAttachmentDraft] = []
        var newPoints: [AppDatabase.PointMapPointDraft] = []
        for (index, item) in pointItems.enumerated() {
            do {
                let forwardEnabled = try item.optionalBool("forward_enabled") ?? true
                let reverseEnabled = try item.optionalBool("reverse_enabled") ?? false
                if let pointID = try item.optionalInt64("point_id") {
                    try rejectNewPointFields(in: item)
                    existingPoints.append(AppDatabase.PointMapAttachmentDraft(
                        pointID: pointID, forwardEnabled: forwardEnabled, reverseEnabled: reverseEnabled
                    ))
                } else {
                    newPoints.append(AppDatabase.PointMapPointDraft(
                        properties: try parseNewPointProperties(item),
                        forwardEnabled: forwardEnabled,
                        reverseEnabled: reverseEnabled
                    ))
                }
            } catch let error as MemorMCPToolError {
                throw MemorMCPToolError(message: "points[\(index)]: \(error.message)")
            }
        }
        let existingIDs = existingPoints.map(\.pointID)
        guard Set(existingIDs).count == existingIDs.count else {
            throw MemorMCPToolError(message: "`points` names the same point_id more than once; a PointMap shows a point at most once.")
        }
        let knownPoints = try appDatabase.fetchPoints(ids: existingIDs)
        let unknownIDs = existingIDs.filter { knownPoints[$0] == nil }
        guard unknownIDs.isEmpty else {
            throw MemorMCPToolError(message: "Unknown point id(s): \(unknownIDs.map(String.init).joined(separator: ", ")). Use list_points to discover points.")
        }
        try validateBoundaryIDs(boundaryIDs, appDatabase: appDatabase)
        // One transaction: the existing points are attached first, in the
        // order given, then the new ones are created and attached.
        let instanceID = try appDatabase.makePointMapInstance(
            title: title,
            description: description,
            defaultCenterLat: defaultCenterLat,
            defaultCenterLng: defaultCenterLng,
            defaultZoom: defaultZoom,
            showAllPointsInQuestion: showAllPointsInQuestion,
            pointSize: pointSize,
            points: existingPoints,
            newPoints: newPoints,
            boundaryIDs: boundaryIDs
        )
        postDatabaseChange()
        return CreatedPointMapInstanceDTO(instanceID: instanceID, pointCount: existingPoints.count + newPoints.count)
    }

    private static func updatePointMapInstance(
        instanceID: Int64,
        title: String?,
        description: String?,
        defaultCenterLat: Double?,
        defaultCenterLng: Double?,
        defaultZoom: Double?,
        showAllPointsInQuestion: Bool?,
        pointSize: PointMapPointSize?,
        boundaryIDs: [Int64]?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        guard let current = try appDatabase.fetchPointMapInstance(instanceID: instanceID) else {
            throw MemorMCPToolError(message: "No PointMap instance with id \(instanceID).")
        }
        if let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemorMCPToolError(message: "`title` must not be empty.")
        }
        if let boundaryIDs {
            try validateBoundaryIDs(boundaryIDs, appDatabase: appDatabase)
        }
        try appDatabase.updatePointMapInstance(
            instanceID: instanceID,
            title: title ?? current.instance.title,
            description: description ?? current.instance.description,
            defaultCenterLat: defaultCenterLat ?? current.instance.defaultCenterLat,
            defaultCenterLng: defaultCenterLng ?? current.instance.defaultCenterLng,
            defaultZoom: defaultZoom ?? current.instance.defaultZoom,
            showAllPointsInQuestion: showAllPointsInQuestion ?? current.instance.showAllPointsInQuestion,
            pointSize: pointSize ?? current.instance.pointSize,
            // The instance's points are not this tool's business: nothing
            // listed, nothing removed.
            points: [],
            removedPointIDs: [],
            boundaryIDs: boundaryIDs ?? current.boundaryIDs
        )
        postDatabaseChange()
        return OkDTO()
    }

    /// add_pointmap_point: attaches an existing library point (`point_id`) to
    /// the instance, or creates a new point from the given fields and
    /// attaches that.
    private static func addPointMapPoint(
        instanceID: Int64,
        item: [String: Value],
        appDatabase: AppDatabase
    ) throws -> PointMapPointRefDTO {
        guard try appDatabase.fetchPointMapInstanceTitle(instanceID: instanceID) != nil else {
            throw MemorMCPToolError(message: "No PointMap instance with id \(instanceID).")
        }
        let forwardEnabled = try item.optionalBool("forward_enabled") ?? true
        let reverseEnabled = try item.optionalBool("reverse_enabled") ?? false

        if let pointID = try item.optionalInt64("point_id") {
            try rejectNewPointFields(in: item)
            guard try appDatabase.fetchPoints(ids: [pointID])[pointID] != nil else {
                throw MemorMCPToolError(message: "No point with id \(pointID). Use list_points to discover points.")
            }
            let result = try appDatabase.attachPoints(
                pointIDs: [pointID], toPointMap: instanceID,
                forwardEnabled: forwardEnabled, reverseEnabled: reverseEnabled
            )
            guard result.alreadyThere.isEmpty else {
                throw MemorMCPToolError(message: "Point \(pointID) is already on PointMap instance \(instanceID); use update_pointmap_point to change its query directions there.")
            }
            guard let attachment = try appDatabase.fetchPointMapUsages(pointID: pointID)
                .first(where: { $0.instanceID == instanceID }) else {
                throw MemorMCPToolError(message: "Point \(pointID) could not be added to PointMap instance \(instanceID).")
            }
            postDatabaseChange()
            return PointMapPointRefDTO(
                instanceID: instanceID, pointID: pointID, attachmentID: attachment.attachmentID, createdPoint: false
            )
        }

        let ids = try appDatabase.addPointMapPoint(
            instanceID: instanceID,
            properties: try parseNewPointProperties(item),
            forwardEnabled: forwardEnabled,
            reverseEnabled: reverseEnabled
        )
        postDatabaseChange()
        return PointMapPointRefDTO(
            instanceID: instanceID, pointID: ids.pointID, attachmentID: ids.attachmentID, createdPoint: true
        )
    }

    /// update_pointmap_point: the given point fields are written to the
    /// shared point (re-read first, so fields not given are kept); the
    /// directions are this instance's.
    private static func updatePointMapPoint(
        instanceID: Int64,
        pointID: Int64?,
        attachmentID: Int64?,
        edits: PointEdits,
        forwardEnabled: Bool?,
        reverseEnabled: Bool?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        let attached = try resolvePointAttachment(
            instanceID: instanceID, pointID: pointID, attachmentID: attachmentID, appDatabase: appDatabase
        )
        var properties: PointProperties?
        if !edits.isEmpty {
            guard let current = try appDatabase.fetchPoints(ids: [attached.pointID])[attached.pointID] else {
                throw MemorMCPToolError(message: "No point with id \(attached.pointID).")
            }
            properties = try validatedPointProperties(edits.applied(to: current.properties))
        }
        try appDatabase.updatePointMapPoint(
            instanceID: instanceID,
            attachmentID: attached.id,
            properties: properties,
            forwardEnabled: forwardEnabled,
            reverseEnabled: reverseEnabled
        )
        postDatabaseChange()
        return OkDTO()
    }

    /// remove_pointmap_point: the point leaves this PointMap (its queries
    /// here go, with their progress); the point itself stays in the library.
    private static func removePointMapPoint(
        instanceID: Int64,
        pointID: Int64?,
        attachmentID: Int64?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        let attached = try resolvePointAttachment(
            instanceID: instanceID, pointID: pointID, attachmentID: attachmentID, appDatabase: appDatabase
        )
        try appDatabase.detachPointMapPoint(instanceID: instanceID, attachmentID: attached.id)
        postDatabaseChange()
        return OkDTO()
    }

    // MARK: - Point library tools

    private static func pointDTO(pointID: Int64, appDatabase: AppDatabase) throws -> PointDTO {
        guard let point = try appDatabase.fetchPoints(ids: [pointID])[pointID] else {
            throw MemorMCPToolError(message: "No point with id \(pointID).")
        }
        return PointDTO(point, pointMaps: try appDatabase.fetchPointMapUsages(pointID: pointID))
    }

    /// list_points: the library, optionally narrowed the way Manage Points'
    /// search box and "Unused only" narrow it.
    private static func listPoints(
        search: String?,
        unusedOnly: Bool,
        limit: Int,
        appDatabase: AppDatabase
    ) throws -> PointListDTO {
        guard limit >= 1 else {
            throw MemorMCPToolError(message: "`limit` must be at least 1.")
        }
        let matching = try appDatabase.fetchPointLibraryRows().filter { row in
            (!unusedOnly || row.pointMaps.isEmpty) && ManagedPointRow(row).matches(search ?? "")
        }
        let taken = matching.prefix(limit)
        return PointListDTO(
            totalCount: matching.count,
            truncated: taken.count < matching.count,
            points: taken.map { PointDTO($0.point, pointMaps: $0.pointMaps) }
        )
    }

    private static func createPoint(properties: PointProperties, appDatabase: AppDatabase) throws -> PointDTO {
        let pointID = try appDatabase.createPoint(properties)
        postDatabaseChange()
        return try pointDTO(pointID: pointID, appDatabase: appDatabase)
    }

    private static func updatePoint(pointID: Int64, edits: PointEdits, appDatabase: AppDatabase) throws -> PointDTO {
        guard let current = try appDatabase.fetchPoints(ids: [pointID])[pointID] else {
            throw MemorMCPToolError(message: "No point with id \(pointID).")
        }
        guard !edits.isEmpty else {
            throw MemorMCPToolError(message: "Give at least one of name, hint, latitude, longitude, description, source.")
        }
        try appDatabase.updatePoint(id: pointID, try validatedPointProperties(edits.applied(to: current.properties)))
        postDatabaseChange()
        return try pointDTO(pointID: pointID, appDatabase: appDatabase)
    }

    private static func deletePoint(pointID: Int64, appDatabase: AppDatabase) throws -> DeletedPointDTO {
        guard try appDatabase.fetchPoints(ids: [pointID])[pointID] != nil else {
            throw MemorMCPToolError(message: "No point with id \(pointID).")
        }
        // Read before the delete: this is what the cascade removes.
        let usage = try appDatabase.fetchPointUsage(pointIDs: [pointID])
        try appDatabase.deletePoints(ids: [pointID])
        postDatabaseChange()
        return DeletedPointDTO(usage: usage)
    }

    // MARK: - BoundaryMap tools

    private static func parseBoundaryDraft(_ item: [String: Value]) throws -> AppDatabase.BoundaryMapBoundaryDraft {
        AppDatabase.BoundaryMapBoundaryDraft(
            boundaryID: try item.requireInt64("boundary_id"),
            forwardEnabled: try item.optionalBool("forward_enabled") ?? true,
            reverseEnabled: try item.optionalBool("reverse_enabled") ?? false
        )
    }

    private static func createBoundaryMapInstance(
        title: String,
        description: String,
        defaultCenterLat: Double,
        defaultCenterLng: Double,
        defaultZoom: Double,
        showAllBoundariesInQuestion: Bool,
        boundaryItems: [[String: Value]],
        appDatabase: AppDatabase
    ) throws -> CreatedBoundaryMapInstanceDTO {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemorMCPToolError(message: "`title` must not be empty.")
        }
        let drafts = try boundaryItems.enumerated().map { index, item in
            do {
                return try parseBoundaryDraft(item)
            } catch let error as MemorMCPToolError {
                throw MemorMCPToolError(message: "boundaries[\(index)]: \(error.message)")
            }
        }
        try validateBoundaryIDs(drafts.map(\.boundaryID), appDatabase: appDatabase)
        let instanceID = try appDatabase.makeBoundaryMapInstance(
            title: title,
            description: description,
            defaultCenterLat: defaultCenterLat,
            defaultCenterLng: defaultCenterLng,
            defaultZoom: defaultZoom,
            showAllBoundariesInQuestion: showAllBoundariesInQuestion,
            boundaries: drafts
        )
        postDatabaseChange()
        return CreatedBoundaryMapInstanceDTO(instanceID: instanceID, attachmentCount: drafts.count)
    }

    private static func updateBoundaryMapInstance(
        instanceID: Int64,
        title: String?,
        description: String?,
        defaultCenterLat: Double?,
        defaultCenterLng: Double?,
        defaultZoom: Double?,
        showAllBoundariesInQuestion: Bool?,
        addBoundaryItems: [[String: Value]]?,
        removeAttachmentIDs: [Int64]?,
        setEnabledItems: [[String: Value]]?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        guard let current = try appDatabase.fetchBoundaryMapInstance(instanceID: instanceID) else {
            throw MemorMCPToolError(message: "No BoundaryMap instance with id \(instanceID).")
        }
        if let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemorMCPToolError(message: "`title` must not be empty.")
        }

        var attachments = current.attachments
        if let removeAttachmentIDs {
            let knownIDs = Set(attachments.map(\.id))
            let unknownIDs = removeAttachmentIDs.filter { !knownIDs.contains($0) }
            if !unknownIDs.isEmpty {
                throw MemorMCPToolError(message: "No attachment(s) with id(s) \(unknownIDs.map(String.init).joined(separator: ", ")) on BoundaryMap instance \(instanceID).")
            }
            let removeSet = Set(removeAttachmentIDs)
            attachments.removeAll { removeSet.contains($0.id) }
        }
        if let setEnabledItems {
            for item in setEnabledItems {
                let attachmentID = try item.requireInt64("attachment_id")
                guard let index = attachments.firstIndex(where: { $0.id == attachmentID }) else {
                    throw MemorMCPToolError(message: "No attachment with id \(attachmentID) on BoundaryMap instance \(instanceID).")
                }
                if let forward = try item.optionalBool("forward_enabled") {
                    attachments[index].forwardEnabled = forward
                }
                if let reverse = try item.optionalBool("reverse_enabled") {
                    attachments[index].reverseEnabled = reverse
                }
            }
        }

        var newDrafts: [AppDatabase.BoundaryMapBoundaryDraft] = []
        if let addBoundaryItems {
            newDrafts = try addBoundaryItems.enumerated().map { index, item in
                do {
                    return try parseBoundaryDraft(item)
                } catch let error as MemorMCPToolError {
                    throw MemorMCPToolError(message: "add_boundaries[\(index)]: \(error.message)")
                }
            }
            try validateBoundaryIDs(newDrafts.map(\.boundaryID), appDatabase: appDatabase)
        }

        try appDatabase.updateBoundaryMapInstance(
            instanceID: instanceID,
            title: title ?? current.instance.title,
            description: description ?? current.instance.description,
            defaultCenterLat: defaultCenterLat ?? current.instance.defaultCenterLat,
            defaultCenterLng: defaultCenterLng ?? current.instance.defaultCenterLng,
            defaultZoom: defaultZoom ?? current.instance.defaultZoom,
            showAllBoundariesInQuestion: showAllBoundariesInQuestion ?? current.instance.showAllBoundariesInQuestion,
            existingAttachments: attachments,
            newBoundaries: newDrafts
        )
        postDatabaseChange()
        return OkDTO()
    }

    private static func listBoundarySets(appDatabase: AppDatabase) throws -> [BoundarySetDTO] {
        try appDatabase.fetchBoundarySets().map { try boundarySetDTO($0, appDatabase: appDatabase) }
    }

    private static func boundarySetDTO(_ set: BoundarySet, appDatabase: AppDatabase) throws -> BoundarySetDTO {
        BoundarySetDTO(set, usage: try appDatabase.fetchBoundaryUsage(setID: set.id))
    }

    private static func requireBoundarySet(_ boundarySetID: Int64, appDatabase: AppDatabase) throws -> BoundarySet {
        guard let set = try appDatabase.fetchBoundarySets().first(where: { $0.id == boundarySetID }) else {
            throw MemorMCPToolError(message: "No boundary set with id \(boundarySetID). Use list_boundary_sets to discover sets.")
        }
        return set
    }

    private static func requireBoundary(_ boundaryID: Int64, appDatabase: AppDatabase) throws -> Boundary {
        guard let boundary = try appDatabase.fetchAllBoundaryOptions()
            .first(where: { $0.id == boundaryID })?.boundary else {
            throw MemorMCPToolError(message: "No boundary with id \(boundaryID). Use list_boundary_sets and list_boundaries to discover boundaries.")
        }
        return boundary
    }

    /// The boundary layer reports its own validation failures (blank names,
    /// built-in protection, …) as BoundaryImportError; surface the message.
    private static func mappingBoundaryErrors<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as AppDatabase.BoundaryImportError {
            throw MemorMCPToolError(message: error.message)
        }
    }

    /// Re-encodes the inline GeoJSON `features` argument (a Feature array or
    /// a FeatureCollection) and runs it through the same validator as a file
    /// upload. A plain encoder on purpose: the shared one's snake-case key
    /// strategy would rewrite GeoJSON property keys before validation.
    private static func parseGeoJSONFeatures(
        _ arguments: [String: Value],
        key: String,
        required: Bool
    ) throws -> [AppDatabase.ImportedBoundaryFeature] {
        guard let value = arguments[key], !value.isNull else {
            if required {
                throw MemorMCPToolError(message: "Missing argument `\(key)`.")
            }
            return []
        }
        // An explicit `[]` means the same as omitting an optional argument.
        if !required, case .array(let items) = value, items.isEmpty {
            return []
        }
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            throw MemorMCPToolError(message: "Argument `\(key)` could not be encoded as JSON.")
        }
        do {
            return try AppDatabase.parseUploadedBoundaryFile(data: data)
        } catch let error as AppDatabase.BoundaryImportError {
            throw MemorMCPToolError(message: "Invalid `\(key)`: \(error.message)")
        }
    }

    private static func createBoundarySet(
        name: String,
        features: [AppDatabase.ImportedBoundaryFeature],
        appDatabase: AppDatabase
    ) throws -> BoundarySetDTO {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MemorMCPToolError(message: "`name` must not be blank.")
        }
        let setID = try mappingBoundaryErrors {
            try appDatabase.importBoundarySet(name: trimmed, features: features)
        }
        postDatabaseChange()
        return try boundarySetDTO(try requireBoundarySet(setID, appDatabase: appDatabase), appDatabase: appDatabase)
    }

    private static func renameBoundarySet(
        boundarySetID: Int64,
        name: String,
        appDatabase: AppDatabase
    ) throws -> BoundarySetDTO {
        let set = try requireBoundarySet(boundarySetID, appDatabase: appDatabase)
        if set.isBuiltin {
            throw MemorMCPToolError(message: "The built-in \"\(set.name)\" set cannot be renamed.")
        }
        try mappingBoundaryErrors {
            try appDatabase.renameBoundarySet(id: boundarySetID, newName: name)
        }
        postDatabaseChange()
        return try boundarySetDTO(try requireBoundarySet(boundarySetID, appDatabase: appDatabase), appDatabase: appDatabase)
    }

    private static func deleteBoundarySet(
        boundarySetID: Int64,
        appDatabase: AppDatabase
    ) throws -> DeletedBoundariesDTO {
        let set = try requireBoundarySet(boundarySetID, appDatabase: appDatabase)
        if set.isBuiltin {
            throw MemorMCPToolError(message: "The built-in \"\(set.name)\" set cannot be deleted.")
        }
        let usage = try appDatabase.fetchBoundaryUsage(setID: boundarySetID)
        try mappingBoundaryErrors {
            try appDatabase.deleteBoundarySet(id: boundarySetID)
        }
        postDatabaseChange()
        return DeletedBoundariesDTO(deletedBoundaryCount: set.boundaryCount, usage: usage)
    }

    private static func addBoundaries(
        boundarySetID: Int64,
        features: [AppDatabase.ImportedBoundaryFeature],
        appDatabase: AppDatabase
    ) throws -> AddedBoundariesDTO {
        let set = try requireBoundarySet(boundarySetID, appDatabase: appDatabase)
        let ids = try mappingBoundaryErrors {
            try appDatabase.addBoundaries(toSet: boundarySetID, features: features)
        }
        postDatabaseChange()
        return AddedBoundariesDTO(
            boundarySetID: set.id,
            boundarySetName: set.name,
            boundaryCount: set.boundaryCount + ids.count,
            added: zip(ids, features).map { id, feature in
                // New rows take the schema default color.
                BoundaryDTO(id: id, name: feature.name, color: BoundaryColor.red.rawValue)
            }
        )
    }

    private static func renameBoundary(
        boundaryID: Int64,
        name: String,
        appDatabase: AppDatabase
    ) throws -> BoundaryDTO {
        let boundary = try requireBoundary(boundaryID, appDatabase: appDatabase)
        try mappingBoundaryErrors {
            try appDatabase.renameBoundary(id: boundaryID, newName: name)
        }
        postDatabaseChange()
        return BoundaryDTO(
            id: boundary.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            color: boundary.color.rawValue
        )
    }

    private static func deleteBoundary(
        boundaryID: Int64,
        appDatabase: AppDatabase
    ) throws -> DeletedBoundariesDTO {
        _ = try requireBoundary(boundaryID, appDatabase: appDatabase)
        let usage = try appDatabase.fetchBoundaryUsage(boundaryID: boundaryID)
        try mappingBoundaryErrors {
            try appDatabase.deleteBoundary(id: boundaryID)
        }
        postDatabaseChange()
        return DeletedBoundariesDTO(deletedBoundaryCount: 1, usage: usage)
    }

    private static func listBoundaries(
        boundarySetID: Int64,
        nameContains: String?,
        appDatabase: AppDatabase
    ) throws -> [BoundaryDTO] {
        let sets = try appDatabase.fetchBoundarySets()
        guard sets.contains(where: { $0.id == boundarySetID }) else {
            throw MemorMCPToolError(message: "No boundary set with id \(boundarySetID).")
        }
        var boundaries = try appDatabase.fetchBoundaries(setID: boundarySetID)
        if let nameContains, !nameContains.isEmpty {
            boundaries = boundaries.filter { $0.name.localizedCaseInsensitiveContains(nameContains) }
        }
        return boundaries.map { BoundaryDTO(id: $0.id, name: $0.name, color: $0.color.rawValue) }
    }

    private static func setBoundaryColor(
        boundaryID: Int64,
        colorRaw: String,
        appDatabase: AppDatabase
    ) throws -> BoundaryDTO {
        guard let color = BoundaryColor(rawValue: colorRaw) else {
            throw MemorMCPToolError(message: "`color` must be one of: red, blue.")
        }
        let boundary = try requireBoundary(boundaryID, appDatabase: appDatabase)
        try appDatabase.setBoundaryColor(boundaryID: boundaryID, color: color)
        postDatabaseChange()
        return BoundaryDTO(id: boundary.id, name: boundary.name, color: color.rawValue)
    }

    // MARK: - Collection tools

    private static func listCollections(appDatabase: AppDatabase) throws -> [CollectionDTO] {
        try appDatabase.fetchCollections().map { CollectionDTO($0) }
    }

    private static func getCollection(collectionID: Int64, appDatabase: AppDatabase) throws -> CollectionDetailDTO {
        let collections = try appDatabase.fetchCollections()
        guard let collection = collections.first(where: { $0.id == collectionID }) else {
            throw MemorMCPToolError(message: "Collection not found: \(collectionID).")
        }
        let instances = try appDatabase.fetchCollectionInstances(collectionID: collectionID)
        return CollectionDetailDTO(
            collection: CollectionDTO(collection),
            instances: instances.map { CollectionInstanceDTO(id: $0.id, displayValue: $0.displayValue) }
        )
    }

    private static func createCollection(name: String, defaultPriority: Int64?, appDatabase: AppDatabase) throws -> CollectionDTO {
        // Validate before creating so a bad priority leaves nothing behind.
        let priority = try defaultPriority.map { try validatedPriority($0) }
        let collection = try appDatabase.createCollection(name: name)
        if let priority {
            try appDatabase.setCollectionDefaultPriority(collectionID: collection.id, priority: priority)
        }
        postDatabaseChange()
        return CollectionDTO(collection, defaultPriority: priority)
    }

    private static func setCollectionDefaultPriorityTool(
        collectionID: Int64,
        priority rawPriority: Int64,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        let priority = try validatedPriority(rawPriority)
        guard try appDatabase.fetchCollections().contains(where: { $0.id == collectionID }) else {
            throw MemorMCPToolError(message: "No collection with id \(collectionID).")
        }
        try appDatabase.setCollectionDefaultPriority(collectionID: collectionID, priority: priority)
        postDatabaseChange()
        return OkDTO()
    }

    private static func deleteCollection(collectionID: Int64, appDatabase: AppDatabase) throws -> OkDTO {
        try appDatabase.deleteCollection(id: collectionID)
        postDatabaseChange()
        return OkDTO()
    }

    private static func renameCollection(collectionID: Int64, newName: String, appDatabase: AppDatabase) throws -> OkDTO {
        try appDatabase.renameCollection(id: collectionID, to: newName)
        postDatabaseChange()
        return OkDTO()
    }

    private static func addInstanceToCollection(instanceID: Int64, collectionID: Int64, appDatabase: AppDatabase) throws -> OkDTO {
        try appDatabase.addInstance(instanceID, toCollectionID: collectionID)
        postDatabaseChange()
        return OkDTO()
    }

    private static func addInstancesToCollection(instanceIDs: [Int64], collectionID: Int64, appDatabase: AppDatabase) throws -> OkDTO {
        if instanceIDs.isEmpty {
            throw MemorMCPToolError(message: "`instance_ids` must contain at least one instance ID.")
        }
        // One transaction: an unknown instance id fails the whole call with
        // nothing added, rather than leaving the earlier ids committed.
        try appDatabase.addInstances(instanceIDs, toCollectionID: collectionID)
        postDatabaseChange()
        return OkDTO()
    }

    private static func removeInstanceFromCollection(instanceID: Int64, collectionID: Int64, appDatabase: AppDatabase) throws -> OkDTO {
        try appDatabase.removeInstance(instanceID, fromCollectionID: collectionID)
        postDatabaseChange()
        return OkDTO()
    }

    // MARK: - Query tools

    private static func searchQueries(query: String, limit: Int, appDatabase: AppDatabase) throws -> [QuerySearchSectionDTO] {
        guard limit >= 1 else {
            throw MemorMCPToolError(message: "`limit` must be at least 1.")
        }
        let sections = try appDatabase.searchQueries(query: query)
        var remaining = limit
        return sections.map { section in
            let totalCount = section.queries.count
            let taken = Array(section.queries.prefix(remaining))
            remaining -= taken.count
            return QuerySearchSectionDTO(
                typeID: section.typeID,
                typeName: section.typeName,
                totalCount: totalCount,
                truncated: taken.count < totalCount,
                queries: taken.map { QuerySearchResultDTO($0) }
            )
        }
    }

    // MARK: - Rendering & docs tools

    private static func renderQuery(
        instanceID: Int64,
        queryTypeID: Int64?,
        personKindRaw: String?,
        personPartnershipID: Int64?,
        personOfficeID: Int64?,
        appDatabase: AppDatabase
    ) throws -> RenderedQueryDTO {
        let query: StudyQuery
        if let personKindRaw {
            guard let kind = PersonQueryKind(rawValue: personKindRaw) else {
                let valid = PersonQueryKind.allCases.map(\.rawValue).joined(separator: ", ")
                throw MemorMCPToolError(message: "Unknown person_kind `\(personKindRaw)`. Valid kinds: \(valid).")
            }
            try validatePersonKindShape(
                kind: kind, partnershipID: personPartnershipID, officeID: personOfficeID, label: "render_query"
            )
            // Built-in Person queries are HTML-rendered like standard queries.
            query = try appDatabase.fetchPersonQueryPreview(
                instanceID: instanceID,
                kind: kind,
                partnershipID: personPartnershipID,
                officeID: personOfficeID
            )
            return RenderedQueryDTO(
                kind: "person",
                instanceID: query.instanceID,
                typeName: query.typeName,
                queryTypeID: 0,
                queryTypeName: query.queryTypeName,
                questionHTML: try buildRenderedQuestionHTML(appDatabase: appDatabase, query: query),
                answerHTML: try buildRenderedAnswerHTML(appDatabase: appDatabase, query: query),
                instanceTitle: nil,
                point: nil,
                showAllPointsInQuestion: nil,
                boundary: nil,
                showAllBoundariesInQuestion: nil
            )
        }
        if let queryTypeID {
            query = try appDatabase.fetchQueryPreview(instanceID: instanceID, queryTypeID: queryTypeID)
        } else {
            query = try appDatabase.fetchFirstQueryPreview(instanceID: instanceID)
        }

        switch query.kind {
        case .standard:
            return RenderedQueryDTO(
                kind: "standard",
                instanceID: query.instanceID,
                typeName: query.typeName,
                queryTypeID: query.queryTypeID,
                queryTypeName: query.queryTypeName,
                questionHTML: try buildRenderedQuestionHTML(appDatabase: appDatabase, query: query),
                answerHTML: try buildRenderedAnswerHTML(appDatabase: appDatabase, query: query),
                instanceTitle: nil,
                point: nil,
                showAllPointsInQuestion: nil,
                boundary: nil,
                showAllBoundariesInQuestion: nil
            )
        case .pointMap:
            guard let payload = query.pointMapPayload else {
                throw MemorMCPToolError(message: "PointMap query payload missing.")
            }
            let point = payload.points.first(where: { $0.id == payload.attachmentID })
            // The render payload carries only what a map draws; the rest of
            // the point comes from the library.
            let libraryPoint = try point.flatMap { try appDatabase.fetchPoints(ids: [$0.pointID])[$0.pointID] }
            return RenderedQueryDTO(
                kind: "pointmap",
                instanceID: query.instanceID,
                typeName: query.typeName,
                queryTypeID: query.queryTypeID,
                queryTypeName: query.queryTypeName,
                questionHTML: nil,
                answerHTML: nil,
                instanceTitle: payload.instanceTitle,
                point: point.map {
                    RenderedPointDTO(
                        attachmentID: $0.id,
                        pointID: $0.pointID,
                        name: $0.name,
                        latitude: $0.latitude,
                        longitude: $0.longitude,
                        description: libraryPoint?.properties.description ?? "",
                        source: libraryPoint?.properties.source ?? ""
                    )
                },
                showAllPointsInQuestion: payload.showAllPointsInQuestion,
                boundary: nil,
                showAllBoundariesInQuestion: nil
            )
        case .boundaryMap:
            guard let payload = query.boundaryMapPayload else {
                throw MemorMCPToolError(message: "BoundaryMap query payload missing.")
            }
            return RenderedQueryDTO(
                kind: "boundarymap",
                instanceID: query.instanceID,
                typeName: query.typeName,
                queryTypeID: query.queryTypeID,
                queryTypeName: query.queryTypeName,
                questionHTML: nil,
                answerHTML: nil,
                instanceTitle: payload.instanceTitle,
                point: nil,
                showAllPointsInQuestion: nil,
                boundary: RenderedBoundaryDTO(
                    attachmentID: payload.attachmentID,
                    boundaryID: payload.boundaryID,
                    name: payload.boundaryName
                ),
                showAllBoundariesInQuestion: payload.showAllBoundariesInQuestion
            )
        }
    }

    // Mirrors the in-app search help windows (Windows/SearchHelpWindowView.swift);
    // keep the two in sync when the grammar changes.
    private static let searchSyntaxDocumentation = """
        Memor has two search languages used by the MCP tools:

        1. INSTANCE SEARCH — used by search_instances. Matches instances of every type, \
        including PointMap and BoundaryMap instances.
        2. QUERY SEARCH — used by search_queries, reset_due_dates' `search`, and Stack \
        `search` expressions. Matches individual studyable queries (flashcards). A Stack \
        is exactly a saved query search: a Stack's search text returns precisely that \
        Stack's queries.

        Shared syntax (both languages):
        - Components are separated by spaces and combined with AND. An empty search matches everything.
        - literal:text — match items with a field containing text (case-insensitive substring). \
        A bare word with no prefix works the same way.
        - type:name — restrict to items of the named type AND of its type extensions \
        (an extension is an extended version of a type, named Parent.name): type:Vocab matches \
        instances of Vocab and of every Vocab extension. type:Parent.name matches that \
        extension only, e.g. type:Vocab.Verb.
        - type:ID — restrict to items of the type with this numeric ID, e.g. type:5 (a parent's ID \
        covers its extensions too, an extension's ID just that extension). \
        A leading-digit argument is read as an ID; type names can never start with a digit, so this is unambiguous.
        - qt:type:queryType — restrict to the query type named queryType on the given type \
        (instance search: instances of the type with that query type enabled; query search: \
        that query type's queries), e.g. qt:Vocab:ToDefinition. The type may be a name or \
        numeric ID. A parent type covers its extensions' instances too (qt:Vocab:ToDefinition \
        includes that query on Vocab.Verb instances); with an extension as the type, queryType \
        may be one of the extension's own query types or one it inherits, on that extension's \
        instances only. Person built-in query names (Mother, Children with, an office's name, \
        All Offices, …) and map Forward/Reverse count as query type names: qt:Person:Mother, \
        "qt:Person:All Offices", qt:PointMap:Forward.
        - collection:name (or col:name) — restrict to items in the named collection.
        - col:ID (or collection:ID) — restrict to items in the collection with this numeric ID, e.g. col:67. \
        A leading-digit argument is read as an ID; collection names can never start with a digit, so this is unambiguous.
        - office:name — restrict to Person instances that HOLD the named office (in query search, all of \
        those instances' queries), e.g. "office:U.S. President". Matches by holding regardless of whether the \
        office's built-in query is enabled (use qt:Person:officeName for enabled office queries only). \
        Case-insensitive; an unknown office name is an error. Name only — no ID form, since office names may \
        start with a digit. An office whose stored name contains HTML (a link) is named by its text, the \
        display_name list_offices reports: office:"U.S. President" matches <a href="id:12">U.S.</a> President. \
        The same goes for an office's name in qt:Person:officeName.
        - id:number — restrict to the single instance with this ID.
        - OR — match if either neighboring component matches (e.g. type:Term OR type:Concept).
        - NOT — exclude whatever the following component matches (e.g. NOT col:Archived).
        - ( … ) — group components to control how OR and AND combine.
        - Double quotes wrap a component containing spaces: "literal:hi there".

        Instance search only:
        - :noqueries — match only instances that have no queries enabled (a Person's \
        built-in relationship queries count as queries here).

        Query search only:
        - :new — match only queries that are new (never studied). Matches standard \
        queries and Person built-in relationship queries; map queries never match :new.

        Person built-in queries (Mother, Father, Parents, Adoptive Mother, Adoptive \
        Father, Partners, Children, Children with {partner}, Full Siblings, Office: {office}, \
        All Offices) appear in query search alongside the Person type's user-defined \
        queries; their rows carry person_kind (+ partnership_id for children_with, \
        + office_id for office) and query_type_id 0.

        Examples:
        - type:Term col:Math — Term instances in the Math collection (or, in query search, their queries).
        - (col:Math OR col:Physics) :new — new queries in either collection.
        - "literal:Pythagorean theorem" NOT type:Proof — items containing the phrase, excluding Proof instances.
        """

    // MARK: - SRS maintenance tools

    // Parsing only — callers run it before their first write, so a malformed
    // item rejects the whole request. An empty list parses to no pairs.
    private static func parseQueryPairs(_ items: [[String: Value]], argumentLabel: String) throws -> [(instanceID: Int64, queryTypeID: Int64)] {
        try items.enumerated().map { index, item in
            do {
                return (
                    instanceID: try item.requireInt64("instance_id"),
                    queryTypeID: try item.requireInt64("query_type_id")
                )
            } catch let error as MemorMCPToolError {
                throw MemorMCPToolError(message: "\(argumentLabel)[\(index)]: \(error.message)")
            }
        }
    }

    /// Validates a built-in Person query item's discriminator shape:
    /// partnership_id exactly for children_with, office_id exactly for office.
    /// `label` ("queries[3]") prefixes the message; a caller that already
    /// prefixes every error it rethrows passes none.
    private static func validatePersonKindShape(
        kind: PersonQueryKind,
        partnershipID: Int64?,
        officeID: Int64?,
        label: String? = nil
    ) throws {
        let prefix = label.map { "\($0): " } ?? ""
        if (kind == .childrenWith) != (partnershipID != nil) {
            throw MemorMCPToolError(message: "\(prefix)partnership_id is required exactly for person_kind `children_with`.")
        }
        if (kind == .office) != (officeID != nil) {
            throw MemorMCPToolError(message: "\(prefix)office_id is required exactly for person_kind `office`.")
        }
    }

    private static func resetDueDates(
        search: String?,
        queryItems: [[String: Value]]?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        // The person and standard resets are separate transactions; if the
        // second fails, the first is already committed and the UI still has
        // to hear about it.
        var didWrite = false
        defer { if didWrite { postDatabaseChange() } }
        switch (search, queryItems) {
        case (let search?, nil):
            try appDatabase.resetQueryDueDates(query: search)
            didWrite = true
        case (nil, let items?):
            var personTargets: [QueryTarget] = []
            var standardItems: [[String: Value]] = []
            for (index, item) in items.enumerated() {
                if let kindRaw = try item.optionalString("person_kind") {
                    guard let kind = PersonQueryKind(rawValue: kindRaw) else {
                        throw MemorMCPToolError(message: "queries[\(index)]: unknown person_kind `\(kindRaw)`.")
                    }
                    let partnershipID = try item.optionalInt64("partnership_id")
                    let officeID = try item.optionalInt64("office_id")
                    try validatePersonKindShape(
                        kind: kind, partnershipID: partnershipID, officeID: officeID, label: "queries[\(index)]"
                    )
                    personTargets.append(QueryTarget(
                        instanceID: try item.requireInt64("instance_id"),
                        queryTypeID: 0,
                        isReverse: false,
                        kind: .person,
                        personKind: kind,
                        personPartnershipID: partnershipID,
                        personOfficeID: officeID
                    ))
                } else {
                    standardItems.append(item)
                }
            }
            // Parsed before the first write: a malformed standard item must
            // not leave the person resets committed behind an error.
            let pairs = try parseQueryPairs(standardItems, argumentLabel: "queries")
            if !personTargets.isEmpty {
                try appDatabase.resetQueryDueDates(targets: personTargets)
                didWrite = true
            }
            if !pairs.isEmpty {
                try appDatabase.resetQueryDueDates(instanceIDAndQueryTypeIDPairs: pairs)
                didWrite = true
            }
        default:
            throw MemorMCPToolError(message: "Provide exactly one of `search` or `queries`.")
        }
        return OkDTO()
    }

    private static func setQueriesEnabled(
        enabled: Bool,
        queryItems: [[String: Value]],
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        // Items with `person_kind` target built-in Person queries; the rest are
        // ordinary {instance_id, query_type_id} pairs.
        var personItems: [(instanceID: Int64, kind: PersonQueryKind, partnershipID: Int64?, officeID: Int64?)] = []
        var standardItems: [[String: Value]] = []
        for (index, item) in queryItems.enumerated() {
            if let kindRaw = try item.optionalString("person_kind") {
                guard let kind = PersonQueryKind(rawValue: kindRaw) else {
                    let valid = PersonQueryKind.allCases.map(\.rawValue).joined(separator: ", ")
                    throw MemorMCPToolError(message: "queries[\(index)]: unknown person_kind `\(kindRaw)`. Valid kinds: \(valid).")
                }
                let instanceID = try item.requireInt64("instance_id")
                let partnershipID = try item.optionalInt64("partnership_id")
                let officeID = try item.optionalInt64("office_id")
                try validatePersonKindShape(
                    kind: kind, partnershipID: partnershipID, officeID: officeID, label: "queries[\(index)]"
                )
                personItems.append((instanceID, kind, partnershipID, officeID))
            } else {
                standardItems.append(item)
            }
        }
        // Everything is validated before the first write, so a bad item
        // rejects the whole request with nothing changed.
        for item in personItems {
            // The built-in query list validates the instance is a Person and
            // that the partnership/office holding belongs to it.
            let infos = try appDatabase.fetchPersonBuiltinQueryInfos(instanceID: item.instanceID)
            guard infos.contains(where: {
                $0.kind == item.kind && $0.partnershipID == item.partnershipID && $0.officeID == item.officeID
            }) else {
                let discriminator = item.partnershipID.map { " for partnership \($0)" }
                    ?? item.officeID.map { " for office \($0)" }
                    ?? ""
                throw MemorMCPToolError(message: "Instance \(item.instanceID) has no built-in query \(item.kind.rawValue)\(discriminator).")
            }
        }
        let pairs = try parseQueryPairs(standardItems, argumentLabel: "queries")
        if enabled {
            // setQueryEnabled(true, ...) blindly inserts a query row, so validate
            // each pair first: reject map instances (their queries are keyed by
            // point/attachment, not query type) and query types from other types.
            var queryTypeIDsByTypeID: [Int64: Set<Int64>] = [:]
            for pair in pairs {
                if try appDatabase.fetchPointMapInstanceTitle(instanceID: pair.instanceID) != nil {
                    throw MemorMCPToolError(message: "Instance \(pair.instanceID) is a PointMap instance; use update_pointmap_point to enable its queries.")
                }
                if try appDatabase.fetchBoundaryMapInstanceTitle(instanceID: pair.instanceID) != nil {
                    throw MemorMCPToolError(message: "Instance \(pair.instanceID) is a BoundaryMap instance; use update_boundarymap_instance's set_enabled to enable its queries.")
                }
                let data = try appDatabase.fetchInstanceEditorData(instanceID: pair.instanceID)
                let validQueryTypeIDs: Set<Int64>
                if let cached = queryTypeIDsByTypeID[data.typeID] {
                    validQueryTypeIDs = cached
                } else {
                    validQueryTypeIDs = Set(try appDatabase.fetchQueryTypes(forTypeID: data.typeID).map(\.id))
                    queryTypeIDsByTypeID[data.typeID] = validQueryTypeIDs
                }
                guard validQueryTypeIDs.contains(pair.queryTypeID) else {
                    throw MemorMCPToolError(message: "Query type \(pair.queryTypeID) does not belong to instance \(pair.instanceID)'s type.")
                }
            }
        }

        // The writes are separate transactions; if one fails, the earlier
        // ones are already committed and the UI still has to hear about it.
        var didWrite = false
        defer { if didWrite { postDatabaseChange() } }
        for item in personItems {
            try appDatabase.setPersonQueryEnabled(
                instanceID: item.instanceID,
                kind: item.kind,
                partnershipID: item.partnershipID,
                officeID: item.officeID,
                enabled: enabled
            )
            didWrite = true
        }
        if enabled {
            for pair in pairs {
                try appDatabase.setQueryEnabled(true, instanceID: pair.instanceID, queryTypeID: pair.queryTypeID)
                didWrite = true
            }
        } else if !pairs.isEmpty {
            try appDatabase.disableQueries(instanceIDAndQueryTypeIDPairs: pairs)
            didWrite = true
        }
        return OkDTO()
    }

    private static func validatedPriority(_ raw: Int64) throws -> Int {
        guard raw >= Int64(QUERY_PRIORITY_MIN), raw <= Int64(QUERY_PRIORITY_MAX) else {
            throw MemorMCPToolError(message: "`priority` must be an integer from \(QUERY_PRIORITY_MIN) to \(QUERY_PRIORITY_MAX).")
        }
        return Int(raw)
    }

    private static func setQueryPriorityTool(
        priority rawPriority: Int64,
        search: String?,
        queryItems: [[String: Value]]?,
        appDatabase: AppDatabase
    ) throws -> PriorityUpdateResultDTO {
        let priority = try validatedPriority(rawPriority)
        let updatedCount: Int
        switch (search, queryItems) {
        case (let search?, nil):
            updatedCount = try appDatabase.setQueryPriority(querySearch: search, priority: priority)
        case (nil, let items?):
            guard !items.isEmpty else {
                throw MemorMCPToolError(message: "`queries` must contain at least one item.")
            }
            // Map-ness per instance, cached: a map item's query_type_id is a
            // point/attachment id and may target one direction or both.
            var mapKindByInstanceID: [Int64: QueryTargetKind?] = [:]
            func mapKind(of instanceID: Int64) throws -> QueryTargetKind? {
                if let cached = mapKindByInstanceID[instanceID] { return cached }
                let kind: QueryTargetKind?
                if try appDatabase.fetchPointMapInstanceTitle(instanceID: instanceID) != nil {
                    kind = .point
                } else if try appDatabase.fetchBoundaryMapInstanceTitle(instanceID: instanceID) != nil {
                    kind = .boundary
                } else {
                    kind = nil
                }
                mapKindByInstanceID[instanceID] = kind
                return kind
            }
            var targets: [QueryTarget] = []
            for (index, item) in items.enumerated() {
                let label = "queries[\(index)]"
                do {
                    let instanceID = try item.requireInt64("instance_id")
                    if let kindRaw = try item.optionalString("person_kind") {
                        guard let kind = PersonQueryKind(rawValue: kindRaw) else {
                            let valid = PersonQueryKind.allCases.map(\.rawValue).joined(separator: ", ")
                            throw MemorMCPToolError(message: "unknown person_kind `\(kindRaw)`. Valid kinds: \(valid).")
                        }
                        let partnershipID = try item.optionalInt64("partnership_id")
                        let officeID = try item.optionalInt64("office_id")
                        // No label: the catch below prefixes it.
                        try validatePersonKindShape(kind: kind, partnershipID: partnershipID, officeID: officeID)
                        targets.append(QueryTarget(
                            instanceID: instanceID,
                            queryTypeID: 0,
                            isReverse: false,
                            kind: .person,
                            personKind: kind,
                            personPartnershipID: partnershipID,
                            personOfficeID: officeID
                        ))
                    } else {
                        let queryTypeID = try item.requireInt64("query_type_id")
                        let isReverse = try item.optionalBool("is_reverse")
                        if let kind = try mapKind(of: instanceID) {
                            for direction in isReverse.map({ [$0] }) ?? [false, true] {
                                targets.append(QueryTarget(instanceID: instanceID, queryTypeID: queryTypeID, isReverse: direction, kind: kind))
                            }
                        } else {
                            if isReverse == true {
                                throw MemorMCPToolError(message: "is_reverse applies only to PointMap/BoundaryMap queries.")
                            }
                            targets.append(QueryTarget(instanceID: instanceID, queryTypeID: queryTypeID, isReverse: false, kind: .standard))
                        }
                    }
                } catch let error as MemorMCPToolError {
                    throw MemorMCPToolError(message: "\(label): \(error.message)")
                }
            }
            updatedCount = try appDatabase.setQueryPriority(targets: targets, priority: priority)
        default:
            throw MemorMCPToolError(message: "Provide exactly one of `search` or `queries`.")
        }
        postDatabaseChange()
        return PriorityUpdateResultDTO(priority: priority, updatedCount: updatedCount)
    }

    private static func setInstancePriorityTool(
        priority rawPriority: Int64,
        search: String?,
        instanceIDs: [Int64]?,
        appDatabase: AppDatabase
    ) throws -> PriorityUpdateResultDTO {
        let priority = try validatedPriority(rawPriority)
        let updatedCount: Int
        switch (search, instanceIDs) {
        case (let search?, nil):
            updatedCount = try appDatabase.setInstancePriority(instanceSearch: search, priority: priority)
        case (nil, let instanceIDs?):
            guard !instanceIDs.isEmpty else {
                throw MemorMCPToolError(message: "`instance_ids` must contain at least one id.")
            }
            // All-or-nothing: an unknown id fails the call before any write.
            let missing = Set(instanceIDs).subtracting(try appDatabase.existingInstanceIDs(among: instanceIDs))
            guard missing.isEmpty else {
                let list = missing.sorted().map(String.init).joined(separator: ", ")
                throw MemorMCPToolError(message: "No instance with id \(list). Nothing was changed.")
            }
            updatedCount = try appDatabase.setInstancePriority(instanceIDs: Set(instanceIDs), priority: priority)
        default:
            throw MemorMCPToolError(message: "Provide exactly one of `search` or `instance_ids`.")
        }
        postDatabaseChange()
        return PriorityUpdateResultDTO(priority: priority, updatedCount: updatedCount)
    }

    private static func setMaxIntervalTool(
        instanceID: Int64,
        maxInterval: Int64?,
        appDatabase: AppDatabase
    ) throws -> OkDTO {
        if let maxInterval, maxInterval <= 0 {
            throw MemorMCPToolError(message: "`max_interval` must be a positive number of seconds, or null to clear.")
        }
        if try appDatabase.fetchPointMapInstanceTitle(instanceID: instanceID) != nil
            || appDatabase.fetchBoundaryMapInstanceTitle(instanceID: instanceID) != nil {
            throw MemorMCPToolError(message: "max_interval applies to standard queries only; instance \(instanceID) is a map instance.")
        }
        // Validates the instance exists.
        _ = try appDatabase.fetchInstanceEditorData(instanceID: instanceID)
        try appDatabase.setMaxInterval(forInstanceID: instanceID, maxInterval: maxInterval)
        postDatabaseChange()
        return OkDTO()
    }

    // MARK: - Stack tools

    private static func listStacks(includeCounts: Bool, appDatabase: AppDatabase) throws -> [StackDTO] {
        let stacks = try appDatabase.fetchStacks()
        guard includeCounts else {
            return stacks.map { StackDTO($0) }
        }
        // refreshStackQueryCounts recomputes each stack's blue/red/green/magenta
        // counts (its only write is the stacks_last_updated_timestamp global). A
        // stack whose search fails to parse gets nil counts.
        let countsByStackID = try appDatabase.refreshStackQueryCounts()
        return stacks.map { stack in
            StackDTO(stack, counts: countsByStackID[stack.id] ?? nil)
        }
    }

    private static func createStack(name: String, search: String, appDatabase: AppDatabase) throws -> StackDTO {
        let stack = try appDatabase.createStack(name: name, search: search)
        postDatabaseChange()
        return StackDTO(stack)
    }

    private static func updateStack(stackID: Int64, name: String?, search: String?, appDatabase: AppDatabase) throws -> OkDTO {
        if name == nil && search == nil {
            throw MemorMCPToolError(message: "update_stack requires at least one of `name` or `search`.")
        }
        if let name = name {
            try appDatabase.updateStackName(id: stackID, name: name)
        }
        if let search = search {
            try appDatabase.updateStackSearch(id: stackID, search: search)
        }
        postDatabaseChange()
        return OkDTO()
    }

    private static func deleteStack(stackID: Int64, appDatabase: AppDatabase) throws -> OkDTO {
        try appDatabase.deleteStack(id: stackID)
        postDatabaseChange()
        return OkDTO()
    }

    // MARK: - Field-name / link resolution

    /// Merges ID-keyed and name-keyed field-value maps into a single ID-keyed
    /// map. Names resolve case-sensitively first, then case-insensitively when
    /// unique. ID-keyed entries win when both maps target the same field.
    private static func resolveFieldValues(
        typeID: Int64,
        byID: [Int64: String]?,
        byName: [String: String]?,
        appDatabase: AppDatabase
    ) throws -> [Int64: String] {
        var resolved: [Int64: String] = [:]
        if let byName, !byName.isEmpty {
            let fields = try appDatabase.fetchFields(forTypeID: typeID)
            for (name, value) in byName {
                if let exact = fields.first(where: { $0.name == name }) {
                    resolved[exact.id] = value
                    continue
                }
                let caseInsensitive = fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                if caseInsensitive.count == 1 {
                    resolved[caseInsensitive[0].id] = value
                } else if caseInsensitive.count > 1 {
                    throw MemorMCPToolError(message: "Field name `\(name)` in `field_values_by_field_name` matches multiple fields case-insensitively; use `field_values_by_field_id` instead.")
                } else {
                    let available = fields.map(\.name).joined(separator: ", ")
                    throw MemorMCPToolError(message: "Unknown field name `\(name)` in `field_values_by_field_name`. Available fields: \(available).")
                }
            }
        }
        if let byID {
            resolved.merge(byID) { _, idKeyed in idKeyed }
        }
        return resolved
    }

    /// Resolves a destination->source mapping given in id and/or name form (id form
    /// wins on overlap) to destID -> sourceID, validating every endpoint against the
    /// available options. Name matching mirrors `resolveFieldValues`: exact first,
    /// then unique case-insensitive.
    private static func resolveIDMapping(
        byID: [Int64: Int64]?,
        byName: [String: String]?,
        destOptions: [(id: Int64, name: String)],
        sourceOptions: [(id: Int64, name: String)],
        byIDArgName: String,
        byNameArgName: String,
        noun: String
    ) throws -> [Int64: Int64] {
        var resolved: [Int64: Int64] = [:]
        if let byName {
            for (destName, sourceName) in byName {
                let destID = try resolveOptionName(destName, options: destOptions, argName: byNameArgName, side: "destination", noun: noun, idArgName: byIDArgName)
                let sourceID = try resolveOptionName(sourceName, options: sourceOptions, argName: byNameArgName, side: "source", noun: noun, idArgName: byIDArgName)
                resolved[destID] = sourceID
            }
        }
        if let byID {
            for (destID, sourceID) in byID {
                guard destOptions.contains(where: { $0.id == destID }) else {
                    throw MemorMCPToolError(message: "Unknown destination \(noun) id \(destID) in `\(byIDArgName)`.")
                }
                guard sourceOptions.contains(where: { $0.id == sourceID }) else {
                    throw MemorMCPToolError(message: "Unknown source \(noun) id \(sourceID) in `\(byIDArgName)`.")
                }
                resolved[destID] = sourceID
            }
        }
        return resolved
    }

    private static func resolveOptionName(
        _ name: String,
        options: [(id: Int64, name: String)],
        argName: String,
        side: String,
        noun: String,
        idArgName: String
    ) throws -> Int64 {
        let exact = options.filter { $0.name == name }
        if exact.count == 1 {
            return exact[0].id
        }
        if exact.count > 1 {
            throw MemorMCPToolError(message: "\(side.capitalized) \(noun) name `\(name)` in `\(argName)` matches multiple \(noun)s; use `\(idArgName)` instead.")
        }
        let caseInsensitive = options.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if caseInsensitive.count == 1 {
            return caseInsensitive[0].id
        }
        if caseInsensitive.count > 1 {
            throw MemorMCPToolError(message: "\(side.capitalized) \(noun) name `\(name)` in `\(argName)` matches multiple \(noun)s case-insensitively; use `\(idArgName)` instead.")
        }
        let available = options.map(\.name).joined(separator: ", ")
        throw MemorMCPToolError(message: "Unknown \(side) \(noun) name `\(name)` in `\(argName)`. Available \(noun)s: \(available).")
    }

    private static func firstDuplicate(in ids: [Int64]) -> Int64? {
        var seen: Set<Int64> = []
        for id in ids where !seen.insert(id).inserted {
            return id
        }
        return nil
    }

    private static func toolErrorMessage(from error: Error) -> String {
        if let toolError = error as? MemorMCPToolError {
            return toolError.message
        }
        if let dbError = error as? DatabaseError, let message = dbError.message {
            return message
        }
        return error.localizedDescription
    }

    // MARK: - UI refresh

    private static func postDatabaseChange() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .memorDidChangeDatabase, object: nil)
        }
    }

    // MARK: - Tool catalog

    private static func allTools() -> [Tool] {
        let int64Number: Value = .object(["type": .string("integer")])
        let numberValue: Value = .object(["type": .string("number")])
        let boolValue: Value = .object(["type": .string("boolean")])
        let stringValue: Value = .object(["type": .string("string")])
        let int64Array: Value = .object([
            "type": .string("array"),
            "items": .object(["type": .string("integer")])
        ])
        let stringArray: Value = .object([
            "type": .string("array"),
            "items": .object(["type": .string("string")])
        ])
        // A shared fragment plus a per-property description, for clients that
        // show parameter docs field by field rather than the tool description.
        func described(_ schema: Value, _ description: String) -> Value {
            guard case .object(var fields) = schema else { return schema }
            fields["description"] = .string(description)
            return .object(fields)
        }
        let stringKeyedStringMap: Value = .object([
            "type": .string("object"),
            "description": .string("Object whose keys are numeric IDs as strings and whose values are strings."),
            "additionalProperties": .object(["type": .string("string")])
        ])
        let nameKeyedStringMap: Value = .object([
            "type": .string("object"),
            "description": .string("Object whose keys are field names and whose values are strings."),
            "additionalProperties": .object(["type": .string("string")])
        ])
        let geoJSONFeatures: Value = .object([
            "type": .array([.string("array"), .string("object")]),
            "description": .string("Boundary geometry as inline GeoJSON: an array of Feature objects, or a FeatureCollection object. Each feature needs `properties.name` (a non-empty string — the boundary's display name) and a `geometry` of type \"Polygon\" or \"MultiPolygon\" with standard [longitude, latitude] coordinate pairs (longitude in [-180, 180], latitude in [-90, 90]; every ring has at least 3 points). Other properties are ignored and a Polygon is stored as a one-polygon MultiPolygon.")
        ])
        return [
            Tool(
                name: "list_types",
                description: "List all existing flashcard types (without fields/query types). A type with a `parent_type_id` is a TYPE EXTENSION of that type: its instances have all of the parent's fields and query types plus the extension's own, and its `name` is the canonical \"Parent.name\" (what `type:` / `qt:` search components match). Each parent is listed directly before its extensions. `instance_count` counts instances of exactly that type (a parent's count leaves out its extensions' instances). Creating, renaming and deleting types and extensions is done in the app, not through tools.",
                inputSchema: .object(["type": .string("object"), "properties": .object([:])])
            ),
            Tool(
                name: "get_type",
                description: "Get full details for a type, including its fields and query types. Use this to discover field_ids and query_type_ids before calling create_instance. include_code (default false) also returns the type's `css` and each query type's `question_html` / `answer_html`. For a TYPE EXTENSION (`parent_type_id` set), `fields` and `query_types` list the inherited (parent's) entries first, then the extension's own — each entry's `type_id` says which type owns it, and all of them are usable on the extension's instances; `css` is the extension's own stylesheet and `inherited_css` the parent's, which is applied before it. For a type that has extensions, `extension_type_ids` lists them.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "type_id": int64Number,
                        "include_code": boolValue
                    ]),
                    "required": .array([.string("type_id")])
                ])
            ),
            Tool(
                name: "update_type_css",
                description: "Replace a type's CSS (the whole stylesheet — read the current text via get_type with include_code first and send back the full edited version). One stylesheet is shared by all of the type's query types; it is injected after the app's global query CSS, so it can override it. Allowed for Object types, Person and their extensions; the built-in map types (PointMap/BoundaryMap) have no editable CSS. On a type extension this replaces the extension's OWN stylesheet, which is applied after its parent's (so it overrides the parent's rules on conflict) and only to the extension's instances; a parent's CSS also styles its extensions' instances. Takes effect immediately everywhere (Study, previews); verify with render_query.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "type_id": int64Number,
                        "css": stringValue
                    ]),
                    "required": .array([.string("type_id"), .string("css")])
                ])
            ),
            Tool(
                name: "get_query_type",
                description: "Get one query type with its question_html and answer_html (and its type_id).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["query_type_id": int64Number]),
                    "required": .array([.string("query_type_id")])
                ])
            ),
            Tool(
                name: "create_query_type",
                description: "Add a query type (a question/answer template studied once per instance that enables it) to an Object type or Person (not the map types). name is trimmed and must be non-empty. By default the HTML is generated like the app's Add button: the question shows the primary field, the answer is `{{#QuestionContent}}`, an `<hr>`, then every other field. copy_from_query_type_id instead copies another query type OF THE SAME TYPE — or, when type_id is a type extension, one it inherits from its parent (the copy belongs to the extension). A query type added to a type extension is available only to that extension's instances; one added to a parent is inherited by all its extensions. question_html / answer_html, when given, replace the generated or copied HTML. Template syntax: `{{FieldName}}` inserts a field's value (raw HTML); boolean fields also support `{{Name:bit}}` (1/0) and `{{Name:if_true:if_false}}`; `{{#QuestionContent}}` (answer only) inserts the rendered question; `{{#InstanceID}}` is the instance id and `{{#CollectionIDs}}` a JSON array of its collection ids. On Person query types, the first element with id=\"_offices\" gets its contents replaced by the person's office rows. The new query type is not enabled on any existing instance (use set_queries_enabled or update_instance's query_type_ids); the Add Instance window pre-checks it for new instances. Returns the created query type.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "type_id": int64Number,
                        "name": stringValue,
                        "question_html": stringValue,
                        "answer_html": stringValue,
                        "copy_from_query_type_id": int64Number
                    ]),
                    "required": .array([.string("type_id"), .string("name")])
                ])
            ),
            Tool(
                name: "update_query_type",
                description: "Rename a query type and/or replace its question_html / answer_html (at least one is required; each HTML field replaces that side's whole template — read it first via get_query_type). Template syntax is described on create_query_type. Editing HTML never touches SRS progress. Renaming also changes what `qt:Type:Name` search components match: a Stack whose search names the old name silently stops matching those queries (it does not error). Returns the updated query type.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query_type_id": int64Number,
                        "name": stringValue,
                        "question_html": stringValue,
                        "answer_html": stringValue
                    ]),
                    "required": .array([.string("query_type_id")])
                ])
            ),
            Tool(
                name: "delete_query_type",
                description: "Delete a query type. This cascades IRREVERSIBLY with no confirmation: every instance's query of this query type is removed, including its SRS progress (removed_query_count reports how many). Stacks whose search names it via `qt:` silently match nothing for it afterwards. Person's built-in queries are not query types and cannot be deleted.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["query_type_id": int64Number]),
                    "required": .array([.string("query_type_id")])
                ])
            ),

            Tool(
                name: "create_instance",
                description: "Create a new instance of an Object type (use create_pointmap_instance / create_boundarymap_instance for map types). Provide field values via field_values_by_field_name (field names to string values) and/or field_values_by_field_id (field IDs as strings to string values); at least one is required. query_type_ids is an optional array of enabled query type IDs. Optional collection_ids and/or collection_names (case-insensitive; unknown ones are an error and nothing is created) put the new instance in those collections — a new membership raises its priority to the collection's default. Optional priority (1–10) is the instance's final priority, applied after the collections, so it wins over their defaults.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "type_id": int64Number,
                        "field_values_by_field_id": stringKeyedStringMap,
                        "field_values_by_field_name": nameKeyedStringMap,
                        "query_type_ids": int64Array,
                        "priority": described(int64Number, "The new instance's final priority, an integer from 1 to 10. Applied after the collections are joined, so it overrides their default priorities. Omitted: 1, raised to the highest default of the collections joined."),
                        "collection_ids": described(int64Array, "IDs of collections to put the new instance in. An unknown ID is an error and nothing is created. Joining a collection raises the instance's priority to the collection's default priority when that is higher (never lowers it)."),
                        "collection_names": described(stringArray, "Names of collections to put the new instance in, matched case-insensitively; may be combined with collection_ids. An unknown name is an error and nothing is created. Same priority effect as collection_ids.")
                    ]),
                    "required": .array([.string("type_id")])
                ])
            ),
            Tool(
                name: "create_instances",
                description: "Create many instances in a single call. Each item has the same shape as create_instance's arguments minus priority and collections, which are given ONCE at the top level and apply to every created instance: optional collection_ids and/or collection_names (case-insensitive; an unknown one fails the whole call before anything is created) and optional priority (1–10, the final priority, applied after the collections). Items are processed independently: the result is an array with one entry per item reporting either the created instance_id or an error message, so a bad item doesn't abort the rest of the batch.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "priority": described(int64Number, "The final priority of EVERY created instance, an integer from 1 to 10. Applied after the collections are joined, so it overrides their default priorities. Omitted: 1, raised to the highest default of the collections joined."),
                        "collection_ids": described(int64Array, "IDs of collections to put EVERY created instance in. An unknown ID fails the whole call before anything is created. Joining a collection raises an instance's priority to the collection's default priority when that is higher (never lowers it)."),
                        "collection_names": described(stringArray, "Names of collections to put EVERY created instance in, matched case-insensitively; may be combined with collection_ids. An unknown name fails the whole call before anything is created. Same priority effect as collection_ids."),
                        "instances": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "type_id": int64Number,
                                    "field_values_by_field_id": stringKeyedStringMap,
                                    "field_values_by_field_name": nameKeyedStringMap,
                                    "query_type_ids": int64Array
                                ]),
                                "required": .array([.string("type_id")])
                            ])
                        ])
                    ]),
                    "required": .array([.string("instances")])
                ])
            ),
            Tool(
                name: "update_instance",
                description: "Update an existing Object instance (use the pointmap/boundarymap tools for map instances). Provide only what you want to change: omitted fields keep their existing values and an omitted query_type_ids keeps the existing set.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "field_values_by_field_id": stringKeyedStringMap,
                        "field_values_by_field_name": nameKeyedStringMap,
                        "query_type_ids": int64Array
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "delete_instance",
                description: "Delete an instance by ID. This removes the instance from all collections and deletes its queries. Deleting a Person converts every reference to them on other people (partner entries, parent slots, children, office predecessor/successor links) into a bare-name entry, preserving the family and succession structure.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["instance_id": int64Number]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "get_instance",
                description: "Get an instance's full details: type, the instance's own study `priority` (1–10), field values, per-query-type status (enabled, SRS interval in seconds, state, last answered, the query's own `priority`, and `effective_priority` = max of its own and the instance's — what Study ranks by), and max_interval. Person instances additionally return `relations` (mother/father/adoptive slots, ordered partnerships with is_married/start/end/children, ungrouped children; entries are {instance_id, display_value} or {name} for bare names) and `builtin_queries` (each built-in relationship query's kind, partnership_id, enablement, SRS state, priority, and effective_priority). For PointMap/BoundaryMap instances, returns the map payload instead (kind, title, the instance `priority`, map settings, and points/attached boundaries with per-direction enabled flags and per-direction priorities). Change priorities with set_query_priority / set_instance_priority.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["instance_id": int64Number]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "search_instances",
                description: "Search instances using Memor's instance search language: space-separated components combined with AND (literal:text, type:name (or type:ID by type ID), qt:type:queryType (instances of the type with the named query type enabled — user-defined, Person built-in, or map Forward/Reverse query names), collection:name / col:name (or col:ID by collection ID), office:name (Person instances holding the named office), id:number, :noqueries, OR, NOT, parentheses, double quotes for spaces; empty string matches all) — call describe_search_syntax for full documentation. Results are grouped by type with per-type total_count/truncated; at most `limit` instances are returned overall (default 50). Set include_field_values to also return each instance's full field values (Object instances only).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": stringValue,
                        "limit": int64Number,
                        "include_field_values": boolValue
                    ]),
                    "required": .array([.string("query")])
                ])
            ),
            Tool(
                name: "change_instance_type",
                description: "Convert one or more same-typed instances of a regular (user-created) Object type to another Object type or to Person, preserving each instance's ID — the app's \"Change Type\" window as a tool. The source type is inferred from the instances (pass source_type_id to double-check it). Field values migrate per the field mapping (destination field -> source field, by ID and/or by name; ID form wins on overlap); unmapped destination fields are left blank, and Person's Sex field can't be mapped (converted people start as Male). The converted instances get exactly `query_type_ids` enabled with fresh SRS state, except that a destination query type named in copy_data_from (destination query type -> source query type, by ID and/or by name; every named destination query type must also be in `query_type_ids`) copies each instance's SRS data (query_state, last_answered_timestamp, interval, max_interval) from that instance's query for the source query type — instances that don't have the source query type enabled still get a clean new query. Converting to Person creates people with no relationships; built-in relationship queries start disabled. Type extensions work on either side (their fields and query types are the inherited ones plus their own — see get_type). A conversion WITHIN A FAMILY (between a type and one of its extensions, or two extensions of one type — the only conversions allowed for a person: Person <-> its extensions) keeps the instance as it is where the two types overlap: the shared (parent's) fields keep their values whatever the field mapping says, and the shared (parent's) query types stay enabled or disabled per instance with their SRS data, whatever `query_type_ids` says; only the destination's own fields are mapped and only its own query types are governed by `query_type_ids`, the source's own field values are discarded, and a person's relationships, offices and built-in queries are untouched. Set remove_from_collections to drop collection memberships (kept by default).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_ids": int64Array,
                        "dest_type_id": int64Number,
                        "source_type_id": .object([
                            "type": .string("integer"),
                            "description": .string("Optional check: errors if the instances are not of this type.")
                        ]),
                        "field_mapping_by_field_id": .object([
                            "type": .string("object"),
                            "description": .string("Object whose keys are destination field IDs as strings and whose values are source field IDs."),
                            "additionalProperties": .object(["type": .string("integer")])
                        ]),
                        "field_mapping_by_field_name": .object([
                            "type": .string("object"),
                            "description": .string("Object whose keys are destination field names and whose values are source field names."),
                            "additionalProperties": .object(["type": .string("string")])
                        ]),
                        "query_type_ids": .object([
                            "type": .string("array"),
                            "description": .string("Destination query type IDs to enable on the converted instances (omit for none)."),
                            "items": .object(["type": .string("integer")])
                        ]),
                        "copy_data_from_by_query_type_id": .object([
                            "type": .string("object"),
                            "description": .string("Object whose keys are destination query type IDs as strings and whose values are source query type IDs to copy SRS data from."),
                            "additionalProperties": .object(["type": .string("integer")])
                        ]),
                        "copy_data_from_by_query_type_name": .object([
                            "type": .string("object"),
                            "description": .string("Object whose keys are destination query type names and whose values are source query type names to copy SRS data from."),
                            "additionalProperties": .object(["type": .string("string")])
                        ]),
                        "remove_from_collections": boolValue
                    ]),
                    "required": .array([.string("instance_ids"), .string("dest_type_id")])
                ])
            ),

            Tool(
                name: "update_person_relations",
                description: "Edit a Person instance's relationship slots with the same propagation and contradiction rules as the app: changes automatically update the other affected Person instances, and a change that contradicts existing data on another instance (an occupied mother/father slot, a sex/role mismatch, same-sex shared children) fails with a structured `contradictions` list and writes nothing. A present key replaces that slot; an absent key keeps it. mother/father/adoptive_mother/adoptive_father each take {\"instance_id\": n} (another Person), {\"name\": \"...\"} (a bare-name placeholder), or null (clear). `partnerships`, when present, is the COMPLETE ordered list: items with partnership_id keep/edit that partnership (absent sub-keys keep current values; SRS state survives), items without partnership_id create one, and omitted existing ids are REMOVED (their children fall back to the ungrouped list). Each partnership item: partner (as above; required for new), is_married, start, end (freetext), children (ordered array of instance ids and/or name strings; not allowed for same-sex couples), children_query_enabled. `ungrouped_children`, when present, replaces the ordered list of children not associated with any partner (adding an instance child fills their mother/father slot; removing one clears it). Office holdings are edited separately via update_person_offices. Returns the new full relations plus reset_query_count (non-zero when the Person type's reset-on-connection-change option is on).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "mother": .object(["description": .string("{\"instance_id\": n} | {\"name\": \"...\"} | null")]),
                        "father": .object(["description": .string("{\"instance_id\": n} | {\"name\": \"...\"} | null")]),
                        "adoptive_mother": .object(["description": .string("{\"instance_id\": n} | {\"name\": \"...\"} | null")]),
                        "adoptive_father": .object(["description": .string("{\"instance_id\": n} | {\"name\": \"...\"} | null")]),
                        "partnerships": .object([
                            "type": .string("array"),
                            "description": .string("Complete ordered partner list; see the tool description for item shape."),
                            "items": .object(["type": .string("object")])
                        ]),
                        "ungrouped_children": .object([
                            "type": .string("array"),
                            "description": .string("Ordered children without an associated partner: instance ids and/or name strings.")
                        ])
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),

            Tool(
                name: "update_person_offices",
                description: "Edit a Person instance's office holdings. A person may hold the same office multiple times — each item is one STINT (term) with its own dates, note, and succession links. `offices` is the COMPLETE ordered list of stints: an omitted stint is REMOVED (deleting that stint's succession links; the office's per-office query — one per office, however many stints — loses its SRS progress only when the office's LAST stint is removed — irreversible). Each item names an EXISTING office via exactly one of office_id / office_name (case-insensitive, the office's name or display_name; unknown names are an error — offices are never created implicitly, use create_office first). Items match existing stints by `person_office_id` (from get_instance; must belong to this person and that office); items WITHOUT it consume the person's remaining unmatched stints of that office positionally (item order vs the person's current order), and left-over items create new stints. Optional per item: when_began, when_ended, note (freetext; absent keys keep the matched stint's values), predecessors, successors (COMPLETE ordered arrays for that stint; absent keeps current; each entry is a Person instance id, a bare-name string for someone without an instance, or {\"instance_id\", \"person_office_id\"} naming a specific stint of the peer. A plain instance id is resolved automatically: peer doesn't hold the office → it is AUTO-ADDED to them with empty fields; exactly one stint → that stint; several stints → error, pass person_office_id. Instance links are reciprocal — if A precedes B then B succeeds A; bare names live only on this person's side, carry no reciprocity, and cannot repeat within one stint's side), and query_enabled (the office's shared built-in query; enabled iff ANY of that office's items says true; default keeps current / false for new offices). Returns the person's updated relations (including per-stint person_office_id values) plus reset_query_count (non-zero when the Person type's reset-on-connection-change option is on).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "offices": .object([
                            "type": .string("array"),
                            "description": .string("Complete ordered stint list; see the tool description for item shape and stint matching."),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "office_id": int64Number,
                                    "office_name": stringValue,
                                    "person_office_id": .object([
                                        "type": .string("number"),
                                        "description": .string("The existing stint (person_office row id, from get_instance) this item updates. Absent = positional match against the person's remaining stints of the office, else a new stint.")
                                    ]),
                                    "when_began": stringValue,
                                    "when_ended": stringValue,
                                    "note": stringValue,
                                    "predecessors": .object([
                                        "type": .string("array"),
                                        "description": .string("Ordered predecessors for this stint: instance ids, bare name strings, and/or {\"instance_id\", \"person_office_id\"} objects naming a specific stint of the peer.")
                                    ]),
                                    "successors": .object([
                                        "type": .string("array"),
                                        "description": .string("Ordered successors for this stint: instance ids, bare name strings, and/or {\"instance_id\", \"person_office_id\"} objects naming a specific stint of the peer.")
                                    ]),
                                    "query_enabled": boolValue
                                ])
                            ])
                        ])
                    ]),
                    "required": .array([.string("instance_id"), .string("offices")])
                ])
            ),

            Tool(
                name: "list_offices",
                description: "List every office (the shared entities Person instances can hold, e.g. \"U.S. President\"), each with id, name, display_name, description, and holder_count (how many Person instances hold it). name is stored as HTML, like a field value, and may contain markup such as a link (<a href=\"id:12\">U.S.</a> President); display_name is its text with the markup dropped (U.S. President) — what the app's lists show and what office: and qt:Person: search components match. Optional `query` filters by display_name substring (case-insensitive).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": stringValue
                    ])
                ])
            ),
            Tool(
                name: "create_office",
                description: "Create a new office. Names are trimmed, are HTML like a field value (a name may contain a link), and must be unique case-insensitively by their text with markup dropped (the display_name list_offices reports). Offices must exist before they can be assigned to a Person via update_person_offices.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": stringValue,
                        "description": stringValue
                    ]),
                    "required": .array([.string("name")])
                ])
            ),
            Tool(
                name: "update_office",
                description: "Rename an office and/or set its description (at least one of name/description is required). Renaming does not reset any queries.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "office_id": int64Number,
                        "name": stringValue,
                        "description": stringValue
                    ]),
                    "required": .array([.string("office_id")])
                ])
            ),
            Tool(
                name: "delete_office",
                description: "Delete an office. This cascades IRREVERSIBLY with no confirmation: every Person's stint of it, all of its succession links, and every enabled per-office query (including SRS progress) are removed. Check holder_count via list_offices first.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "office_id": int64Number
                    ]),
                    "required": .array([.string("office_id")])
                ])
            ),

            Tool(
                name: "create_pointmap_instance",
                description: "Create a new PointMap instance (a named map with studyable points). Points are shared, app-wide entities (see list_points): a PointMap instance shows points, and each point it shows has its own Forward/Reverse queries on that instance. The optional points array seeds the instance; each item is EITHER {point_id} — an existing library point to show (reuse one rather than creating a second point for the same place) — OR a new point's fields {name, latitude, longitude, hint? (default empty), description?, source?}, which creates the point in the library too. Either kind takes forward_enabled? (default true) and reverse_enabled? (default false). Existing points are attached first, then the new ones. A point's hint is text shown in Study mode before the answer is revealed, on Forward queries only; a point's description and source are never shown in Study mode. The instance's own description (default empty) is a free-text note, also never shown in Study mode. default_center_lat/lng (default 0) and default_zoom (default 2) set the question map's initial viewport. point_size (\"small\"/\"medium\"/\"large\", default \"medium\") scales how large the markers render. boundary_ids optionally overlays boundary outlines on the map (discover via list_boundary_sets / list_boundaries).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": stringValue,
                        "description": stringValue,
                        "default_center_lat": numberValue,
                        "default_center_lng": numberValue,
                        "default_zoom": numberValue,
                        "show_all_points_in_question": boolValue,
                        "point_size": stringValue,
                        "points": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "point_id": described(int64Number, "An existing library point to show on the instance. Give this OR a new point's name/latitude/longitude, not both."),
                                    "name": stringValue,
                                    "latitude": numberValue,
                                    "longitude": numberValue,
                                    "hint": stringValue,
                                    "description": stringValue,
                                    "source": stringValue,
                                    "forward_enabled": boolValue,
                                    "reverse_enabled": boolValue
                                ])
                            ])
                        ]),
                        "boundary_ids": int64Array
                    ]),
                    "required": .array([.string("title")])
                ])
            ),
            Tool(
                name: "update_pointmap_instance",
                description: "Update a PointMap instance's title, description (free-text note, never shown in Study mode), default viewport (center/zoom), show_all_points_in_question, point_size (\"small\"/\"medium\"/\"large\"), and/or attached boundary outlines (boundary_ids replaces the full set). Omitted arguments keep their current values; points are untouched (use add_pointmap_point / update_pointmap_point / remove_pointmap_point).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "title": stringValue,
                        "description": stringValue,
                        "default_center_lat": numberValue,
                        "default_center_lng": numberValue,
                        "default_zoom": numberValue,
                        "show_all_points_in_question": boolValue,
                        "point_size": stringValue,
                        "boundary_ids": int64Array
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "add_pointmap_point",
                description: "Add a point to an existing PointMap instance (instance_id). EITHER pass point_id to show an existing library point on the instance — check list_points first, and reuse a point rather than creating a second one for the same place; it fails if the instance already shows that point — OR pass a new point's name, latitude (-90..90) and longitude (-180..180), with optional hint, description and source, to create the point in the library and show it. forward_enabled (default true) and reverse_enabled (default false) control which of the point's two queries on this instance are enabled; set both to false for a point with no active query. hint (default empty) is text shown in Study mode before the answer is revealed, on Forward queries only. Returns point_id (the point's own id, the same on every PointMap), attachment_id (its id on this instance — what a map query's query_type_id is) and created_point.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "point_id": described(int64Number, "An existing library point to show on the instance. Give this OR a new point's name/latitude/longitude, not both."),
                        "name": stringValue,
                        "latitude": numberValue,
                        "longitude": numberValue,
                        "hint": stringValue,
                        "description": stringValue,
                        "source": stringValue,
                        "forward_enabled": boolValue,
                        "reverse_enabled": boolValue
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "update_pointmap_point",
                description: "Update a point as one PointMap instance shows it. Address it by exactly one of point_id (the point's own, library id) or attachment_id (its id on this instance; get_instance lists both). Two kinds of change: (1) the point's own fields — name, hint, latitude, longitude, description, source — which belong to the SHARED point and so change on EVERY PointMap instance that shows it (the same as update_point); (2) forward_enabled / reverse_enabled, which are this instance's alone. Omitted arguments keep their current values (pass an empty string to clear hint, description or source). The hint is shown in Study mode before the answer is revealed, on Forward queries only. WARNING: disabling a direction (forward_enabled/reverse_enabled = false) permanently deletes that direction's SRS progress on this instance; re-enabling starts it as new.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "point_id": described(int64Number, "The point's own (library) id. Give this OR attachment_id."),
                        "attachment_id": described(int64Number, "The point's id on this PointMap instance. Give this OR point_id."),
                        "name": stringValue,
                        "latitude": numberValue,
                        "longitude": numberValue,
                        "hint": stringValue,
                        "description": stringValue,
                        "source": stringValue,
                        "forward_enabled": boolValue,
                        "reverse_enabled": boolValue
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "remove_pointmap_point",
                description: "Remove a point from a PointMap instance, along with both of its queries on that instance and their SRS progress (irreversible). Address it by exactly one of point_id (the point's own, library id) or attachment_id (its id on this instance). The point itself is NOT deleted: it stays in the point library, and on any other PointMap instance that shows it. To delete a point everywhere use delete_point. (Formerly delete_pointmap_point.)",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "point_id": described(int64Number, "The point's own (library) id. Give this OR attachment_id."),
                        "attachment_id": described(int64Number, "The point's id on this PointMap instance. Give this OR point_id.")
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),

            Tool(
                name: "list_points",
                description: "List the point library: every point, whether or not a PointMap instance shows it. A point is an app-wide entity — name (HTML), hint, latitude/longitude, description, source — stored once; PointMap instances show points, and each (PointMap, point) pair has its own Forward/Reverse queries and study progress. Each result has point_id and pointmaps: the instances showing it, each with instance_id, attachment_id (the point's id on that instance, which is what a map query's query_type_id is) and title. Optional search narrows to points whose name, hint, description, source or PointMap titles contain the text (case- and diacritic-insensitive); unused_only keeps the points no PointMap shows. At most `limit` points are returned (default 200); total_count and truncated say whether there are more.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "search": stringValue,
                        "unused_only": boolValue,
                        "limit": int64Number
                    ])
                ])
            ),
            Tool(
                name: "create_point",
                description: "Create a point in the point library, on no PointMap instance yet (add_pointmap_point with its point_id shows it on one; add_pointmap_point with a new point's fields does both steps at once). name (HTML allowed), latitude (-90..90) and longitude (-180..180) are required; hint (text shown in Study mode before the answer is revealed, on Forward queries only), description and source (both never shown in Study mode) default to empty. Check list_points first: the same place should be ONE point shown on several PointMaps, not several points. Returns the point.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": stringValue,
                        "latitude": numberValue,
                        "longitude": numberValue,
                        "hint": stringValue,
                        "description": stringValue,
                        "source": stringValue
                    ]),
                    "required": .array([.string("name"), .string("latitude"), .string("longitude")])
                ])
            ),
            Tool(
                name: "update_point",
                description: "Update a library point's own fields: name, hint, latitude, longitude, description, source. Omitted arguments keep their current values (pass an empty string to clear hint, description or source). The point is shared, so the change shows on EVERY PointMap instance that shows it. Query directions and priorities are per PointMap instance and are not touched (update_pointmap_point, set_query_priority). Returns the point.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "point_id": int64Number,
                        "name": stringValue,
                        "latitude": numberValue,
                        "longitude": numberValue,
                        "hint": stringValue,
                        "description": stringValue,
                        "source": stringValue
                    ]),
                    "required": .array([.string("point_id")])
                ])
            ),
            Tool(
                name: "delete_point",
                description: "Delete a point from the library, everywhere. IRREVERSIBLE: the point is removed from every PointMap instance that shows it, and its queries on those instances are deleted with their SRS progress (the result reports removed_from_pointmap_instances and removed_pointmap_queries; list_points shows where a point is used beforehand). To take a point off ONE PointMap instance and keep the point, use remove_pointmap_point.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "point_id": int64Number
                    ]),
                    "required": .array([.string("point_id")])
                ])
            ),

            Tool(
                name: "create_boundarymap_instance",
                description: "Create a new BoundaryMap instance (a named map whose studyable items are attached boundary outlines, e.g. countries or states). boundaries is an array of {boundary_id, forward_enabled? (default true), reverse_enabled? (default false)} — discover boundary IDs via list_boundary_sets / list_boundaries. description (default empty) is a free-text note about the instance; it is never shown in Study mode. default_center_lat/lng (default 0) and default_zoom (default 2) set the question map's initial viewport.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": stringValue,
                        "description": stringValue,
                        "default_center_lat": numberValue,
                        "default_center_lng": numberValue,
                        "default_zoom": numberValue,
                        "show_all_boundaries_in_question": boolValue,
                        "boundaries": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "boundary_id": int64Number,
                                    "forward_enabled": boolValue,
                                    "reverse_enabled": boolValue
                                ]),
                                "required": .array([.string("boundary_id")])
                            ])
                        ])
                    ]),
                    "required": .array([.string("title")])
                ])
            ),
            Tool(
                name: "update_boundarymap_instance",
                description: "Update a BoundaryMap instance: title, description (free-text note, never shown in Study mode), viewport settings, attach new boundaries (add_boundaries: [{boundary_id, forward_enabled?, reverse_enabled?}]), detach attachments (remove_attachment_ids — deletes their queries and SRS progress), and/or toggle query directions on existing attachments (set_enabled: [{attachment_id, forward_enabled?, reverse_enabled?}]). Omitted arguments keep their current values. Attachment IDs come from get_instance. WARNING: disabling a direction permanently deletes that direction's SRS progress.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "title": stringValue,
                        "description": stringValue,
                        "default_center_lat": numberValue,
                        "default_center_lng": numberValue,
                        "default_zoom": numberValue,
                        "show_all_boundaries_in_question": boolValue,
                        "add_boundaries": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "boundary_id": int64Number,
                                    "forward_enabled": boolValue,
                                    "reverse_enabled": boolValue
                                ]),
                                "required": .array([.string("boundary_id")])
                            ])
                        ]),
                        "remove_attachment_ids": int64Array,
                        "set_enabled": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "attachment_id": int64Number,
                                    "forward_enabled": boolValue,
                                    "reverse_enabled": boolValue
                                ]),
                                "required": .array([.string("attachment_id")])
                            ])
                        ])
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "list_boundary_sets",
                description: "List the boundary sets (named collections of geographic boundary outlines — the built-in \"Countries\" set plus user sets) available for PointMap overlays and BoundaryMap attachments. Each set reports how many PointMap instances, BoundaryMap instances, and BoundaryMap queries use its boundaries (what delete_boundary_set would cascade through).",
                inputSchema: .object(["type": .string("object"), "properties": .object([:])])
            ),
            Tool(
                name: "create_boundary_set",
                description: "Create a user boundary set, optionally with initial boundaries (`features`, GeoJSON — same format as add_boundaries). An empty set is allowed and can be filled with add_boundaries later. Geometry is copied into Memor's database; nothing references a file afterwards.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": stringValue,
                        "features": geoJSONFeatures
                    ]),
                    "required": .array([.string("name")])
                ])
            ),
            Tool(
                name: "rename_boundary_set",
                description: "Rename a user boundary set. The built-in \"Countries\" set cannot be renamed (its boundaries can — see rename_boundary).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_set_id": int64Number,
                        "name": stringValue
                    ]),
                    "required": .array([.string("boundary_set_id"), .string("name")])
                ])
            ),
            Tool(
                name: "delete_boundary_set",
                description: "Delete a user boundary set. This cascades IRREVERSIBLY with no confirmation: every boundary in it is deleted, removed from every PointMap overlay and BoundaryMap instance, and those attachments' Forward/Reverse queries (including SRS progress) are removed. The built-in set cannot be deleted. Check the usage counts in list_boundary_sets first; the result reports what was cascaded.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_set_id": int64Number
                    ]),
                    "required": .array([.string("boundary_set_id")])
                ])
            ),
            Tool(
                name: "add_boundaries",
                description: "Append boundaries to an existing set (the built-in \"Countries\" set included) from inline GeoJSON `features`. The batch is validated as a unit — one bad feature rejects the whole call and nothing is written. Names are not unique, so re-adding a feature creates a second boundary rather than replacing one. Returns the new boundaries (ids, names, default red color).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_set_id": int64Number,
                        "features": geoJSONFeatures
                    ]),
                    "required": .array([.string("boundary_set_id"), .string("features")])
                ])
            ),
            Tool(
                name: "list_boundaries",
                description: "List the boundaries in a boundary set (id + name + border color). Optional name_contains filters case-insensitively, which is recommended for large sets.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_set_id": int64Number,
                        "name_contains": stringValue
                    ]),
                    "required": .array([.string("boundary_set_id")])
                ])
            ),
            Tool(
                name: "set_boundary_color",
                description: "Set a boundary's border color: \"red\" (the default) or \"blue\". The color is a property of the boundary itself, so it changes on every PointMap and BoundaryMap instance the boundary appears on; it renders wherever the boundary is not the current query's purple highlight.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_id": int64Number,
                        "color": stringValue
                    ]),
                    "required": .array([.string("boundary_id"), .string("color")])
                ])
            ),
            Tool(
                name: "rename_boundary",
                description: "Rename a single boundary (allowed in the built-in \"Countries\" set too). Renaming never affects the instances or queries that use it.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_id": int64Number,
                        "name": stringValue
                    ]),
                    "required": .array([.string("boundary_id"), .string("name")])
                ])
            ),
            Tool(
                name: "delete_boundary",
                description: "Delete a single boundary (allowed in the built-in \"Countries\" set too — it only comes back by re-adding its geometry with add_boundaries). This cascades IRREVERSIBLY with no confirmation: the boundary is removed from every PointMap overlay and BoundaryMap instance, and those attachments' Forward/Reverse queries (including SRS progress) are removed. The result reports what was cascaded.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "boundary_id": int64Number
                    ]),
                    "required": .array([.string("boundary_id")])
                ])
            ),

            Tool(
                name: "list_collections",
                description: "List all collections with their instance counts.",
                inputSchema: .object(["type": .string("object"), "properties": .object([:])])
            ),
            Tool(
                name: "get_collection",
                description: "Get a collection's details including the list of instances it contains.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["collection_id": int64Number]),
                    "required": .array([.string("collection_id")])
                ])
            ),
            Tool(
                name: "create_collection",
                description: "Create a new collection with the given name. Optional default_priority (1–10, default 1): adding an instance to the collection later raises that instance's study priority to this value when it is lower (see set_collection_default_priority).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": stringValue,
                        "default_priority": int64Number
                    ]),
                    "required": .array([.string("name")])
                ])
            ),
            Tool(
                name: "set_collection_default_priority",
                description: "Set a collection's default priority (1–10; existing collections start at 1). Whenever an instance is ADDED to the collection afterwards (add_instance_to_collection, add_instances_to_collection, or the app's UI), the instance's own study priority is raised to this value if it is lower — never lowered. Changing the default does NOT retroactively change the collection's current members; use set_instance_priority with search `col:Name` for that.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "collection_id": int64Number,
                        "priority": int64Number
                    ]),
                    "required": .array([.string("collection_id"), .string("priority")])
                ])
            ),
            Tool(
                name: "delete_collection",
                description: "Delete a collection by ID.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["collection_id": int64Number]),
                    "required": .array([.string("collection_id")])
                ])
            ),
            Tool(
                name: "rename_collection",
                description: "Rename a collection.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "collection_id": int64Number,
                        "new_name": stringValue
                    ]),
                    "required": .array([.string("collection_id"), .string("new_name")])
                ])
            ),
            Tool(
                name: "add_instance_to_collection",
                description: "Add an instance to a collection (idempotent). A NEW membership raises the instance's study priority to the collection's default_priority when that is higher; re-adding an existing member changes nothing.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "collection_id": int64Number
                    ]),
                    "required": .array([.string("instance_id"), .string("collection_id")])
                ])
            ),
            Tool(
                name: "add_instances_to_collection",
                description: "Add many instances (identified by ID) to a single collection. Idempotent for already-present instances. Each NEW member's study priority is raised to the collection's default_priority when that is higher.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "collection_id": int64Number,
                        "instance_ids": int64Array
                    ]),
                    "required": .array([.string("collection_id"), .string("instance_ids")])
                ])
            ),
            Tool(
                name: "remove_instance_from_collection",
                description: "Remove an instance from a collection.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "collection_id": int64Number
                    ]),
                    "required": .array([.string("instance_id"), .string("collection_id")])
                ])
            ),

            Tool(
                name: "search_queries",
                description: "Search queries (individual flashcards) using Memor's query search language — the same language Stack `search` expressions use, so a Stack's search returns exactly that Stack's queries. Components: literal:text, type:name (or type:ID by type ID), qt:type:queryType (that query type's queries on the named type — user-defined, Person built-in, or map Forward/Reverse query names), collection:name / col:name (or col:ID by collection ID), office:name (queries of Person instances holding the named office), id:number, :new, OR, NOT, parentheses, double quotes for spaces; empty string matches all. Call describe_search_syntax for full documentation. Results are grouped by type with per-type total_count/truncated; at most `limit` queries are returned overall (default 50). For map queries, query_type_id is the attachment ID (a PointMap point's or a BoundaryMap boundary's attachment_id on that instance, from get_instance) and is_reverse distinguishes the reverse card.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": stringValue,
                        "limit": int64Number
                    ]),
                    "required": .array([.string("query")])
                ])
            ),

            Tool(
                name: "reset_due_dates",
                description: "Reset queries to new (interval 0, never answered), erasing their SRS progress. Provide exactly one of: `search` (a query-search expression; resets every matching query, including map queries) or `queries` (an array of items). Each item is either {instance_id, query_type_id} (standard queries; for map instances query_type_id is the attachment ID (a PointMap point's or a BoundaryMap boundary's attachment_id on that instance, from get_instance) and both directions reset) or {instance_id, person_kind, partnership_id?, office_id?} for a Person's built-in queries (partnership_id required exactly for children_with; office_id required exactly for office). Irreversible.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "search": stringValue,
                        "queries": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "instance_id": int64Number,
                                    "query_type_id": int64Number,
                                    "person_kind": stringValue,
                                    "partnership_id": int64Number,
                                    "office_id": int64Number
                                ]),
                                "required": .array([.string("instance_id")])
                            ])
                        ])
                    ])
                ])
            ),
            Tool(
                name: "set_queries_enabled",
                description: "Enable or disable queries. Each item is either {instance_id, query_type_id} (standard queries) or {instance_id, person_kind, partnership_id?, office_id?} for a Person's built-in queries (person_kind: mother/father/parents/adoptive_mother/adoptive_father/partners/children/children_with/full_siblings/office/all_offices; partnership_id required exactly for children_with, office_id required exactly for office — discover ids via get_instance). Disabling deletes the query row — its SRS progress is permanently lost (for map instances, query_type_id is the attachment ID (a PointMap point's or a BoundaryMap boundary's attachment_id on that instance, from get_instance) and both directions are disabled). Enabling creates the query as new; to enable map queries use update_pointmap_point or update_boundarymap_instance.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "enabled": boolValue,
                        "queries": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "instance_id": int64Number,
                                    "query_type_id": int64Number,
                                    "person_kind": stringValue,
                                    "partnership_id": int64Number,
                                    "office_id": int64Number
                                ]),
                                "required": .array([.string("instance_id")])
                            ])
                        ])
                    ]),
                    "required": .array([.string("enabled"), .string("queries")])
                ])
            ),
            Tool(
                name: "set_max_interval",
                description: "Cap the SRS interval for all of an Object instance's queries, in seconds (e.g. 604800 = 7 days). Pass null (or omit max_interval) to remove the cap. Person built-in relationship queries have no max interval; on a Person instance this affects only its standard (user-defined) queries.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "max_interval": int64Number
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "set_query_priority",
                description: "Set the study priority (integer 1–10; 1 is the default, 10 the highest) of queries. Study always shows a query with the highest EFFECTIVE priority among the ones it could show next, where a query's effective priority is the higher of its own priority and its instance's priority (see set_instance_priority). This sets the queries' OWN priority only and never changes any instance's priority. Provide exactly one of: `search` (a query-search expression — the same language as search_queries and Stack searches, so a Stack's search text targets exactly that Stack's queries; matches every query kind, including Person built-ins and map Forward/Reverse queries) or `queries` (an array of items). Each item is {instance_id, query_type_id, is_reverse?} — for PointMap/BoundaryMap instances query_type_id is the attachment ID (a PointMap point's or a BoundaryMap boundary's attachment_id on that instance, from get_instance) and is_reverse picks one direction (omit it to set both) — or {instance_id, person_kind, partnership_id?, office_id?} for a Person's built-in queries (partnership_id required exactly for children_with; office_id required exactly for office). Disabled queries have no stored priority and are skipped. Returns updated_count.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "priority": int64Number,
                        "search": stringValue,
                        "queries": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "instance_id": int64Number,
                                    "query_type_id": int64Number,
                                    "is_reverse": boolValue,
                                    "person_kind": stringValue,
                                    "partnership_id": int64Number,
                                    "office_id": int64Number
                                ]),
                                "required": .array([.string("instance_id")])
                            ])
                        ])
                    ]),
                    "required": .array([.string("priority")])
                ])
            ),
            Tool(
                name: "set_instance_priority",
                description: "Set the study priority (integer 1–10; 1 is the default, 10 the highest) of instances. Every query of an instance is studied at the higher of its own priority and its instance's priority, so raising an instance raises all of its queries at once — but this never writes the queries' own priorities (lowering the instance again restores them). Works for every type, including Person and map instances. Provide exactly one of: `search` (an instance-search expression — the same language as search_instances) or `instance_ids`. Unknown instance ids fail the call with nothing changed. Returns updated_count.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "priority": int64Number,
                        "search": stringValue,
                        "instance_ids": int64Array
                    ]),
                    "required": .array([.string("priority")])
                ])
            ),
            Tool(
                name: "render_query",
                description: "Render a flashcard exactly as the user will see it. For Object-type queries, returns the final question_html and answer_html with field values substituted, the global template applied, and CSS inlined. For a Person's built-in queries, pass person_kind (plus partnership_id for children_with, or office_id for office) instead of query_type_id — the result is HTML like a standard query, with the answer computed from the current relationships/office holdings (a per-office answer is the fixed predecessors/person/successors layout, one row per stint when the person held the office multiple times; all_offices lists every stint via the office question template). For PointMap/BoundaryMap instances, pass an attachment ID (a PointMap point's or a BoundaryMap boundary's attachment_id on that instance) as query_type_id and the result describes the map card (highlighted point or boundary) instead of HTML. Omit query_type_id to render the instance's first query.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance_id": int64Number,
                        "query_type_id": int64Number,
                        "person_kind": stringValue,
                        "partnership_id": int64Number,
                        "office_id": int64Number
                    ]),
                    "required": .array([.string("instance_id")])
                ])
            ),
            Tool(
                name: "describe_search_syntax",
                description: "Get full documentation for Memor's search query languages: instance search (search_instances) and query search (search_queries, reset_due_dates, and Stack search expressions).",
                inputSchema: .object(["type": .string("object"), "properties": .object([:])])
            ),

            Tool(
                name: "list_stacks",
                description: "List all stacks (saved query searches that the user studies). Set include_counts to also compute each stack's query counts by SRS color: blue (new), red (seen, due soon), green (answered correctly recently), magenta (interval >= 1 day), plus max_due_priority — the highest effective study priority (1–10; max of a query's own priority and its instance's) among the due blue/red/green queries, null when nothing is due; null counts mean the stack's search failed to parse. Computing counts can take tens of seconds on large databases — omit include_counts unless you need them.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["include_counts": boolValue])
                ])
            ),
            Tool(
                name: "create_stack",
                description: "Create a new stack with a name and a query search expression (see search_queries / describe_search_syntax for the language; the stack contains exactly the queries its search matches).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": stringValue,
                        "search": stringValue
                    ]),
                    "required": .array([.string("name"), .string("search")])
                ])
            ),
            Tool(
                name: "update_stack",
                description: "Rename a stack and/or change its query search expression (see search_queries / describe_search_syntax for the language). Provide at least one of name or search.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "stack_id": int64Number,
                        "name": stringValue,
                        "search": stringValue
                    ]),
                    "required": .array([.string("stack_id")])
                ])
            ),
            Tool(
                name: "delete_stack",
                description: "Delete a stack by ID.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["stack_id": int64Number]),
                    "required": .array([.string("stack_id")])
                ])
            )
        ]
    }
}

// MARK: - DTOs

private struct OkDTO: Encodable {
    let ok = true
}

private struct PriorityUpdateResultDTO: Encodable {
    let ok = true
    let priority: Int
    let updatedCount: Int
}

private struct ChangeTypeResultDTO: Encodable {
    let ok = true
    let convertedCount: Int
    let sourceTypeID: Int64
    let destTypeID: Int64
}

private struct TypeSummaryDTO: Encodable {
    let id: Int64
    let name: String
    let description: String
    let isBuiltin: Bool
    let isPointMap: Bool
    let isBoundaryMap: Bool
    // True for the Person type AND its extensions (their instances are people).
    let isPerson: Bool
    let instanceCount: Int
    // Set for a type extension: the type it extends. `name` is then the
    // canonical "Parent.name".
    let parentTypeID: Int64?

    init(_ type: FlashcardType) {
        id = type.id
        name = type.name
        description = type.description
        isBuiltin = type.isBuiltin
        isPointMap = type.name == POINTMAP_TYPE_NAME
        isBoundaryMap = type.name == BOUNDARYMAP_TYPE_NAME
        isPerson = type.isPerson
        instanceCount = type.instanceCount
        parentTypeID = type.parentTypeID
    }
}

private struct FieldDTO: Encodable {
    let id: Int64
    // The type that owns the field — the parent, for a field a type
    // extension inherits.
    let typeID: Int64
    let name: String
    let fieldDisplayIndex: Int
    let fieldType: String
    let isProtected: Bool

    init(_ field: TypeField) {
        id = field.id
        typeID = field.typeID
        name = field.name
        fieldDisplayIndex = field.fieldDisplayIndex
        fieldType = field.fieldType.rawValue
        isProtected = field.isProtected
    }
}

private struct QueryTypeDTO: Encodable {
    let id: Int64
    // The type that owns the query type — the parent, for one a type
    // extension inherits.
    let typeID: Int64
    let name: String
    // Only with get_type's include_code.
    let questionHTML: String?
    let answerHTML: String?

    init(_ queryType: QueryType, includeCode: Bool = false) {
        id = queryType.id
        typeID = queryType.typeID
        name = queryType.name
        questionHTML = includeCode ? queryType.questionHTML : nil
        answerHTML = includeCode ? queryType.answerHTML : nil
    }
}

/// One query type with its code (get_query_type and the query type write tools).
private struct QueryTypeDetailDTO: Encodable {
    let id: Int64
    let typeID: Int64
    let name: String
    let questionHTML: String
    let answerHTML: String

    init(_ queryType: QueryType) {
        id = queryType.id
        typeID = queryType.typeID
        name = queryType.name
        questionHTML = queryType.questionHTML
        answerHTML = queryType.answerHTML
    }
}

private struct TypeDetailDTO: Encodable {
    let id: Int64
    let name: String
    let description: String
    let isBuiltin: Bool
    let isPointMap: Bool
    let isBoundaryMap: Bool
    // True for the Person type AND its extensions (their instances are people).
    let isPerson: Bool
    let instanceCount: Int
    // Set for a type extension: the type it extends.
    let parentTypeID: Int64?
    // A type's extensions, by id (omitted when it has none).
    let extensionTypeIDs: [Int64]?
    // Only with include_code: the type's OWN CSS, shared by all its query types.
    let css: String?
    // Only with include_code, type extensions only: the parent's CSS, which
    // an extension's instances get BEFORE `css`.
    let inheritedCSS: String?
    // For a type extension: the inherited (parent's) entries first, then its own.
    let fields: [FieldDTO]
    let queryTypes: [QueryTypeDTO]
    // Person and its extensions: the built-in query kinds (enabled per instance).
    let builtinQueryKinds: [String]?
}

private struct CreatedInstanceDTO: Encodable {
    let instanceID: Int64
    let typeID: Int64
    /// The instance's priority after creation: the explicit `priority` when
    /// given, else 1 raised to the highest default of the collections joined.
    let priority: Int
    /// The collections the instance was added to (ids), in request order.
    let collectionIds: [Int64]
}

private struct BatchCreateResultDTO: Encodable {
    let index: Int
    let ok: Bool
    let instanceID: Int64?
    let typeID: Int64?
    let error: String?
}

/// Result of add_pointmap_point: the point's two ids — its own (`point_id`,
/// the same on every PointMap) and its attachment's on this instance
/// (`attachment_id`, what a map query's `query_type_id` is).
private struct PointMapPointRefDTO: Encodable {
    let instanceID: Int64
    let pointID: Int64
    let attachmentID: Int64
    /// false when an existing library point was attached.
    let createdPoint: Bool
}

/// One PointMap instance a point is on.
private struct PointMapUsageDTO: Encodable {
    let instanceID: Int64
    let attachmentID: Int64
    let title: String
}

/// A point of the library, with where it is used.
private struct PointDTO: Encodable {
    let pointID: Int64
    let name: String
    let hint: String
    let latitude: Double
    let longitude: Double
    let description: String
    let source: String
    let pointmaps: [PointMapUsageDTO]

    init(_ point: LibraryPoint, pointMaps: [PointMapUsage]) {
        pointID = point.id
        name = point.properties.name
        hint = point.properties.hint
        latitude = point.properties.latitude
        longitude = point.properties.longitude
        description = point.properties.description
        source = point.properties.source
        pointmaps = pointMaps.map {
            PointMapUsageDTO(instanceID: $0.instanceID, attachmentID: $0.attachmentID, title: $0.title)
        }
    }
}

private struct PointListDTO: Encodable {
    /// How many points matched, before `limit`.
    let totalCount: Int
    let truncated: Bool
    let points: [PointDTO]
}

/// Result of delete_point: what the cascade removed.
private struct DeletedPointDTO: Encodable {
    let ok = true
    let removedFromPointmapInstances: Int
    let removedPointmapQueries: Int

    init(usage: AppDatabase.PointUsage) {
        removedFromPointmapInstances = usage.pointMapInstanceCount
        removedPointmapQueries = usage.queryCount
    }
}

private struct CreatedPointMapInstanceDTO: Encodable {
    let instanceID: Int64
    let pointCount: Int
}

private struct CreatedBoundaryMapInstanceDTO: Encodable {
    let instanceID: Int64
    let attachmentCount: Int
}

private struct BoundarySetDTO: Encodable {
    let id: Int64
    let name: String
    let isBuiltin: Bool
    let boundaryCount: Int
    // What deleting the set would cascade through.
    let pointmapInstanceCount: Int
    let boundarymapInstanceCount: Int
    let boundarymapQueryCount: Int

    init(_ set: BoundarySet, usage: AppDatabase.BoundaryUsage) {
        id = set.id
        name = set.name
        isBuiltin = set.isBuiltin
        boundaryCount = set.boundaryCount
        pointmapInstanceCount = usage.pointMapInstanceCount
        boundarymapInstanceCount = usage.boundaryMapInstanceCount
        boundarymapQueryCount = usage.boundaryMapQueryCount
    }
}

private struct BoundaryDTO: Encodable {
    let id: Int64
    let name: String
    let color: String
}

private struct AddedBoundariesDTO: Encodable {
    let boundarySetID: Int64
    let boundarySetName: String
    /// The set's size after the addition.
    let boundaryCount: Int
    let added: [BoundaryDTO]
}

/// Result of delete_boundary / delete_boundary_set: what the cascade removed.
private struct DeletedBoundariesDTO: Encodable {
    let ok = true
    let deletedBoundaryCount: Int
    let removedFromPointmapInstances: Int
    let removedFromBoundarymapInstances: Int
    let removedBoundarymapQueries: Int

    init(deletedBoundaryCount: Int, usage: AppDatabase.BoundaryUsage) {
        self.deletedBoundaryCount = deletedBoundaryCount
        removedFromPointmapInstances = usage.pointMapInstanceCount
        removedFromBoundarymapInstances = usage.boundaryMapInstanceCount
        removedBoundarymapQueries = usage.boundaryMapQueryCount
    }
}

private struct RenderedPointDTO: Encodable {
    /// The point's id on the rendered PointMap instance (the query's `query_type_id`).
    let attachmentID: Int64
    /// The point's own, library id.
    let pointID: Int64
    let name: String
    let latitude: Double
    let longitude: Double
    // Stored with the point; Study shows neither.
    let description: String
    let source: String
}

private struct RenderedBoundaryDTO: Encodable {
    let attachmentID: Int64
    let boundaryID: Int64
    let name: String
}

private struct RenderedQueryDTO: Encodable {
    let kind: String
    let instanceID: Int64
    let typeName: String
    let queryTypeID: Int64
    let queryTypeName: String
    // Standard and Person built-in queries.
    let questionHTML: String?
    let answerHTML: String?
    // Map queries only.
    let instanceTitle: String?
    let point: RenderedPointDTO?
    let showAllPointsInQuestion: Bool?
    let boundary: RenderedBoundaryDTO?
    let showAllBoundariesInQuestion: Bool?
}

private struct SearchSyntaxDTO: Encodable {
    let documentation: String
}

private struct InstanceFieldValueDTO: Encodable {
    let fieldID: Int64
    let name: String
    let value: String
}

private struct InstanceQueryInfoDTO: Encodable {
    let queryTypeID: Int64
    let name: String
    let enabled: Bool
    // SRS state; nil when the query is disabled. interval is in seconds
    // (0 = new/blue). queryState is the raw SRS state machine value (0-2).
    let interval: Int64?
    let queryState: Int?
    let lastAnsweredTimestamp: Int64?
    // The query's own priority and the one Study uses (max of own and the
    // instance's); nil when the query is disabled.
    let priority: Int?
    let effectivePriority: Int?
}

private struct InstanceDetailDTO: Encodable {
    let instanceID: Int64
    let typeID: Int64
    let typeName: String
    // The instance's own study priority (1–10).
    let priority: Int
    let maxInterval: Int64?
    let fields: [InstanceFieldValueDTO]
    // Named `Ids` (not `IDs`) so snake-case encoding yields enabled_query_type_ids.
    let enabledQueryTypeIds: [Int64]
    let queries: [InstanceQueryInfoDTO]
    // Person instances only.
    let relations: PersonRelationsDTO?
    let builtinQueries: [PersonBuiltinQueryDTO]?
}

// MARK: Person DTOs

/// A slot entry: an instance ({instance_id, display_value}) or a bare name ({name}).
private struct PersonRefDTO: Encodable {
    let instanceId: Int64?
    let displayValue: String?
    let name: String?

    init(_ ref: PersonRef, displayNames: [Int64: String]) {
        switch ref {
        case .instance(let id):
            instanceId = id
            displayValue = displayNames[id] ?? ""
            name = nil
        case .bare(let bareName):
            instanceId = nil
            displayValue = nil
            name = bareName
        }
    }
}

private struct PersonPartnershipDTO: Encodable {
    let partnershipId: Int64?
    let partner: PersonRefDTO
    let isMarried: Bool
    let start: String
    let end: String
    let children: [PersonRefDTO]
    let childrenQueryEnabled: Bool
}

private struct PersonRelationsDTO: Encodable {
    let mother: PersonRefDTO?
    let father: PersonRefDTO?
    let adoptiveMother: PersonRefDTO?
    let adoptiveFather: PersonRefDTO?
    let partnerships: [PersonPartnershipDTO]
    let ungroupedChildren: [PersonRefDTO]
    let offices: [PersonOfficeDTO]

    init(relations: PersonRelationsDraft, displayNames: [Int64: String], officeNames: [Int64: String] = [:]) {
        mother = relations.mother.map { PersonRefDTO($0, displayNames: displayNames) }
        father = relations.father.map { PersonRefDTO($0, displayNames: displayNames) }
        adoptiveMother = relations.adoptiveMother.map { PersonRefDTO($0, displayNames: displayNames) }
        adoptiveFather = relations.adoptiveFather.map { PersonRefDTO($0, displayNames: displayNames) }
        partnerships = relations.partners.map { partner in
            PersonPartnershipDTO(
                partnershipId: partner.partnershipID,
                partner: PersonRefDTO(partner.partner, displayNames: displayNames),
                isMarried: partner.isMarried,
                start: partner.startText,
                end: partner.endText,
                children: partner.children.map { PersonRefDTO($0.child, displayNames: displayNames) },
                childrenQueryEnabled: partner.isChildrenQueryEnabled
            )
        }
        ungroupedChildren = relations.ungroupedChildren.map {
            PersonRefDTO($0.child, displayNames: displayNames)
        }
        offices = relations.offices.map { office in
            PersonOfficeDTO(
                personOfficeId: office.personOfficeID,
                officeId: office.officeID,
                officeName: officeNames[office.officeID] ?? "",
                whenBegan: office.whenBegan,
                whenEnded: office.whenEnded,
                note: office.note,
                predecessors: office.predecessors.map { PersonSuccessionPeerDTO($0, displayNames: displayNames) },
                successors: office.successors.map { PersonSuccessionPeerDTO($0, displayNames: displayNames) },
                queryEnabled: office.isQueryEnabled
            )
        }
    }
}

/// One office STINT (a person may hold the same office multiple times).
/// `personOfficeId` is the stint's stable id — pass it back to
/// update_person_offices to address this stint.
private struct PersonOfficeDTO: Encodable {
    let personOfficeId: Int64?
    let officeId: Int64
    let officeName: String
    let whenBegan: String
    let whenEnded: String
    let note: String
    let predecessors: [PersonSuccessionPeerDTO]
    let successors: [PersonSuccessionPeerDTO]
    let queryEnabled: Bool
}

/// A succession entry: a specific stint of a peer ({instance_id,
/// person_office_id, display_value}) or a bare name ({name}).
private struct PersonSuccessionPeerDTO: Encodable {
    let instanceId: Int64?
    let personOfficeId: Int64?
    let displayValue: String?
    let name: String?

    init(_ peer: PersonSuccessionPeer, displayNames: [Int64: String]) {
        switch peer {
        case .holding(let holdingID, let instanceID):
            instanceId = instanceID
            personOfficeId = holdingID
            displayValue = displayNames[instanceID] ?? ""
            name = nil
        case .instance(let instanceID):
            instanceId = instanceID
            personOfficeId = nil
            displayValue = displayNames[instanceID] ?? ""
            name = nil
        case .bare(let bareName):
            instanceId = nil
            personOfficeId = nil
            displayValue = nil
            name = bareName
        }
    }
}

private struct OfficeSummaryDTO: Encodable {
    let id: Int64
    /// As stored: HTML, like a field value.
    let name: String
    /// `name` with its markup dropped — what the app shows and searches by.
    let displayName: String
    let description: String
    let holderCount: Int

    init(_ office: OfficeSummary) {
        id = office.id
        name = office.name
        displayName = office.displayName
        description = office.description
        holderCount = office.holderCount
    }
}

private struct PersonBuiltinQueryDTO: Encodable {
    let kind: String
    let partnershipId: Int64?
    let officeId: Int64?
    let displayName: String
    let enabled: Bool
    let interval: Int64?
    let queryState: Int?
    let lastAnsweredTimestamp: Int64?
    // Own and effective (max with the instance's) priority; nil when disabled.
    let priority: Int?
    let effectivePriority: Int?

    init(_ info: PersonBuiltinQueryInfo, instancePriority: Int) {
        kind = info.kind.rawValue
        partnershipId = info.partnershipID
        officeId = info.officeID
        displayName = info.displayName
        enabled = info.enabled
        interval = info.interval
        queryState = info.queryState?.rawValue
        lastAnsweredTimestamp = info.lastAnsweredTimestamp
        priority = info.priority
        effectivePriority = info.priority.map { max($0, instancePriority) }
    }
}

private struct UpdatePersonRelationsResultDTO: Encodable {
    let ok = true
    let instanceId: Int64
    let resetQueryCount: Int
    let relations: PersonRelationsDTO
}

private struct PersonConflictDTO: Encodable {
    let instanceId: Int64?
    let displayName: String
    let message: String
}

private struct PointMapPointDTO: Encodable {
    /// The point's id ON THIS INSTANCE: what its queries hang off, and what a
    /// map query's `query_type_id` is.
    let attachmentID: Int64
    /// The point's own, library id — the same on every PointMap showing it.
    let pointID: Int64
    // The point's shared fields.
    let name: String
    let hint: String
    let latitude: Double
    let longitude: Double
    let description: String
    let source: String
    // This instance's queries for it.
    let forwardEnabled: Bool
    let reverseEnabled: Bool
    let forwardInterval: Int64
    let reverseInterval: Int64
    // Each direction's own priority; nil while that direction is disabled.
    let forwardPriority: Int?
    let reversePriority: Int?

    /// `properties`: the full library point, when it was fetched (the
    /// instance fetch carries only what a map draws).
    init(_ point: PointMapPoint, properties: PointProperties?) {
        attachmentID = point.id
        pointID = point.pointID
        name = properties?.name ?? point.name
        hint = properties?.hint ?? point.hint
        latitude = properties?.latitude ?? point.latitude
        longitude = properties?.longitude ?? point.longitude
        description = properties?.description ?? ""
        source = properties?.source ?? ""
        forwardEnabled = point.forwardEnabled
        reverseEnabled = point.reverseEnabled
        forwardInterval = point.forwardInterval
        reverseInterval = point.reverseInterval
        forwardPriority = point.forwardEnabled ? point.forwardPriority : nil
        reversePriority = point.reverseEnabled ? point.reversePriority : nil
    }
}

private struct PointMapInstanceDTO: Encodable {
    let kind = "pointmap"
    let instanceID: Int64
    let title: String
    let description: String
    let defaultCenterLat: Double
    let defaultCenterLng: Double
    let defaultZoom: Double
    let showAllPointsInQuestion: Bool
    let pointSize: String
    // Named `Ids` (not `IDs`) so snake-case encoding yields boundary_ids.
    let boundaryIds: [Int64]
    let points: [PointMapPointDTO]
    // The instance's own study priority (set by get_instance).
    var priority: Int?

    init(_ instance: PointMapInstanceWithPoints, pointsByID: [Int64: LibraryPoint]) {
        instanceID = instance.instance.instanceID
        title = instance.instance.title
        description = instance.instance.description
        defaultCenterLat = instance.instance.defaultCenterLat
        defaultCenterLng = instance.instance.defaultCenterLng
        defaultZoom = instance.instance.defaultZoom
        showAllPointsInQuestion = instance.instance.showAllPointsInQuestion
        pointSize = instance.instance.pointSize.rawValue
        boundaryIds = instance.boundaryIDs
        points = instance.points.map { PointMapPointDTO($0, properties: pointsByID[$0.pointID]?.properties) }
    }
}

private struct BoundaryAttachmentDTO: Encodable {
    let attachmentID: Int64
    let boundaryID: Int64
    let name: String
    let forwardEnabled: Bool
    let reverseEnabled: Bool
    // Each direction's own priority; nil while that direction is disabled.
    let forwardPriority: Int?
    let reversePriority: Int?

    init(_ attachment: BoundaryMapAttachedBoundary) {
        attachmentID = attachment.id
        boundaryID = attachment.boundaryID
        name = attachment.name
        forwardEnabled = attachment.forwardEnabled
        reverseEnabled = attachment.reverseEnabled
        forwardPriority = attachment.forwardEnabled ? attachment.forwardPriority : nil
        reversePriority = attachment.reverseEnabled ? attachment.reversePriority : nil
    }
}

private struct BoundaryMapInstanceDTO: Encodable {
    let kind = "boundarymap"
    let instanceID: Int64
    let title: String
    let description: String
    let defaultCenterLat: Double
    let defaultCenterLng: Double
    let defaultZoom: Double
    let showAllBoundariesInQuestion: Bool
    let attachments: [BoundaryAttachmentDTO]
    // The instance's own study priority (set by get_instance).
    var priority: Int?

    init(_ instance: BoundaryMapInstanceWithBoundaries) {
        instanceID = instance.instance.instanceID
        title = instance.instance.title
        description = instance.instance.description
        defaultCenterLat = instance.instance.defaultCenterLat
        defaultCenterLng = instance.instance.defaultCenterLng
        defaultZoom = instance.instance.defaultZoom
        showAllBoundariesInQuestion = instance.instance.showAllBoundariesInQuestion
        attachments = instance.attachments.map { BoundaryAttachmentDTO($0) }
    }
}

private struct InstanceSearchResultDTO: Encodable {
    let id: Int64
    let displayValue: String
    // Present only when include_field_values is requested (never for map instances).
    let fields: [InstanceFieldValueDTO]?
}

private struct InstanceSearchSectionDTO: Encodable {
    let typeID: Int64
    let typeName: String
    let totalCount: Int
    let truncated: Bool
    let instances: [InstanceSearchResultDTO]
}

private struct CollectionDTO: Encodable {
    let id: Int64
    let name: String
    let description: String
    let visibleBeforeAnswer: Bool
    let instanceCount: Int
    // Joining the collection raises an instance's priority to this (1–10).
    let defaultPriority: Int

    init(_ c: Collection, defaultPriority: Int? = nil) {
        id = c.id
        name = c.name
        description = c.description
        visibleBeforeAnswer = c.visibleBeforeAnswer
        instanceCount = c.instanceCount
        self.defaultPriority = defaultPriority ?? c.defaultPriority
    }
}

private struct CollectionInstanceDTO: Encodable {
    let id: Int64
    let displayValue: String
}

private struct CollectionDetailDTO: Encodable {
    let collection: CollectionDTO
    let instances: [CollectionInstanceDTO]
}

private struct QuerySearchResultDTO: Encodable {
    let instanceID: Int64
    let queryTypeID: Int64
    let displayValue: String
    let queryTypeName: String
    // Map queries only: distinguishes a point/boundary's reverse card.
    let isReverse: Bool
    // Built-in Person queries only (query_type_id is 0 for them).
    let personKind: String?
    let partnershipId: Int64?
    let officeId: Int64?

    init(_ r: QuerySearchResult) {
        instanceID = r.instanceID
        queryTypeID = r.queryTypeID
        displayValue = r.displayValue
        queryTypeName = r.queryTypeName
        isReverse = r.isReverse
        personKind = r.personKind?.rawValue
        partnershipId = r.personPartnershipID
        officeId = r.personOfficeID
    }
}

private struct QuerySearchSectionDTO: Encodable {
    let typeID: Int64
    let typeName: String
    let totalCount: Int
    let truncated: Bool
    let queries: [QuerySearchResultDTO]
}

private struct StackDTO: Encodable {
    let id: Int64
    let name: String
    let search: String
    let description: String
    let isPinned: Bool
    // Present only when include_counts is requested; nil counts mean the
    // stack's search failed to parse.
    let blueQueryCount: Int?
    let redQueryCount: Int?
    let greenQueryCount: Int?
    let magentaQueryCount: Int?
    // Highest effective priority among the due (blue/red/green) queries;
    // nil when nothing is due (or counts weren't requested).
    let maxDuePriority: Int?

    init(_ s: Stack, counts: StackQueryCounts? = nil) {
        id = s.id
        name = s.name
        search = s.search
        description = s.description
        isPinned = s.isPinned
        blueQueryCount = counts?.blueQueryCount
        redQueryCount = counts?.redQueryCount
        greenQueryCount = counts?.greenQueryCount
        magentaQueryCount = counts?.magentaQueryCount
        maxDuePriority = counts?.maxDuePriority
    }
}

// MARK: - Argument parsing helpers

private extension [String: Value] {

    func requireString(_ key: String) throws -> String {
        guard let v = self[key], let s = v.stringValue else {
            throw MemorMCPToolError(message: "Missing or non-string argument `\(key)`.")
        }
        return s
    }

    func optionalString(_ key: String) throws -> String? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        guard let s = v.stringValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be a string.")
        }
        return s
    }

    func requireInt64(_ key: String) throws -> Int64 {
        guard let v = self[key] else {
            throw MemorMCPToolError(message: "Missing argument `\(key)`.")
        }
        if let i = v.intValue {
            return Int64(i)
        }
        if let s = v.stringValue, let i = Int64(s) {
            return i
        }
        throw MemorMCPToolError(message: "Argument `\(key)` must be an integer.")
    }

    func requireDouble(_ key: String) throws -> Double {
        guard let v = self[key] else {
            throw MemorMCPToolError(message: "Missing argument `\(key)`.")
        }
        if let d = v.doubleValue { return d }
        if let i = v.intValue { return Double(i) }
        if let s = v.stringValue, let d = Double(s) { return d }
        throw MemorMCPToolError(message: "Argument `\(key)` must be a number.")
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        if let b = v.boolValue { return b }
        throw MemorMCPToolError(message: "Argument `\(key)` must be a boolean.")
    }

    func optionalStringArray(_ key: String) throws -> [String]? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        guard let array = v.arrayValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be an array.")
        }
        return try array.map { elem -> String in
            guard let s = elem.stringValue else {
                throw MemorMCPToolError(message: "Argument `\(key)` must be an array of strings.")
            }
            return s
        }
    }

    func optionalInt64Array(_ key: String) throws -> [Int64]? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        return try requireInt64Array(key)
    }

    func requireInt64Array(_ key: String) throws -> [Int64] {
        guard let v = self[key] else {
            throw MemorMCPToolError(message: "Missing argument `\(key)`.")
        }
        guard let array = v.arrayValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be an array.")
        }
        return try array.map { elem -> Int64 in
            if let i = elem.intValue { return Int64(i) }
            if let s = elem.stringValue, let i = Int64(s) { return i }
            throw MemorMCPToolError(message: "Every element of `\(key)` must be an integer.")
        }
    }

    func optionalObjectArray(_ key: String) throws -> [[String: Value]]? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        return try requireObjectArray(key)
    }

    func requireObjectArray(_ key: String) throws -> [[String: Value]] {
        guard let v = self[key] else {
            throw MemorMCPToolError(message: "Missing argument `\(key)`.")
        }
        guard let array = v.arrayValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be an array.")
        }
        return try array.map { elem -> [String: Value] in
            guard let obj = elem.objectValue else {
                throw MemorMCPToolError(message: "Every element of `\(key)` must be an object.")
            }
            return obj
        }
    }

    func requireInt64KeyedStringMap(_ key: String) throws -> [Int64: String] {
        guard let v = self[key], let obj = v.objectValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be an object mapping field IDs to strings.")
        }
        var out: [Int64: String] = [:]
        for (k, val) in obj {
            guard let id = Int64(k) else {
                throw MemorMCPToolError(message: "Key `\(k)` in `\(key)` is not a valid integer.")
            }
            guard let s = val.stringValue else {
                throw MemorMCPToolError(message: "Value for key `\(k)` in `\(key)` must be a string.")
            }
            out[id] = s
        }
        return out
    }

    func optionalInt64KeyedStringMap(_ key: String) throws -> [Int64: String]? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        return try requireInt64KeyedStringMap(key)
    }

    func optionalInt64KeyedInt64Map(_ key: String) throws -> [Int64: Int64]? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        guard let obj = v.objectValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be an object mapping numeric IDs to numeric IDs.")
        }
        var out: [Int64: Int64] = [:]
        for (k, val) in obj {
            guard let id = Int64(k) else {
                throw MemorMCPToolError(message: "Key `\(k)` in `\(key)` is not a valid integer.")
            }
            if let i = val.intValue {
                out[id] = Int64(i)
            } else if let s = val.stringValue, let i = Int64(s) {
                out[id] = i
            } else {
                throw MemorMCPToolError(message: "Value for key `\(k)` in `\(key)` must be an integer.")
            }
        }
        return out
    }

    func optionalStringKeyedStringMap(_ key: String) throws -> [String: String]? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        guard let obj = v.objectValue else {
            throw MemorMCPToolError(message: "Argument `\(key)` must be an object mapping names to strings.")
        }
        var out: [String: String] = [:]
        for (k, val) in obj {
            guard let s = val.stringValue else {
                throw MemorMCPToolError(message: "Value for key `\(k)` in `\(key)` must be a string.")
            }
            out[k] = s
        }
        return out
    }

    func optionalInt64(_ key: String) throws -> Int64? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        return try requireInt64(key)
    }

    func optionalDouble(_ key: String) throws -> Double? {
        guard let v = self[key] else { return nil }
        if v.isNull { return nil }
        return try requireDouble(key)
    }

    func requireBool(_ key: String) throws -> Bool {
        guard let v = self[key], let b = v.boolValue else {
            throw MemorMCPToolError(message: "Missing or non-boolean argument `\(key)`.")
        }
        return b
    }
}

struct MemorMCPToolError: Error {
    let message: String
}
