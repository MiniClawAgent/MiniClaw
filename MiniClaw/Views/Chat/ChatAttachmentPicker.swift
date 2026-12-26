import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Photos

/// 附件来源：输入框第二行「+」打开底部附件面板（与键盘等高），点面板里的来源，
/// 再拉起对应系统选择器。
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


// MARK: - S95 底部附件选择面板（与键盘等高，Notion 同款布局）

/// 底部面板：顶部是相机 + 最近照片缩略图横条，下面「照片 / 文件 / 相机」三行。
/// 高度由外层 ChatView 用 keyboardHeight 给（挂在 safeAreaInset）。
struct ChatAttachmentPanel: View {
    let selectedPhotoAssetIDs: Set<String>
    let onSelectSource: (ChatAttachmentSource) -> Void
    /// (PHAsset.localIdentifier, 导出的临时 URL) —— 选中后才由外层落盘。
    let onPickURLs: (String, [URL]) -> Void
    /// 再点已选中的缩略图：外层把对应附件删掉。
    let onDeselectAsset: (String) -> Void

    @StateObject private var recent = RecentPhotoLibrary()

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    var body: some View {
        VStack(spacing: 0) {
            if cameraAvailable || !recent.assets.isEmpty {
                recentStrip
            }
            Divider().opacity(0.35)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    sourceRow(icon: "photo.on.rectangle",
                              title: String(localized: "attachment_panel_photos_title"),
                              subtitle: String(localized: "attachment_panel_photos_subtitle")) {
                        onSelectSource(.library)
                    }
                    Divider().padding(.leading, 58)
                    sourceRow(icon: "folder",
                              title: String(localized: "files"),
                              subtitle: String(localized: "attachment_panel_files_subtitle")) {
                        onSelectSource(.files)
                    }
                    if cameraAvailable {
                        Divider().padding(.leading, 58)
                        sourceRow(icon: "camera",
                                  title: String(localized: "take_photo"),
                                  subtitle: String(localized: "attachment_panel_camera_subtitle")) {
                            onSelectSource(.camera)
                        }
                    }
                }
            }
        }
        // [S114] 内容整体下移16：照片条 top14 + 这16 = 30 > 顶部圆角28，
        // 28pt 圆角区保持空，横条两边的裁剪边直接贴面板左右边（全宽）。
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            TopRoundedRectangle(radius: 28)
                .fill(.regularMaterial)
                .ignoresSafeArea(edges: .bottom)
        }
        .task { await recent.load() }
    }

    private var recentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if cameraAvailable {
                    Button { onSelectSource(.camera) } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: ChatLayoutMetrics.attachmentThumbnailCornerRadius, style: .continuous)
                                .fill(Color(.secondarySystemBackground))
                            Image(systemName: "camera")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: ChatLayoutMetrics.attachmentThumbnailSize, height: ChatLayoutMetrics.attachmentThumbnailSize)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(String(localized: "take_photo")))
                }
                ForEach(recent.assets, id: \.localIdentifier) { asset in
                    PhotoAssetTile(asset: asset,
                                   isSelected: selectedPhotoAssetIDs.contains(asset.localIdentifier)) {
                        if selectedPhotoAssetIDs.contains(asset.localIdentifier) {
                            onDeselectAsset(asset.localIdentifier)
                        } else {
                            recent.export(asset) { urls in
                                if !urls.isEmpty { onPickURLs(asset.localIdentifier, urls) }
                            }
                        }
                    }
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 10)
        }
        // [S114] 唐唐反馈：S113 把滚动裁剪区左右内缩16 的切口太生硬。
        // 回成全宽贴边（无 horizontal padding），裁剪边就在面板左右边；
        // 同时整个板块内容顶部下移 16（见外层 VStack padding），
        // 加上原来的 top14，照片条起点=30pt，让 28pt 顶部圆角完全空出来。
        .frame(height: 102)
        .clipped()
    }

    private func sourceRow(icon: String, title: String, subtitle: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 21, weight: .medium))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 顶部圆角、底部直角的面板背景（iOS16 没有 UnevenRoundedRectangle）。
private struct TopRoundedRectangle: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect,
                          byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

/// 最近照片缩略图：PHAsset → 小图。
private struct PhotoAssetTile: View {
    let asset: PHAsset
    let isSelected: Bool
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(.secondarySystemBackground)
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: ChatLayoutMetrics.attachmentThumbnailSize, height: ChatLayoutMetrics.attachmentThumbnailSize)
                .clipShape(RoundedRectangle(cornerRadius: ChatLayoutMetrics.attachmentThumbnailCornerRadius, style: .continuous))

                // 选中态：蓝底白勾（与参考截图一致）；再点即反选。
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.9),
                                     isSelected ? Color.accentColor : Color.black.opacity(0.28))
                    .padding(5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(isSelected ? "selected" : "")
        .task(id: asset.localIdentifier) { loadThumbnail() }
    }

    private func loadThumbnail() {
        // [S96] 旧 180px fastFormat 在 3x 屏 78pt 的格子里被放大到发糊。
        // 目标边长 ≈ 78×3×1.25，并改 highQuality 出图。
        let edge = ChatLayoutMetrics.attachmentThumbnailSize * UIScreen.main.scale * 1.25
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: edge, height: edge),
            contentMode: .aspectFill,
            options: options) { result, _ in
                guard let result else { return }
                DispatchQueue.main.async { image = result }
            }
    }
}

/// 最近照片加载与导出（只读相册；授权由系统弹窗）。
@MainActor
private final class RecentPhotoLibrary: ObservableObject {
    @Published private(set) var assets: [PHAsset] = []

    func load() async {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 12
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var fetched: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in fetched.append(asset) }
        assets = fetched
    }

    /// 选中最近照片：取原始数据 → 写临时 URL → 走已有 ChatAttachmentStore 落盘。
    func export(_ asset: PHAsset, completion: @escaping ([URL]) -> Void) {
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
            data, _, _, _ in
            guard let data else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let original = PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "photo.jpg"
            var ext = (original as NSString).pathExtension
            if ext.isEmpty { ext = "jpg" }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(ext)")
            do {
                try data.write(to: url)
                DispatchQueue.main.async { completion([url]) }
            } catch {
                DispatchQueue.main.async { completion([]) }
            }
        }
    }
}
