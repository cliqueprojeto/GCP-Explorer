//
//  ContentView.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    // Managers for theme, language and bookmarks
    @StateObject private var themeManager = ThemeManager()
    @StateObject private var languageManager = LanguageManager()
    @StateObject private var bookmarkStore = BookmarkStore()

    // Selection state for sidebar
    enum SidebarSelection: Hashable, Identifiable {
        case sandbox
        case bookmark(UUID)
        case toolPDF
        case toolMedia
        case settings
        var id: String {
            switch self {
            case .sandbox: return "sandbox"
            case .bookmark(let id): return "bookmark_\(id.uuidString)"
            case .toolPDF: return "tool_pdf"
            case .toolMedia: return "tool_media"
            case .settings: return "settings"
            }
        }
    }

    @State private var selection: SidebarSelection? = .sandbox

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.automatic)) {
            sidebar
        } detail: {
            detail
        }
        .environment(\.locale, languageManager.locale)
        .environmentObject(themeManager)
        .environmentObject(languageManager)
        .environmentObject(bookmarkStore)
        .tint(themeManager.current.accent)
    }

    // MARK: - Sidebar
    private var sidebar: some View {
        List(selection: $selection) {
            Section(header: Text("files_section_title")) {
                NavigationLink(value: SidebarSelection.sandbox) {
                    Label("files_my_space", systemImage: "internaldrive")
                }
                if bookmarkStore.bookmarks.isEmpty == false {
                    ForEach(bookmarkStore.bookmarks) { bm in
                        NavigationLink(value: SidebarSelection.bookmark(bm.id)) {
                            Label(bm.name, systemImage: bm.isFolder ? "folder" : "doc")
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                bookmarkStore.remove(bm)
                            } label: {
                                Label("action_remove", systemImage: "trash")
                            }
                        }
                    }
                }
                Button {
                    bookmarkStore.presentFolderPicker.toggle()
                } label: {
                    Label("action_connect_folder", systemImage: "link")
                }
            }

            Section(header: Text("tools_section_title")) {
                NavigationLink(value: SidebarSelection.toolPDF) {
                    Label("tool_gcp_pdf", systemImage: "doc.richtext")
                }
                NavigationLink(value: SidebarSelection.toolMedia) {
                    Label("tool_fluid_media", systemImage: "film")
                }
            }

            Section(header: Text("settings_section_title")) {
                NavigationLink(value: SidebarSelection.settings) {
                    Label("settings_title", systemImage: "gear")
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(Text("app_title"))
        .sheet(isPresented: $bookmarkStore.presentFolderPicker) {
            FolderPicker { url in
                if let url {
                    bookmarkStore.addFolderBookmark(url: url)
                    selection = bookmarkStore.bookmarks.last.map { .bookmark($0.id) } ?? .sandbox
                }
            }
        }
    }

    // MARK: - Detail
    @ViewBuilder
    private var detail: some View {
        switch selection ?? .sandbox {
        case .sandbox:
            FileBrowserView(rootURL: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!, titleKey: "files_my_space")
        case .bookmark(let id):
            if let bm = bookmarkStore.bookmarks.first(where: { $0.id == id }), let url = bookmarkStore.resolveURL(for: bm) {
                FileBrowserView(rootURL: url, title: bm.name)
            } else {
                ContentPlaceholderView(textKey: "placeholder_unavailable")
            }
        case .toolPDF:
            ToolPlaceholderView(titleKey: "tool_gcp_pdf", systemImage: "doc.richtext")
        case .toolMedia:
            ToolPlaceholderView(titleKey: "tool_fluid_media", systemImage: "film")
        case .settings:
            SettingsView()
        }
    }
}

// MARK: - Placeholder views
struct ContentPlaceholderView: View {
    let textKey: LocalizedStringKey
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(textKey)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

struct ToolPlaceholderView: View {
    let titleKey: LocalizedStringKey
    let systemImage: String
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: systemImage)
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(titleKey)
                .font(.title2.bold())
            Text("placeholder_tools_integration")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
        }
        .navigationTitle(Text(titleKey))
    }
}

// MARK: - Folder Picker
struct FolderPicker: UIViewControllerRepresentable {
    var onPick: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.folder], asCopy: false)
        controller.allowsMultipleSelection = false
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FolderPicker
        init(_ parent: FolderPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onPick(nil)
        }
    }
}

#Preview {
    ContentView()
}
