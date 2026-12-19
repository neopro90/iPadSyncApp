import SwiftUI
import UIKit
import AVKit

struct MediaThumbnailCellView: View {
    let item: VaultMediaItem
    let isFavorite: Bool
    let isSelected: Bool
    let isSelectionMode: Bool

    @State private var thumbnail: UIImage? = nil
    @State private var durationText: String? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(UIColor.secondarySystemBackground)

                if let img = thumbnail {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    Image(systemName: item.isVideo ? "film" : "photo")
                        .font(.title3)
                        .foregroundColor(.secondary.opacity(0.5))
                }

                // Bottom overlay for Favorite heart & Video duration
                VStack {
                    HStack {
                        if item.isPrivateVault {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                                .padding(5)
                        }
                        Spacer()
                        if isSelectionMode {
                            ZStack {
                                Circle()
                                    .fill(isSelected ? Color.accentColor : Color.black.opacity(0.32))
                                    .frame(width: 24, height: 24)
                                Circle()
                                    .stroke(Color.white, lineWidth: 1.8)
                                    .frame(width: 24, height: 24)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.white)
                                }
                            }
                            .shadow(color: Color.black.opacity(0.25), radius: 2, x: 0, y: 1)
                            .padding(6)
                        }
                    }
                    Spacer()
                    HStack {
                        if isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.caption2)
                                .foregroundColor(.white)
                                .shadow(radius: 2)
                        }
                        Spacer()
                        if item.isVideo {
                            HStack(spacing: 3) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9))
                                Text(durationText ?? "Video")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.6))
                            .cornerRadius(4)
                        }
                    }
                    .padding(6)
                }

                if isSelectionMode && isSelected {
                    Color.white.opacity(0.22)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: item.id) {
            if thumbnail == nil {
                thumbnail = await VaultThumbnailCache.shared.thumbnail(for: item)
            }
            if item.isVideo && durationText == nil {
                durationText = await VaultThumbnailCache.shared.videoDurationText(for: item)
            }
        }
    }
}

// MARK: - Hardware-Accelerated Pinch-to-Zoom UIScrollView

struct ZoomableImageScrollView: UIViewRepresentable {
    let mediaItem: VaultMediaItem
    let reloadToken: UUID
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.delegate = context.coordinator

        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.frame = scrollView.bounds
        scrollView.addSubview(imageView)
        context.coordinator.imageView = imageView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.loadImage(item: mediaItem, tokenKey: "\(mediaItem.storageKey)_\(reloadToken.uuidString)")
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        let combinedKey = "\(mediaItem.storageKey)_\(reloadToken.uuidString)"
        if context.coordinator.loadedKey != combinedKey {
            scrollView.setZoomScale(1.0, animated: false)
            context.coordinator.loadImage(item: mediaItem, tokenKey: combinedKey)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var loadedKey: String?
        var onSingleTap: () -> Void

        init(onSingleTap: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
        }

        func loadImage(item: VaultMediaItem, tokenKey: String) {
            loadedKey = tokenKey
            Task.detached(priority: .userInitiated) {
                let img: UIImage?
                if item.isPrivateVault {
                    if let plainData = try? VaultCryptoService.shared.decryptFileToMemory(at: item.url) {
                        img = UIImage(data: plainData)
                    } else {
                        img = nil
                    }
                } else {
                    img = UIImage(contentsOfFile: item.url.path)
                }
                await MainActor.run { [weak self] in
                    guard let self = self, self.loadedKey == tokenKey else { return }
                    self.imageView?.image = img
                }
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView = recognizer.view as? UIScrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let targetScale: CGFloat = 2.6
                let w = scrollView.bounds.width / targetScale
                let h = scrollView.bounds.height / targetScale
                let rect = CGRect(x: point.x - (w / 2), y: point.y - (h / 2), width: w, height: h)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}

struct VaultVideoContainerView: View {
    let mediaItem: VaultMediaItem

    @State private var playableURL: URL? = nil
    @State private var tempDecryptedURL: URL? = nil

    var body: some View {
        Group {
            if let url = playableURL {
                FullScreenVideoPlayerRepresentable(videoURL: url)
            } else {
                ProgressView("Đang giải mã video...")
                    .foregroundColor(.white)
            }
        }
        .onAppear {
            prepareVideo()
        }
        .onDisappear {
            if let temp = tempDecryptedURL {
                try? FileManager.default.removeItem(at: temp)
                tempDecryptedURL = nil
            }
        }
    }

    private func prepareVideo() {
        if !mediaItem.isPrivateVault || !VaultCryptoService.shared.isEncryptedFile(at: mediaItem.url) {
            playableURL = mediaItem.url
            return
        }
        let itemURL = mediaItem.url
        Task.detached(priority: .userInitiated) {
            if let decURL = try? VaultCryptoService.shared.decryptToEphemeralTempFile(from: itemURL) {
                await MainActor.run {
                    self.tempDecryptedURL = (decURL != itemURL) ? decURL : nil
                    self.playableURL = decURL
                }
            }
        }
    }
}

struct FullScreenVideoPlayerRepresentable: UIViewControllerRepresentable {
    let videoURL: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(url: videoURL)
        controller.showsPlaybackControls = true
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if (uiViewController.player?.currentItem?.asset as? AVURLAsset)?.url != videoURL {
            uiViewController.player?.pause()
            uiViewController.player = AVPlayer(url: videoURL)
        }
    }
}

// MARK: - Full-Screen Apple Photos Pager + Slideshow

struct FullScreenMediaPagerView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @Environment(\.presentationMode) private var presentationMode

    let items: [VaultMediaItem]
    @State var currentIndex: Int

    @State private var showChrome: Bool = true
    @State private var isSlideshowPlaying: Bool = false
    @State private var showInfoAlert: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var editingMediaItem: VaultMediaItem? = nil
    @State private var imageReloadToken: UUID = UUID()
    @State private var shareURLItem: PreviewableFileItem? = nil
    @State private var toastMessage: String? = nil

    private let slideshowTimer = Timer.publish(every: 3.5, on: .main, in: .common).autoconnect()

    private var currentItem: VaultMediaItem? {
        guard !items.isEmpty, currentIndex >= 0, currentIndex < items.count else { return nil }
        return items[currentIndex]
    }

    var body: some View {
        ZStack {
            Color(showChrome ? UIColor.systemBackground : UIColor.black)
                .ignoresSafeArea()

            if items.isEmpty {
                Text("Không còn ảnh trong danh sách.")
                    .foregroundColor(.secondary)
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, media in
                        Group {
                            if media.isVideo {
                                VaultVideoContainerView(mediaItem: media)
                                    .ignoresSafeArea()
                            } else {
                                ZoomableImageScrollView(mediaItem: media, reloadToken: imageReloadToken) {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showChrome.toggle()
                                    }
                                }
                                .ignoresSafeArea()
                            }
                        }
                        .tag(idx)
                    }
                }
                .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                .ignoresSafeArea()
            }

