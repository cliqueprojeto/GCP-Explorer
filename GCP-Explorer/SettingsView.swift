//
//  SettingsView.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import SwiftUI
import SafariServices
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var themeManager: ThemeManager
    @EnvironmentObject private var languageManager: LanguageManager

    @State private var showAbout = false

    var body: some View {
        Form {
            Section(header: Text("appearance_section")) {
                Picker("theme_picker", selection: Binding(get: { themeManager.current.id }, set: { id in
                    if let t = themeManager.themes.first(where: { $0.id == id }) { themeManager.select(t) }
                })) {
                    ForEach(themeManager.themes) { theme in
                        HStack {
                            Circle().fill(theme.accent).frame(width: 18, height: 18)
                            Text(theme.nameKey)
                        }.tag(theme.id)
                    }
                }
            }

            Section(header: Text("language_section")) {
                Picker("language_picker", selection: $languageManager.selected) {
                    ForEach(LanguageManager.Language.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
            }

            Section(header: Text("permissions_section")) {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("open_settings", systemImage: "lock.open")
                }
            }

            Section(header: Text("about_section")) {
                Button {
                    showAbout.toggle()
                } label: {
                    Label("about_button", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle(Text("settings_title"))
        .sheet(isPresented: $showAbout) {
            AboutView()
        }
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.fill.badge.person.crop")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("about_app_name")
                .font(.title2.bold())
            Text("about_developer_line")
                .multilineTextAlignment(.center)
            Link("about_website", destination: URL(string: "https://gestaoculturalpro.com.br")!)
            VStack(spacing: 8) {
                Text("about_qrcode_label")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                QRCodeView(text: "https://gestaoculturalpro.com.br")
                    .frame(width: 140, height: 140)
            }
            Text("about_support_line")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}
