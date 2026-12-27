//
//  QuickLookView.swift
//  GCP-Explorer
//
//  Created by albertini on 27/12/26.
//

import SwiftUI
import QuickLook

struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as QLPreviewItem }
    }
}
#Preview {
    // Create a temporary file in Documents to preview
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
    let sample = docs.appendingPathComponent("preview.txt")
    if !fm.fileExists(atPath: sample.path) {
        try? "Prévia do QuickLook".data(using: .utf8)?.write(to: sample)
    }
    return QuickLookView(url: sample)
}

