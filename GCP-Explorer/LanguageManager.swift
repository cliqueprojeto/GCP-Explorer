//
//  LanguageManager.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import SwiftUI
import Combine

final class LanguageManager: ObservableObject {
    enum Language: String, CaseIterable, Identifiable {
        case system
        case portuguese
        case english
        case spanish
        var id: String { rawValue }

        var locale: Locale? {
            switch self {
            case .system: return nil
            case .portuguese: return Locale(identifier: "pt_BR")
            case .english: return Locale(identifier: "en_US")
            case .spanish: return Locale(identifier: "es_ES")
            }
        }

        var displayName: LocalizedStringKey {
            switch self {
            case .system: return "language_system"
            case .portuguese: return "language_portuguese"
            case .english: return "language_english"
            case .spanish: return "language_spanish"
            }
        }
    }

    @Published var selected: Language { didSet { save() } }

    var locale: Locale {
        selected.locale ?? Locale.current
    }

    private let key = "gcp_language_selected"

    init() {
        if let raw = UserDefaults.standard.string(forKey: key), let lang = Language(rawValue: raw) {
            selected = lang
        } else {
            selected = .system
        }
    }

    func save() { UserDefaults.standard.set(selected.rawValue, forKey: key) }
}
