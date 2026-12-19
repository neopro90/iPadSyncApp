import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import UIKit

struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(fileURL: fileURL)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        let nav = UINavigationController(rootViewController: controller)
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        context.coordinator.fileURL = fileURL
        if let ql = uiViewController.viewControllers.first as? QLPreviewController {
            ql.reloadData()
        }
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var fileURL: URL

        init(fileURL: URL) {
            self.fileURL = fileURL
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            fileURL as NSURL
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct DocumentImportPicker: UIViewControllerRepresentable {
    let destinationFolderURL: URL
    let onImported: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(destinationFolderURL: destinationFolderURL, onImported: onImported)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.destinationFolderURL = destinationFolderURL
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var destinationFolderURL: URL
        let onImported: () -> Void

        init(destinationFolderURL: URL, onImported: @escaping () -> Void) {
            self.destinationFolderURL = destinationFolderURL
            self.onImported = onImported
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if !FileManager.default.fileExists(atPath: destinationFolderURL.path) {
                try? FileManager.default.createDirectory(at: destinationFolderURL, withIntermediateDirectories: true)
            }
            for src in urls {
                let target = destinationFolderURL.appendingPathComponent(src.lastPathComponent)
                if FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.removeItem(at: target)
                }
                try? FileManager.default.copyItem(at: src, to: target)
            }
            onImported()
        }
    }
}
