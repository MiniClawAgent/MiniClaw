import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 附件三选项：系统选择器只回传临时 URL，落盘统一交给 ChatAttachmentStore。
struct ChatAttachmentPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode?
    let onPick: ([URL]) -> Void

    private enum Mode: String, Identifiable {
        case files, library, camera
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            List {
                Button(String(localized: "files")) { mode = .files }
                Button(String(localized: "photo_library")) { mode = .library }
                Button(String(localized: "take_photo")) { mode = .camera }
                    .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            }
            .navigationTitle(String(localized: "add_attachment"))
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(String(localized: "done")) { dismiss() }
                }
            }
            .sheet(item: $mode) { mode in
                switch mode {
                case .files: DocumentPicker(onPick: handle)
                case .library: ImagePicker(source: .photoLibrary, onPick: handle)
                case .camera: ImagePicker(source: .camera, onPick: handle)
                }
            }
        }
    }

    private func handle(_ urls: [URL]) {
        if !urls.isEmpty { onPick(urls) }
        mode = nil
        dismiss()
    }
}

private struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        controller.allowsMultipleSelection = true
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) { onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onPick([]) }
    }
}

private struct ImagePicker: UIViewControllerRepresentable {
    let source: UIImagePickerController.SourceType
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = source
        controller.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let url = (info[.imageURL] as? URL) ?? (info[.mediaURL] as? URL)
            if let url {
                onPick([url])
            } else if let image = info[.originalImage] as? UIImage,
                      let data = image.jpegData(compressionQuality: 0.9) {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).jpg")
                try? data.write(to: url)
                onPick([url])
            } else {
                onPick([])
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onPick([]) }
    }
}
