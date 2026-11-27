//
//  PointPicker.swift
//  Memor
//
//  The PointMap editor's unified Add Point list: every point of the library,
//  filtered and ranked by the typed text, shown in the shared picker panel
//  (Shared/PickerPanel.swift) with "Create point “…”" pinned on top. The
//  editor presents it (InstanceEditorWindowView.presentAddPointPicker); this
//  file holds what a row shows and the ranking.
//

import Foundation

/// One library point as the Add Point list shows it.
struct PointPickerEntry: Hashable {
    let pointID: Int64
    /// The point's name rendered to one line of plain text, as a row label
    /// renders it; what the typed text is matched against.
    let displayName: String
    let hint: String
    /// The gray text after the name: hint, coordinates, the PointMaps it is
    /// in — enough to tell two points of the same name apart.
    let detail: String
    /// Already in the PointMap being edited: listed, grayed out, not choosable.
    let isListed: Bool

    init(pointID: Int64, displayName: String, hint: String, detail: String, isListed: Bool) {
        self.pointID = pointID
        self.displayName = displayName
        self.hint = hint
        self.detail = detail
        self.isListed = isListed
    }

    /// `displayName` is the caller's rendering of `row.point.properties.name`
    /// (`fieldDisplayPlainText`).
    init(row: PointLibraryRow, displayName: String, isListed: Bool) {
        let properties = row.point.properties
        var parts: [String] = []
        if !properties.hint.isEmpty {
            parts.append(properties.hint)
        }
        parts.append(String(format: "%.2f, %.2f", properties.latitude, properties.longitude))
        if row.pointMaps.isEmpty {
            parts.append("in no PointMap")
        } else {
            parts.append(row.pointMaps.map { $0.title.isEmpty ? "(untitled)" : $0.title }.joined(separator: ", "))
        }
        self.init(
            pointID: row.point.id,
            displayName: displayName,
            hint: properties.hint,
            detail: isListed ? "(already in this PointMap)" : parts.joined(separator: " \u{00B7} "),
            isListed: isListed
        )
    }
}

enum PointPickerRanking {
    /// The entries that match `text`, best first: points whose name STARTS
    /// with it, then points whose name contains it, then points only their
    /// hint matches — each group in name order. Letter case and diacritics
    /// don't count ("cordoba" finds "Córdoba"). Empty text is every point in
    /// name order.
    static func ranked(_ entries: [PointPickerEntry], for text: String) -> [PointPickerEntry] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func inNameOrder(_ entries: [PointPickerEntry]) -> [PointPickerEntry] {
            entries.sorted { lhs, rhs in
                switch lhs.displayName.localizedStandardCompare(rhs.displayName) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return lhs.pointID < rhs.pointID
                }
            }
        }
        guard !needle.isEmpty else { return inNameOrder(entries) }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var nameStarts: [PointPickerEntry] = []
        var nameContains: [PointPickerEntry] = []
        var hintOnly: [PointPickerEntry] = []
        for entry in entries {
            if entry.displayName.range(of: needle, options: options.union(.anchored)) != nil {
                nameStarts.append(entry)
            } else if entry.displayName.range(of: needle, options: options) != nil {
                nameContains.append(entry)
            } else if entry.hint.range(of: needle, options: options) != nil {
                hintOnly.append(entry)
            }
        }
        return inNameOrder(nameStarts) + inNameOrder(nameContains) + inNameOrder(hintOnly)
    }
}
