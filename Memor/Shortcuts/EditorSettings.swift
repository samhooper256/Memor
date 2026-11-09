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

    /// Settings › Instances › BoundaryMap "Use satellite map in editor"
    /// (default off). On puts the BoundaryMap Add/Edit editor's map on the
    /// label-free imagery style Study's maps use — no city dots or names;
    /// off is the standard map. (MapKit has no way to drop just the labels
    /// from the standard map, which is what the first cut of this setting,
    /// "Show major cities in editor", described itself as doing.)
    @Published var useSatelliteMapInBoundaryMapEditor: Bool {
        didSet { persist() }
    }

    private init() {
        let raw = UserDefaults.standard.dictionary(forKey: Self.userDefaultsKey) ?? [:]
        autoReplaceHTMLEntities = (raw["autoReplaceHTMLEntities"] as? Bool) ?? false
        if let useSatellite = raw["useSatelliteMapInBoundaryMapEditor"] as? Bool {
            useSatelliteMapInBoundaryMapEditor = useSatellite
        } else if let showCities = raw["showMajorCitiesInBoundaryMapEditor"] as? Bool {
            // The setting's first name (Nov 2026) had the opposite sense; a
            // saved choice carries over. The old key is dropped on the next
            // persist, which writes the whole dictionary.
            useSatelliteMapInBoundaryMapEditor = !showCities
        } else {
            useSatelliteMapInBoundaryMapEditor = false
        }
    }

    private func persist() {
        UserDefaults.standard.set(
            [
                "autoReplaceHTMLEntities": autoReplaceHTMLEntities,
                "useSatelliteMapInBoundaryMapEditor": useSatelliteMapInBoundaryMapEditor,
            ],
            forKey: Self.userDefaultsKey
        )
    }
}
