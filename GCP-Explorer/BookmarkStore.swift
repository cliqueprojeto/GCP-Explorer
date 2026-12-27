//
//  BookmarkStore.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import Foundation
import Combine
import UniformTypeIdentifiers

struct FolderBookmark: Identifiable, Equatable {
    let id: UUID
    let name: String
    let data: Data
    let isFolder: Bool
}

final class BookmarkStore: ObservableObject {
    @Published var bookmarks: [FolderBookmark] = []
    @Published var presentFolderPicker: Bool = false

    private let key = "gcp_folder_bookmarks"

    init() {
        load()
    }

    func addFolderBookmark(url: URL) {
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? true
            let item = FolderBookmark(id: UUID(), name: name, data: data, isFolder: isFolder)
            bookmarks.append(item)
            save()
        } catch {
            print("Failed to create bookmark: \(error)")
        }
    }

    func resolveURL(for bookmark: FolderBookmark) -> URL? {
        var isStale = false
        do {
            let url = try URL(resolvingBookmarkData: bookmark.data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
            _ = url.startAccessingSecurityScopedResource()
            return url
        } catch {
            print("Failed to resolve bookmark: \(error)")
            return nil
        }
    }

    func remove(_ bookmark: FolderBookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        save()
    }

    private func save() {
        let raw = bookmarks.map { [
            "id": $0.id.uuidString,
            "name": $0.name,
            "data": $0.data.base64EncodedString(),
            "isFolder": $0.isFolder ? "1" : "0"
        ] }
        UserDefaults.standard.set(raw, forKey: key)
    }

    private func load() {
        guard let raw = UserDefaults.standard.array(forKey: key) as? [[String: String]] else { return }
        bookmarks = raw.compactMap { dict in
            guard let idString = dict["id"], let id = UUID(uuidString: idString),
                  let name = dict["name"], let dataString = dict["data"], let data = Data(base64Encoded: dataString),
                  let isFolderString = dict["isFolder"] else { return nil }
            let isFolder = isFolderString == "1"
            return FolderBookmark(id: id, name: name, data: data, isFolder: isFolder)
        }
    }
}

