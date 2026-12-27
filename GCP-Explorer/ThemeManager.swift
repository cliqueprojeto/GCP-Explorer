//
//  ThemeManager.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import SwiftUI
import Combine

struct AppTheme: Identifiable, Equatable {
    let id: String
    let nameKey: LocalizedStringKey
    let accent: Color
    let background: Color
    let foreground: Color
}

final class ThemeManager: ObservableObject {
    @Published var current: AppTheme {
        didSet { save() }
    }

    let themes: [AppTheme] = [
        AppTheme(id: "gcp_gold", nameKey: "theme_GCP_Gold", accent: Color(red: 0.95, green: 0.75, blue: 0.2), background: Color(UIColor.systemBackground), foreground: .primary),
        AppTheme(id: "midnight", nameKey: "theme_Midnight", accent: Color(red: 0.3, green: 0.5, blue: 1.0), background: Color(UIColor.systemBackground), foreground: .primary),
        AppTheme(id: "ocean", nameKey: "theme_Ocean", accent: Color(red: 0.1, green: 0.7, blue: 0.8), background: Color(UIColor.systemBackground), foreground: .primary),
        AppTheme(id: "forest", nameKey: "theme_Forest", accent: Color(red: 0.15, green: 0.6, blue: 0.3), background: Color(UIColor.systemBackground), foreground: .primary),
        AppTheme(id: "graphite", nameKey: "theme_Graphite", accent: Color.gray, background: Color(UIColor.systemBackground), foreground: .primary)
    ]

    private let key = "gcp_theme_current"

    init() {
        if let savedID = UserDefaults.standard.string(forKey: key),
           let found = themes.first(where: { $0.id == savedID }) {
            current = found
        } else {
            current = themes.first!
        }
    }

    func select(_ theme: AppTheme) { current = theme }

    private func save() {
        UserDefaults.standard.set(current.id, forKey: key)
    }
}