            if showChrome, let active = currentItem {
                VStack {
                    // Top Bar
                    HStack {
                        Button {
                            isSlideshowPlaying = false
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Đóng")
                            }
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial)
                            .cornerRadius(18)
                        }

                        Spacer()

                        VStack(spacing: 1) {
                            Text(active.albumName)
                                .font(.subheadline.weight(.semibold))
                            Text("\(currentIndex + 1) / \(items.count)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .cornerRadius(14)

                        Spacer()

                        if !active.isVideo {
                            Button {
                                isSlideshowPlaying = false
                                editingMediaItem = active
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "crop.rotate")
                                    Text("Sửa")
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial)
                                .cornerRadius(18)
                            }
                        }

                        Button {
                            showInfoAlert = true
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.title3)
                                .padding(10)
                                .background(.ultraThinMaterial)
                                .clipShape(Circle())
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)

                    Spacer()

                    if let toast = toastMessage {
                        Text(toast)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color.black.opacity(0.75))
                            .cornerRadius(20)
                            .padding(.bottom, 8)
                    }

                    // Bottom Apple Photos Toolbar
                    HStack(spacing: 32) {
                        if !active.isPrivateVault {
                            Button {
                                shareURLItem = PreviewableFileItem(url: active.url)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.title3)
                            }
                        }

                        Button {
                            indexer.toggleFavorite(active)
                        } label: {
                            Image(systemName: indexer.isFavorite(active) ? "heart.fill" : "heart")
                                .font(.title3)
                                .foregroundColor(indexer.isFavorite(active) ? .red : .primary)
                        }

                        Button {
                            isSlideshowPlaying.toggle()
                        } label: {
                            Image(systemName: isSlideshowPlaying ? "pause.circle.fill" : "play.rectangle.fill")
                                .font(.title3)
                                .foregroundColor(isSlideshowPlaying ? .green : .primary)
                        }

                        if !active.isPrivateVault {
                            Button {
                                exportSingleToApplePhotos(active)
                            } label: {
                                Image(systemName: "photo.badge.plus")
                                    .font(.title3)
                            }
                        }

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.title3)
                                .foregroundColor(.red)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial)
                    .cornerRadius(24)
                    .padding(.bottom, 16)
                }
            }
        }
        .onReceive(slideshowTimer) { _ in
            guard isSlideshowPlaying, items.count > 1 else { return }
            withAnimation {
                currentIndex = (currentIndex + 1) % items.count
            }
        }
        .sheet(item: $shareURLItem) { item in
            ActivityShareSheet(items: [item.url])
        }
        .fullScreenCover(item: $editingMediaItem) { target in
            PhotoQuickEditorView(mediaItem: target) {
                imageReloadToken = UUID()
            }
            .environmentObject(indexer)
        }
        .alert(isPresented: $showInfoAlert) {
            let active = currentItem
            let detail = """
            Tên tệp: \(active?.name ?? "")
            Album: \(active?.albumName ?? "")
            Chế độ: \((active?.isPrivateVault ?? true) ? "Riêng tư (Ẩn khỏi Ảnh & Tệp)" : "Công khai")
            Kích thước: \(StorageQuotaManager.formatBytes(active?.size ?? 0))
            Ngày sửa: \(active?.modifiedDate.formatted(date: .abbreviated, time: .standard) ?? "")
            """
            return Alert(
                title: Text("Thông tin tệp"),
                message: Text(detail),
                dismissButton: .default(Text("Đóng"))
            )
        }
        .confirmationDialog(
            "Xoá vĩnh viễn tệp này khỏi iPad?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Xoá tệp", role: .destructive) {
                if let target = currentItem {
                    let closingLast = (items.count <= 1)
                    if currentIndex >= items.count - 1 && currentIndex > 0 {
                        currentIndex -= 1
                    }
                    indexer.deleteItems([target])
                    if closingLast {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            Button("Huỷ", role: .cancel) {}
        }
    }

    private func exportSingleToApplePhotos(_ item: VaultMediaItem) {
        Task {
            do {
                _ = try await PhotoLibraryImporter.shared.importMedia(at: item.url, albumTitle: item.albumName)
                await MainActor.run {
                    showToast("Đã xuất bản sao sang ứng dụng Ảnh của Apple!")
                }
            } catch {
                await MainActor.run {
                    showToast("Lỗi xuất Ảnh: \(error.localizedDescription)")
                }
            }
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }
}
