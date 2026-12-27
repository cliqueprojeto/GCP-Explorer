//
//  FileBrowserView.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct FileBrowserView: View {
    let rootURL: URL
    let title: String?
    let titleKey: LocalizedStringKey?

    @State private var items: [URL] = []
    @State private var alertError: LocalError?
    @State private var importerDestination: URL?
    @State private var shareItem: URL?
    @EnvironmentObject private var themeManager: ThemeManager

    init(rootURL: URL, title: String) {
        self.rootURL = rootURL
        self.title = title
        self.titleKey = nil
    }

    init(rootURL: URL, titleKey: LocalizedStringKey) {
        self.rootURL = rootURL
        self.titleKey = titleKey
        self.title = nil
    }

    var body: some View {
        List(items, id: \._id) { url in
            NavigationLink {
                if url.hasDirectoryPath {
                    FileBrowserView(rootURL: url, title: url.lastPathComponent)
                } else {
                    QuickLookView(url: url)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: url.hasDirectoryPath ? "folder" : "doc")
                        .foregroundStyle(themeManager.current.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                        Text(fileInfo(url))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .contextMenu {
                Button(role: .destructive) { delete(url) } label: {
                    Label("action_delete", systemImage: "trash")
                }
                Button { share(url) } label: {
                    Label("action_share", systemImage: "square.and.arrow.up")
                }
                if !url.hasDirectoryPath {
                    Button { rename(url) } label: {
                        Label("action_rename", systemImage: "pencil")
                    }
                }
            }
        }
        .navigationTitle(title.map(Text.init) ?? Text(titleKey ?? ""))
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Button { createFolder() } label: { Label("action_new_folder", systemImage: "folder.badge.plus") }
                    Button { importFiles() } label: { Label("action_import", systemImage: "tray.and.arrow.down") }
                } label: {
                    Image(systemName: "plus.circle")
                }
            }
        }
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .gcpPresentImporter)) { note in
            if let dest = note.object as? URL {
                importerDestination = dest
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gcpPresentShare)) { note in
            if let url = note.object as? URL {
                shareItem = url
            }
        }
        .sheet(item: $importerDestination) { dest in
            ImporterPicker(destination: dest) {
                load()
            }
        }
        .sheet(item: $shareItem) { url in
            ShareSheet(items: [url])
        }
        .alert(item: $alertError) { err in
            Alert(title: Text("error_title"), message: Text(err.message), dismissButton: .default(Text("ok")))
        }
    }

    private func load() {
        do {
            let fm = FileManager.default
            let contents = try fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])
            items = contents.sorted { a, b in
                if a.hasDirectoryPath != b.hasDirectoryPath { return a.hasDirectoryPath && !b.hasDirectoryPath }
                return (a.lastPathComponent.localizedCaseInsensitiveCompare(b.lastPathComponent) == .orderedAscending)
            }
        } catch {
            alertError = LocalError(message: error.localizedDescription)
        }
    }

    private func fileInfo(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let date = values?.contentModificationDate
        let size = values?.fileSize
        var parts: [String] = []
        if let date { parts.append(DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)) }
        if let size { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        return parts.joined(separator: " • ")
    }

    private func createFolder() {
        let newURL = rootURL.appendingPathComponent("Nova Pasta", conformingTo: .folder)
        var finalURL = newURL
        var i = 1
        while FileManager.default.fileExists(atPath: finalURL.path) {
            finalURL = rootURL.appendingPathComponent("Nova Pasta \(i)", conformingTo: .folder)
            i += 1
        }
        do {
            try FileManager.default.createDirectory(at: finalURL, withIntermediateDirectories: false)
            load()
        } catch { alertError = LocalError(message: error.localizedDescription) }
    }

    private func importFiles() {
        // Present a UIDocumentPicker via Notification for simplicity in this scaffold
        NotificationCenter.default.post(name: .gcpPresentImporter, object: rootURL)
    }

    private func delete(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            load()
        } catch { alertError = LocalError(message: error.localizedDescription) }
    }

    private func rename(_ url: URL) {
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var newName = base + " copia"
        var i = 1
        var newURL = url.deletingLastPathComponent().appendingPathComponent(newName).appendingPathExtension(ext)
        while FileManager.default.fileExists(atPath: newURL.path) {
            newName = base + " copia \(i)"
            newURL = url.deletingLastPathComponent().appendingPathComponent(newName).appendingPathExtension(ext)
            i += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: newURL)
            load()
        } catch { alertError = LocalError(message: error.localizedDescription) }
    }

    private func share(_ url: URL) {
        NotificationCenter.default.post(name: .gcpPresentShare, object: url)
    }
}

struct LocalError: Identifiable {
    let id = UUID()
    let message: String
}

private extension URL { var _id: String { path } }

extension Notification.Name {
    static let gcpPresentImporter = Notification.Name("gcpPresentImporter")
    static let gcpPresentShare = Notification.Name("gcpPresentShare")
}

// MARK: - Importer & Share presenters
struct ImporterPicker: UIViewControllerRepresentable {
    let destination: URL
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [.item]
        let c = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        c.allowsMultipleSelection = true
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: ImporterPicker
        init(_ parent: ImporterPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let fm = FileManager.default
            for src in urls {
                let _ = src.startAccessingSecurityScopedResource()
                defer { src.stopAccessingSecurityScopedResource() }
                let name = src.lastPathComponent
                var destURL = parent.destination.appendingPathComponent(name)
                var i = 1
                while fm.fileExists(atPath: destURL.path) {
                    let base = destURL.deletingPathExtension().lastPathComponent
                    let ext = destURL.pathExtension
                    let newName = "\(base) (\(i)).\(ext)"
                    destURL = parent.destination.appendingPathComponent(newName)
                    i += 1
                }
                do {
                    if fm.fileExists(atPath: destURL.path) { try fm.removeItem(at: destURL) }
                    try fm.copyItem(at: src, to: destURL)
                } catch { print("Import copy error: \(error)") }
            }
            parent.onComplete()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.onComplete() }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

extension URL: Identifiable { public var id: String { path } }
