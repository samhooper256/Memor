//
//  EditorSettings.swift
//  Memor
//
//  Persisted, app-wide editor-behavior preferences (singleton, UserDefaults-backed).
//

import Combine
import Foundation

@MainActor
final class EditorSettings: ObservableObject {
    static let shared = EditorSettings()
    private static let userDefaultsKey = "com.sam.Memor.editorSettings"

    @Published var autoReplaceHTMLEntities: Bool {
        didSet { persist() }
    }

    /// Settings › Instances › BoundaryMap "Show major cities in editor"
    /// (default on). Off puts the BoundaryMap Add/Edit editor's map on the
    /// label-free imagery style Study's maps use, so no city dots or names
    /// show — MapKit has no way to drop just the labels from the standard map.
    @Published var showMajorCitiesInBoundaryMapEditor: Bool {
        didSet { persist() }
    }

    private init() {
        let raw = UserDefaults.standard.dictionary(forKey: Self.userDefaultsKey) ?? [:]
        autoReplaceHTMLEntities = (raw["autoReplaceHTMLEntities"] as? Bool) ?? false
        showMajorCitiesInBoundaryMapEditor = (raw["showMajorCitiesInBoundaryMapEditor"] as? Bool) ?? true
    }

    private func persist() {
        UserDefaults.standard.set(
            [
                "autoReplaceHTMLEntities": autoReplaceHTMLEntities,
                "showMajorCitiesInBoundaryMapEditor": showMajorCitiesInBoundaryMapEditor,
            ],
            forKey: Self.userDefaultsKey
        )
    }
}
