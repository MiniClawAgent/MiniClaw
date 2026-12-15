import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 附件来源：由「+」处的小菜单选择，然后才拉起对应的系统选择器（全屏，不是半屏 sheet）。
enum ChatAttachmentSource: String, Identifiable {
    case files, library, camera
    var id: String { rawValue }
}

/// 单个来源的选择器：只回传临时 URL，落盘统一交给 ChatAttachmentStore。
struct ChatAttachmentPicker: View {
    @Environment(\.dismiss) private var dismiss
    let source: ChatAttachmentSource
    let onPick: ([URL]) -> Void

    var body: some View {
        Group {
            switch source {
            case .files:
                DocumentPicker(onPick: handle)
            case .library:
                ImagePicker(source: .photoLibrary, onPick: handle)
            case .camera:
                ImagePicker(source: .camera, onPick: handle)
            }
        }
        .ignoresSafeArea()
    }

    private func handle(_ urls: [URL]) {
        if !urls.isEmpty { onPick(urls) }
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
                let temp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).jpg")
                try? data.write(to: temp)
                onPick([temp])
            } else {
                onPick([])
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onPick([]) }
    }
}
