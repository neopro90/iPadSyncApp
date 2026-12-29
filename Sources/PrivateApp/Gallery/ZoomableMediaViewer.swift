import SwiftUI
import UIKit
import AVKit
import AVFoundation
import ImageIO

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

// MARK: - iPadOS Modal Status Bar Hiding Helper (Hides Time, Date, Wi-Fi, Battery in Fullscreen)

struct StatusBarModalCaptureHelper: UIViewControllerRepresentable {
    let isHidden: Bool

    func makeUIViewController(context: Context) -> HelperViewController {
        let vc = HelperViewController()
        vc.isStatusBarHidden = isHidden
        vc.view.backgroundColor = .clear
        vc.view.isUserInteractionEnabled = false
        return vc
    }

    func updateUIViewController(_ uiViewController: HelperViewController, context: Context) {
        if uiViewController.isStatusBarHidden != isHidden {
            uiViewController.isStatusBarHidden = isHidden
            uiViewController.applyStatusBarCapture()
        }
    }

    final class HelperViewController: UIViewController {
        var isStatusBarHidden: Bool = false

        override var prefersStatusBarHidden: Bool {
            isStatusBarHidden
        }

        override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
            .fade
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyStatusBarCapture()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyStatusBarCapture()
        }

        func applyStatusBarCapture() {
            let performUpdate = { [weak self] in
                guard let self = self else { return }
                var topParent: UIViewController? = self
                while let p = topParent?.parent {
                    topParent = p
                }
                topParent?.modalPresentationCapturesStatusBarAppearance = true
                UIView.animate(withDuration: 0.2) {
                    self.setNeedsStatusBarAppearanceUpdate()
                    topParent?.setNeedsStatusBarAppearanceUpdate()
                }
            }
            performUpdate()
            DispatchQueue.main.async {
                performUpdate()
            }
        }
    }
}

// MARK: - Hardware-Accelerated Pinch-to-Zoom + Vertical Swipe Gestures

struct ZoomableImageScrollView: UIViewRepresentable {
    let mediaItem: VaultMediaItem
    let reloadToken: UUID
    let onSingleTap: () -> Void
    let onSwipeUpClose: () -> Void
    let onSwipeDownInfo: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSingleTap: onSingleTap,
            onSwipeUpClose: onSwipeUpClose,
            onSwipeDownInfo: onSwipeDownInfo
        )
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

        let verticalPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalPan(_:)))
        verticalPan.minimumNumberOfTouches = 1
        verticalPan.maximumNumberOfTouches = 1
        verticalPan.delegate = context.coordinator
        context.coordinator.verticalPan = verticalPan
        scrollView.addGestureRecognizer(verticalPan)

        context.coordinator.loadImage(item: mediaItem, tokenKey: "\(mediaItem.storageKey)_\(reloadToken.uuidString)")
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onSwipeUpClose = onSwipeUpClose
        context.coordinator.onSwipeDownInfo = onSwipeDownInfo
        let combinedKey = "\(mediaItem.storageKey)_\(reloadToken.uuidString)"
        if context.coordinator.loadedKey != combinedKey {
            scrollView.setZoomScale(1.0, animated: false)
            context.coordinator.imageView?.transform = .identity
            context.coordinator.imageView?.alpha = 1.0
            context.coordinator.loadImage(item: mediaItem, tokenKey: combinedKey)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        weak var imageView: UIImageView?
        weak var verticalPan: UIPanGestureRecognizer?
        var loadedKey: String?
        var onSingleTap: () -> Void
        var onSwipeUpClose: () -> Void
        var onSwipeDownInfo: () -> Void

        init(
            onSingleTap: @escaping () -> Void,
            onSwipeUpClose: @escaping () -> Void,
            onSwipeDownInfo: @escaping () -> Void
        ) {
            self.onSingleTap = onSingleTap
            self.onSwipeUpClose = onSwipeUpClose
            self.onSwipeDownInfo = onSwipeDownInfo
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

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === verticalPan,
                  let pan = verticalPan,
                  let scrollView = gestureRecognizer.view as? UIScrollView else {
                return true
            }
            // Only activate vertical swipe gestures when unzoomed, leaving zoomed panning & horizontal paging untouched
            guard scrollView.zoomScale <= 1.05 else { return false }
            let vel = pan.velocity(in: scrollView)
            return abs(vel.y) > abs(vel.x) * 1.35 && abs(vel.y) > 55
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

        @objc func handleVerticalPan(_ pan: UIPanGestureRecognizer) {
            guard let scrollView = pan.view as? UIScrollView,
                  let imgView = imageView else { return }
            let translation = pan.translation(in: scrollView)
            let velocity = pan.velocity(in: scrollView)
            let dy = translation.y

            switch pan.state {
            case .changed:
                if dy < 0 {
                    // Swipe UP -> interactive slide & fade towards closing
                    let progress = min(1.0, abs(dy) / 260.0)
                    let scale = 1.0 - (progress * 0.12)
                    imgView.transform = CGAffineTransform(translationX: translation.x * 0.2, y: dy * 0.72)
                        .scaledBy(x: scale, y: scale)
                    imgView.alpha = max(0.35, 1.0 - progress * 0.55)
                } else {
                    // Swipe DOWN -> gentle elastic pull towards opening Detailed Info Sheet
                    let damped = min(65.0, dy * 0.36)
                    imgView.transform = CGAffineTransform(translationX: 0, y: damped)
                    imgView.alpha = 1.0
                }

            case .ended, .cancelled:
                if pan.state == .ended && (dy < -70 || velocity.y < -650) && dy < 15 {
                    UIView.animate(withDuration: 0.16, animations: {
                        imgView.transform = CGAffineTransform(translationX: 0, y: -scrollView.bounds.height * 0.42)
                            .scaledBy(x: 0.85, y: 0.85)
                        imgView.alpha = 0.0
                    }, completion: { _ in
                        self.onSwipeUpClose()
                    })
                } else if pan.state == .ended && (dy > 65 || velocity.y > 650) && dy > -15 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0, options: []) {
                        imgView.transform = .identity
                        imgView.alpha = 1.0
                    }
                    self.onSwipeDownInfo()
                } else {
                    UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0, options: []) {
                        imgView.transform = .identity
                        imgView.alpha = 1.0
                    }
                }

            default:
                break
            }
        }
    }
}

// MARK: - Video Playback + Exact Frame Extraction on Long-Press

struct CapturedVideoFramePrompt: Identifiable {
    let id = UUID()
    let mediaItem: VaultMediaItem
    let decryptedPlayableURL: URL
    let time: CMTime
    let displayTimestamp: String
    let fileTimestamp: String
}

@MainActor
final class VideoPlaybackCoordinatorBridge: ObservableObject {
    private var playersByItemKey: [String: (player: AVPlayer, url: URL)] = [:]

    func register(player: AVPlayer, url: URL, for item: VaultMediaItem) {
        playersByItemKey[item.storageKey] = (player, url)
    }

    func unregister(for item: VaultMediaItem) {
        playersByItemKey[item.storageKey]?.player.pause()
        playersByItemKey.removeValue(forKey: item.storageKey)
    }

    func pauseAllExcept(itemKey: String?) {
        for (key, entry) in playersByItemKey where key != itemKey {
            entry.player.pause()
        }
    }

    func pauseAndCaptureFramePrompt(for item: VaultMediaItem) -> CapturedVideoFramePrompt? {
        guard let entry = playersByItemKey[item.storageKey] else { return nil }
        entry.player.pause()
        let rawTime = entry.player.currentTime()
        let secs = max(0, CMTimeGetSeconds(rawTime).isFinite ? CMTimeGetSeconds(rawTime) : 0)
        let wholeMins = Int(secs) / 60
        let wholeSecs = Int(secs) % 60
        let millis = Int(round((secs - floor(secs)) * 1000)) % 1000

        let displayStamp: String
        let fileStamp: String
        if wholeMins >= 60 {
            let hrs = wholeMins / 60
            let remMins = wholeMins % 60
            displayStamp = String(format: "%02d:%02d:%02d.%02d", hrs, remMins, wholeSecs, millis / 10)
            fileStamp = String(format: "%02d.%02d.%02d.%03d", hrs, remMins, wholeSecs, millis)
        } else {
            displayStamp = String(format: "%02d:%02d.%02d", wholeMins, wholeSecs, millis / 10)
            fileStamp = String(format: "%02d.%02d.%03d", wholeMins, wholeSecs, millis)
        }

        return CapturedVideoFramePrompt(
            mediaItem: item,
            decryptedPlayableURL: entry.url,
            time: CMTime(seconds: secs, preferredTimescale: 600),
            displayTimestamp: displayStamp,
            fileTimestamp: fileStamp
        )
    }
}

struct VaultVideoContainerView: View {
    let mediaItem: VaultMediaItem
    let bridge: VideoPlaybackCoordinatorBridge
    let onTapCenterToggleChrome: () -> Void
    let onLongPressExtractFrame: () -> Void
    let onSwipeUpClose: () -> Void
    let onSwipeDownInfo: () -> Void

    @State private var playableURL: URL? = nil
    @State private var tempDecryptedURL: URL? = nil

    var body: some View {
        Group {
            if let url = playableURL {
                FullScreenVideoPlayerRepresentable(
                    mediaItem: mediaItem,
                    videoURL: url,
                    bridge: bridge,
                    onTapCenterToggleChrome: onTapCenterToggleChrome,
                    onLongPressExtractFrame: onLongPressExtractFrame,
                    onSwipeUpClose: onSwipeUpClose,
                    onSwipeDownInfo: onSwipeDownInfo
                )
            } else {
                ZStack {
                    Color.black.opacity(0.001)
                    ProgressView("Đang giải mã video...")
                        .foregroundColor(.white)
                }
                .gesture(
                    DragGesture(minimumDistance: 40)
                        .onEnded { val in
                            let dx = val.translation.width
                            let dy = val.translation.height
                            guard abs(dy) > abs(dx) * 1.3 else { return }
                            if dy < -65 {
                                onSwipeUpClose()
                            } else if dy > 65 {
                                onSwipeDownInfo()
                            }
                        }
                )
            }
        }
        .onAppear {
            prepareVideo()
        }
        .onDisappear {
            bridge.unregister(for: mediaItem)
            if let temp = tempDecryptedURL {
                try? FileManager.default.removeItem(at: temp)
                tempDecryptedURL = nil
            }
        }
    }

    private func prepareVideo() {
        // Instant playback for both Public & Private encrypted videos via random-access AVAssetResourceLoaderDelegate
        playableURL = mediaItem.url
    }
}

struct FullScreenVideoPlayerRepresentable: UIViewControllerRepresentable {
    let mediaItem: VaultMediaItem
    let videoURL: URL
    let bridge: VideoPlaybackCoordinatorBridge
    let onTapCenterToggleChrome: () -> Void
    let onLongPressExtractFrame: () -> Void
    let onSwipeUpClose: () -> Void
    let onSwipeDownInfo: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onTapCenterToggleChrome: onTapCenterToggleChrome,
            onLongPressExtractFrame: onLongPressExtractFrame,
            onSwipeUpClose: onSwipeUpClose,
            onSwipeDownInfo: onSwipeDownInfo
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let asset = VaultEncryptedVideoResourceLoader.makeAsset(for: videoURL, preciseTiming: false)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 5.0
        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = true
        controller.player = player
        controller.showsPlaybackControls = true
        context.coordinator.currentURL = videoURL
        context.coordinator.playerController = controller
        bridge.register(player: player, url: videoURL, for: mediaItem)

        // Vertical swipe UP -> close video; Vertical swipe DOWN -> open Detailed Video Info Sheet
        let verticalPan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleVerticalPan(_:))
        )
        verticalPan.minimumNumberOfTouches = 1
        verticalPan.maximumNumberOfTouches = 1
        verticalPan.cancelsTouchesInView = true
        verticalPan.delegate = context.coordinator
        context.coordinator.verticalPanRecognizer = verticalPan
        controller.view.addGestureRecognizer(verticalPan)

        // Long-press anywhere on video canvas (above bottom scrubber bar) to freeze & extract exact frame
        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.42
        longPress.cancelsTouchesInView = false
        longPress.require(toFail: verticalPan)
        longPress.delegate = context.coordinator
        context.coordinator.longPressRecognizer = longPress
        controller.view.addGestureRecognizer(longPress)

        // Gentle center-tap observer so top header chrome stays in sync without blocking AVPlayer controls
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleCenterTap(_:))
        )
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.require(toFail: longPress)
        tap.require(toFail: verticalPan)
        tap.delegate = context.coordinator
        context.coordinator.tapRecognizer = tap
        controller.view.addGestureRecognizer(tap)

        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.onTapCenterToggleChrome = onTapCenterToggleChrome
        context.coordinator.onLongPressExtractFrame = onLongPressExtractFrame
        context.coordinator.onSwipeUpClose = onSwipeUpClose
        context.coordinator.onSwipeDownInfo = onSwipeDownInfo
        context.coordinator.playerController = uiViewController
        if context.coordinator.currentURL != videoURL {
            uiViewController.player?.pause()
            uiViewController.view.transform = .identity
            uiViewController.view.alpha = 1.0
            let asset = VaultEncryptedVideoResourceLoader.makeAsset(for: videoURL, preciseTiming: false)
            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = 5.0
            let newPlayer = AVPlayer(playerItem: playerItem)
            newPlayer.automaticallyWaitsToMinimizeStalling = true
            uiViewController.player = newPlayer
            context.coordinator.currentURL = videoURL
            bridge.register(player: newPlayer, url: videoURL, for: mediaItem)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var currentURL: URL?
        weak var playerController: AVPlayerViewController?
        var onTapCenterToggleChrome: () -> Void
        var onLongPressExtractFrame: () -> Void
        var onSwipeUpClose: () -> Void
        var onSwipeDownInfo: () -> Void
        weak var verticalPanRecognizer: UIPanGestureRecognizer?
        weak var longPressRecognizer: UILongPressGestureRecognizer?
        weak var tapRecognizer: UITapGestureRecognizer?

        init(
            onTapCenterToggleChrome: @escaping () -> Void,
            onLongPressExtractFrame: @escaping () -> Void,
            onSwipeUpClose: @escaping () -> Void,
            onSwipeDownInfo: @escaping () -> Void
        ) {
            self.onTapCenterToggleChrome = onTapCenterToggleChrome
            self.onLongPressExtractFrame = onLongPressExtractFrame
            self.onSwipeUpClose = onSwipeUpClose
            self.onSwipeDownInfo = onSwipeDownInfo
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === verticalPanRecognizer,
                  let pan = verticalPanRecognizer,
                  let hostView = pan.view else {
                return true
            }
            let vel = pan.velocity(in: hostView)
            // Strictly vertical swipe so horizontal paging between items & scrubber sliders remain untouched
            return abs(vel.y) > abs(vel.x) * 1.35 && abs(vel.y) > 55
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer === verticalPanRecognizer || otherGestureRecognizer === verticalPanRecognizer {
                return false
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let hostView = gestureRecognizer.view else { return true }
            let loc = touch.location(in: hostView)
            let h = hostView.bounds.height
            // Ignore touches in bottom 110pt (AVPlayerViewController timeline scrubber & transport controls)
            // and top 72pt (top chrome buttons) so scrubbing or pressing controls never misfires!
            if loc.y > (h - 110) || loc.y < 72 {
                return false
            }
            return true
        }

        @objc func handleVerticalPan(_ pan: UIPanGestureRecognizer) {
            guard let hostView = pan.view else { return }
            let translation = pan.translation(in: hostView.superview ?? hostView)
            let velocity = pan.velocity(in: hostView.superview ?? hostView)
            let dy = translation.y

            switch pan.state {
            case .changed:
                if dy < 0 {
                    let progress = min(1.0, abs(dy) / 260.0)
                    let scale = 1.0 - (progress * 0.12)
                    hostView.transform = CGAffineTransform(translationX: translation.x * 0.2, y: dy * 0.72)
                        .scaledBy(x: scale, y: scale)
                    hostView.alpha = max(0.35, 1.0 - progress * 0.55)
                } else {
                    let damped = min(65.0, dy * 0.36)
                    hostView.transform = CGAffineTransform(translationX: 0, y: damped)
                    hostView.alpha = 1.0
                }

            case .ended, .cancelled:
                if pan.state == .ended && (dy < -70 || velocity.y < -650) && dy < 15 {
                    playerController?.player?.pause()
                    UIView.animate(withDuration: 0.16, animations: {
                        hostView.transform = CGAffineTransform(translationX: 0, y: -hostView.bounds.height * 0.42)
                            .scaledBy(x: 0.85, y: 0.85)
                        hostView.alpha = 0.0
                    }, completion: { _ in
                        self.onSwipeUpClose()
                    })
                } else if pan.state == .ended && (dy > 65 || velocity.y > 650) && dy > -15 {
                    playerController?.player?.pause()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0, options: []) {
                        hostView.transform = .identity
                        hostView.alpha = 1.0
                    }
                    self.onSwipeDownInfo()
                } else {
                    UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0, options: []) {
                        hostView.transform = .identity
                        hostView.alpha = 1.0
                    }
                }

            default:
                break
            }
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            if recognizer.state == .began {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onLongPressExtractFrame()
            }
        }

        @objc func handleCenterTap(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended {
                onTapCenterToggleChrome()
            }
        }
    }
}

// MARK: - Full-Screen Apple Photos Pager + Slideshow + Frame Capture + Info Sheet

struct FullScreenMediaPagerView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @Environment(\.presentationMode) private var presentationMode

    let items: [VaultMediaItem]
    @State var currentIndex: Int

    @StateObject private var videoBridge = VideoPlaybackCoordinatorBridge()

    @State private var showChrome: Bool = true
    @State private var isSlideshowPlaying: Bool = false
    @State private var infoSheetItem: VaultMediaItem? = nil
    @State private var showDeleteConfirm: Bool = false
    @State private var editingMediaItem: VaultMediaItem? = nil
    @State private var imageReloadToken: UUID = UUID()
    @State private var shareURLItem: PreviewableFileItem? = nil
    @State private var toastMessage: String? = nil

    // Video frame extraction prompt state
    @State private var capturedFramePrompt: CapturedVideoFramePrompt? = nil
    @State private var showFrameCaptureDialog: Bool = false
    @State private var videoChromeAutoHideGeneration: Int = 0

    private let slideshowTimer = Timer.publish(every: 3.5, on: .main, in: .common).autoconnect()

    private var currentItem: VaultMediaItem? {
        guard !items.isEmpty, currentIndex >= 0, currentIndex < items.count else { return nil }
        return items[currentIndex]
    }

    var body: some View {
        ZStack {
            // Ensures iPadOS hides status bar (date, time, Wi-Fi, battery) whenever showChrome == false
            StatusBarModalCaptureHelper(isHidden: !showChrome)
                .frame(width: 0, height: 0)

            Color((showChrome && !(currentItem?.isVideo ?? false)) ? UIColor.systemBackground : UIColor.black)
                .ignoresSafeArea()

            if items.isEmpty {
                Text("Không còn ảnh trong danh sách.")
                    .foregroundColor(.secondary)
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, media in
                        Group {
                            if media.isVideo {
                                VaultVideoContainerView(
                                    mediaItem: media,
                                    bridge: videoBridge,
                                    onTapCenterToggleChrome: {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            showChrome.toggle()
                                        }
                                        if showChrome {
                                            scheduleVideoChromeAutoHide()
                                        }
                                    },
                                    onLongPressExtractFrame: {
                                        triggerVideoFrameMenu(for: media)
                                    },
                                    onSwipeUpClose: {
                                        isSlideshowPlaying = false
                                        videoBridge.pauseAllExcept(itemKey: nil)
                                        presentationMode.wrappedValue.dismiss()
                                    },
                                    onSwipeDownInfo: {
                                        isSlideshowPlaying = false
                                        infoSheetItem = media
                                    }
                                )
                                .ignoresSafeArea()
                            } else {
                                ZoomableImageScrollView(
                                    mediaItem: media,
                                    reloadToken: imageReloadToken,
                                    onSingleTap: {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            showChrome.toggle()
                                        }
                                    },
                                    onSwipeUpClose: {
                                        isSlideshowPlaying = false
                                        presentationMode.wrappedValue.dismiss()
                                    },
                                    onSwipeDownInfo: {
                                        isSlideshowPlaying = false
                                        infoSheetItem = media
                                    }
                                )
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
                    HStack(spacing: 10) {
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

                        if active.isVideo {
                            // Video quick actions live strictly in the Top Bar so the bottom video timeline scrubber is NEVER covered!
                            Button {
                                triggerVideoFrameMenu(for: active)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "camera.viewfinder")
                                    Text("Lưu frame")
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial)
                                .cornerRadius(18)
                            }

                            Button {
                                indexer.toggleFavorite(active)
                                scheduleVideoChromeAutoHide()
                            } label: {
                                Image(systemName: indexer.isFavorite(active) ? "heart.fill" : "heart")
                                    .font(.body)
                                    .foregroundColor(indexer.isFavorite(active) ? .red : .primary)
                                    .padding(10)
                                    .background(.ultraThinMaterial)
                                    .clipShape(Circle())
                            }

                            if !active.isPrivateVault {
                                Button {
                                    shareURLItem = PreviewableFileItem(url: active.url)
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.body)
                                        .padding(10)
                                        .background(.ultraThinMaterial)
                                        .clipShape(Circle())
                                }
                            }

                            Button {
                                infoSheetItem = active
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.body)
                                    .padding(10)
                                    .background(.ultraThinMaterial)
                                    .clipShape(Circle())
                            }

                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Image(systemName: "trash")
                                    .font(.body)
                                    .foregroundColor(.red)
                                    .padding(10)
                                    .background(.ultraThinMaterial)
                                    .clipShape(Circle())
                            }
                        } else {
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

                            Button {
                                infoSheetItem = active
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.title3)
                                    .padding(10)
                                    .background(.ultraThinMaterial)
                                    .clipShape(Circle())
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)

                    Spacer()

                    // Photo-only Bottom Apple Photos Toolbar (hidden on videos so AVPlayer scrubber is completely unobstructed!)
                    if !active.isVideo {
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
                .transition(.opacity)
            }

            if let toast = toastMessage {
                VStack {
                    if currentItem?.isVideo == true {
                        Text(toast)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.8))
                            .cornerRadius(20)
                            .padding(.top, showChrome ? 68 : 24)
                        Spacer()
                    } else {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.8))
                            .cornerRadius(20)
                            .padding(.bottom, showChrome ? 80 : 28)
                    }
                }
                .transition(.opacity)
            }
        }
        .statusBar(hidden: !showChrome)
        .onAppear {
            if currentItem?.isVideo == true {
                scheduleVideoChromeAutoHide()
            }
        }
        .onChange(of: currentIndex) { _ in
            videoBridge.pauseAllExcept(itemKey: currentItem?.storageKey)
            if currentItem?.isVideo == true {
                scheduleVideoChromeAutoHide()
            }
        }
        .onDisappear {
            videoBridge.pauseAllExcept(itemKey: nil)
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
        .sheet(item: $infoSheetItem) { target in
            AppleStyleMediaInfoSheetView(item: target)
        }
        .fullScreenCover(item: $editingMediaItem) { target in
            PhotoQuickEditorView(mediaItem: target) {
                imageReloadToken = UUID()
            }
            .environmentObject(indexer)
        }
        .alert(
            "Trích xuất khung hình (\(capturedFramePrompt?.displayTimestamp ?? "00:00"))",
            isPresented: $showFrameCaptureDialog
        ) {
            Button("Lưu ảnh vào thư mục gốc của video") {
                if let prompt = capturedFramePrompt {
                    extractAndSaveVideoFrame(prompt, alsoExportToApplePhotos: false)
                }
            }

            if let prompt = capturedFramePrompt, !prompt.mediaItem.isPrivateVault {
                Button("Lưu & chép vào \"Ảnh\" Apple") {
                    extractAndSaveVideoFrame(prompt, alsoExportToApplePhotos: true)
                }
            }

            Button("Huỷ", role: .cancel) {
                capturedFramePrompt = nil
            }
        } message: {
            Text("Ảnh khung hình sẽ được xuất ở độ phân giải gốc 1:1 và lưu ngay cùng thư mục chứa video này.")
        }
        .alert(
            "Xoá tệp này khỏi iPad?",
            isPresented: $showDeleteConfirm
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
        } message: {
            Text("Tệp \"\(currentItem?.name ?? "")\" sẽ bị xoá khỏi bộ nhớ iPad.")
        }
    }

    private func scheduleVideoChromeAutoHide() {
        videoChromeAutoHideGeneration += 1
        let expectedGen = videoChromeAutoHideGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            guard self.videoChromeAutoHideGeneration == expectedGen,
                  self.currentItem?.isVideo == true,
                  !self.showFrameCaptureDialog,
                  self.infoSheetItem == nil else {
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                self.showChrome = false
            }
        }
    }

    private func triggerVideoFrameMenu(for videoItem: VaultMediaItem) {
        guard let prompt = videoBridge.pauseAndCaptureFramePrompt(for: videoItem) else {
            showToast("Video đang khởi tạo, vui lòng thử lại sau giây lát.")
            return
        }
        capturedFramePrompt = prompt
        showFrameCaptureDialog = true
    }

    private func extractAndSaveVideoFrame(_ prompt: CapturedVideoFramePrompt, alsoExportToApplePhotos: Bool) {
        Task.detached(priority: .userInitiated) {
            let asset = VaultEncryptedVideoResourceLoader.makeAsset(
                for: prompt.decryptedPlayableURL,
                preciseTiming: true
            )
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = .zero // Full native 1:1 resolution of the video
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero

            let extractedCG: CGImage?
            if let exact = try? generator.copyCGImage(at: prompt.time, actualTime: nil) {
                extractedCG = exact
            } else {
                generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
                extractedCG = try? generator.copyCGImage(at: prompt.time, actualTime: nil)
            }

            guard let cgImg = extractedCG else {
                await MainActor.run {
                    self.showToast("Không trích xuất được khung hình tại vị trí này.")
                }
                return
            }

            let uiImage = UIImage(cgImage: cgImg)
            guard let jpegData = uiImage.jpegData(compressionQuality: 0.95) else {
                await MainActor.run {
                    self.showToast("Không mã hoá được dữ liệu ảnh JPEG.")
                }
                return
            }

            let parentDir = prompt.mediaItem.url.deletingLastPathComponent()
            let videoFileName = prompt.mediaItem.url.lastPathComponent
            var outName = "\(videoFileName)_snapshot_\(prompt.fileTimestamp).jpg"
            var destURL = parentDir.appendingPathComponent(outName)
            var counter = 1
            while FileManager.default.fileExists(atPath: destURL.path) {
                outName = "\(videoFileName)_snapshot_\(prompt.fileTimestamp)_\(counter).jpg"
                destURL = parentDir.appendingPathComponent(outName)
                counter += 1
            }

            do {
                if prompt.mediaItem.isPrivateVault {
                    try VaultCryptoService.shared.writeEncryptedData(jpegData, to: destURL)
                } else {
                    try jpegData.write(to: destURL, options: .atomic)
                    if alsoExportToApplePhotos {
                        _ = try? await PhotoLibraryImporter.shared.importMedia(
                            at: destURL,
                            albumTitle: prompt.mediaItem.albumName
                        )
                    }
                }

                await MainActor.run {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    StorageQuotaManager.shared.refresh()
                    self.indexer.reloadLibrary()
                    self.capturedFramePrompt = nil
                    self.showToast("Đã lưu ảnh: \(outName)")
                }
            } catch {
                await MainActor.run {
                    self.showToast("Lỗi lưu khung hình: \(error.localizedDescription)")
                }
            }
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
        withAnimation(.easeInOut(duration: 0.18)) {
            toastMessage = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            if toastMessage == text {
                withAnimation(.easeInOut(duration: 0.18)) {
                    toastMessage = nil
                }
            }
        }
    }
}

// MARK: - Apple Photos-Style Detailed Media Metadata Sheet (Opened via Swipe Down or Info Button)

struct DetailedMediaSpecs: Sendable {
    var formatBadge: String = ""
    var dimensionsText: String = "Đang đọc..."
    var megapixelsOrFpsText: String = ""
    var cameraTitle: String = ""
    var lensSubtitle: String = ""
    var exifStripItems: [String] = []
    var colorOrCodecText: String = ""
    var captureDateText: String = ""
    var relativeFolderText: String = ""
}

struct AppleStyleMediaInfoSheetView: View {
    let item: VaultMediaItem
    @Environment(\.presentationMode) private var presentationMode

    @State private var thumb: UIImage? = nil
    @State private var specs = DetailedMediaSpecs()

    var body: some View {
        NavigationView {
            List {
                // Header Summary Card
                Section {
                    HStack(spacing: 14) {
                        if let img = thumb {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 66, height: 66)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(UIColor.secondarySystemFill))
                                .frame(width: 66, height: 66)
                                .overlay(
                                    Image(systemName: item.isVideo ? "film" : "photo")
                                        .foregroundColor(.secondary)
                                )
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text( specs.captureDateText.isEmpty
                                ? item.modifiedDate.formatted(date: .long, time: .shortened)
                                : specs.captureDateText
                            )
                            .font(.subheadline.weight(.semibold))

                            Text(item.name)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)

                            HStack(spacing: 6) {
                                if !specs.formatBadge.isEmpty {
                                    Text(specs.formatBadge)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color(UIColor.tertiarySystemFill))
                                        .cornerRadius(4)
                                }

                                Text(item.isPrivateVault ? "Riêng tư • AES-256" : "Thư viện Công khai")
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((item.isPrivateVault ? Color.purple : Color.blue).opacity(0.15))
                                    .foregroundColor(item.isPrivateVault ? .purple : .blue)
                                    .cornerRadius(4)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Apple Photos Camera / Resolution Inspector Card
                Section(header: Text(item.isVideo ? "Thông số Video & Codec" : "Thông số Hình ảnh & Máy ảnh")) {
                    if !specs.cameraTitle.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(specs.cameraTitle, systemImage: "camera.fill")
                                .font(.subheadline.weight(.semibold))
                            if !specs.lensSubtitle.isEmpty {
                                Text(specs.lensSubtitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    HStack {
                        Text("Độ phân giải")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(specs.dimensionsText)
                            .fontWeight(.medium)
                    }

                    if !specs.megapixelsOrFpsText.isEmpty {
                        HStack {
                            Text(item.isVideo ? "Tốc độ khung & Thời lượng" : "Điểm ảnh (Megapixels)")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(specs.megapixelsOrFpsText)
                                .fontWeight(.medium)
                        }
                    }

                    if !specs.colorOrCodecText.isEmpty {
                        HStack {
                            Text(item.isVideo ? "Định dạng nén (Codec)" : "Hệ màu")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(specs.colorOrCodecText)
                                .fontWeight(.medium)
                        }
                    }

                    HStack {
                        Text("Dung lượng tệp")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(StorageQuotaManager.formatBytes(item.size))
                            .fontWeight(.medium)
                    }

                    if !specs.exifStripItems.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(specs.exifStripItems, id: \.self) { pill in
                                    Text(pill)
                                        .font(.caption.monospacedDigit().weight(.medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color(UIColor.secondarySystemFill))
                                        .cornerRadius(8)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                // Storage & Album Details
                Section(header: Text("Vị trí lưu trữ")) {
                    HStack {
                        Text("Album")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(item.albumName)
                            .fontWeight(.medium)
                    }

                    if !specs.relativeFolderText.isEmpty {
                        HStack {
                            Text("Thư mục chứa")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(specs.relativeFolderText)
                                .font(.caption)
                                .multilineTextAlignment(.trailing)
                        }
                    }

                    HStack {
                        Text("Cập nhật lần cuối")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(item.modifiedDate.formatted(date: .abbreviated, time: .standard))
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle("Thông tin chi tiết")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .task {
                thumb = await VaultThumbnailCache.shared.thumbnail(for: item)
                specs = await Self.extractDetailedSpecs(for: item)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    nonisolated private static func extractDetailedSpecs(for item: VaultMediaItem) async -> DetailedMediaSpecs {
        var out = DetailedMediaSpecs()
        let ext = item.url.pathExtension.uppercased()
        out.formatBadge = ext.isEmpty ? (item.isVideo ? "VIDEO" : "IMAGE") : ext

        let root = (item.isPrivateVault
            ? VaultStorageConfig.privateVaultFoldersRootURL()
            : VaultStorageConfig.publicDocumentsRootURL())
            .resolvingSymlinksInPath().standardizedFileURL.path
        let parentPath = item.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        if parentPath.hasPrefix(root) {
            let rel = String(parentPath.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
            out.relativeFolderText = rel.isEmpty ? item.albumName : rel
        } else {
            out.relativeFolderText = item.albumName
        }

        if item.isVideo {
            var tempToClean: URL? = nil
            let playableURL: URL
            if item.isPrivateVault && VaultCryptoService.shared.isEncryptedFile(at: item.url) {
                guard let dec = try? VaultCryptoService.shared.decryptToEphemeralTempFile(from: item.url) else {
                    out.dimensionsText = "Video mã hoá"
                    return out
                }
                playableURL = dec
                tempToClean = (dec != item.url) ? dec : nil
            } else {
                playableURL = item.url
            }
            defer {
                if let temp = tempToClean {
                    try? FileManager.default.removeItem(at: temp)
                }
            }

            let asset = AVURLAsset(url: playableURL)
            let durSecs = CMTimeGetSeconds(asset.duration)
            var durString = ""
            if durSecs.isFinite && durSecs > 0 {
                let total = Int(round(durSecs))
                durString = total >= 3600
                    ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
                    : String(format: "%02d:%02d", total / 60, total % 60)
            }

            if let vTrack = asset.tracks(withMediaType: .video).first {
                let transformed = vTrack.naturalSize.applying(vTrack.preferredTransform)
                let w = Int(round(abs(transformed.width)))
                let h = Int(round(abs(transformed.height)))
                out.dimensionsText = "\(w) × \(h)"

                let fps = vTrack.nominalFrameRate
                if fps > 0 {
                    let fpsStr = String(format: fps == floor(fps) ? "%.0f fps" : "%.2f fps", fps)
                    out.megapixelsOrFpsText = durString.isEmpty ? fpsStr : "\(fpsStr) • \(durString)"
                } else {
                    out.megapixelsOrFpsText = durString
                }

                if let desc = vTrack.formatDescriptions.first {
                    let fmtDesc = desc as! CMFormatDescription
                    let subType = CMFormatDescriptionGetMediaSubType(fmtDesc)
                    out.colorOrCodecText = fourCCToCodecName(subType)
                }
            } else {
                out.dimensionsText = "Không xác định"
                out.megapixelsOrFpsText = durString
            }
            return out
        } else {
            let imageSource: CGImageSource?
            if item.isPrivateVault {
                guard let plainData = try? VaultCryptoService.shared.decryptFileToMemory(at: item.url) else {
                    out.dimensionsText = "Không đọc được"
                    return out
                }
                imageSource = CGImageSourceCreateWithData(plainData as CFData, nil)
            } else {
                imageSource = CGImageSourceCreateWithURL(item.url as CFURL, nil)
            }

            guard let src = imageSource,
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
                out.dimensionsText = "Không xác định"
                return out
            }

            if let uti = CGImageSourceGetType(src) as String? {
                if uti.lowercased().contains("webp") { out.formatBadge = "WEBP" }
                else if uti.lowercased().contains("heic") || uti.lowercased().contains("heif") { out.formatBadge = "HEIC" }
                else if uti.lowercased().contains("png") { out.formatBadge = "PNG" }
                else if uti.lowercased().contains("jpeg") { out.formatBadge = "JPEG" }
            }

            let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if pw > 0 && ph > 0 {
                out.dimensionsText = "\(pw) × \(ph)"
                let mp = (Double(pw) * Double(ph)) / 1_000_000.0
                out.megapixelsOrFpsText = mp >= 0.1 ? String(format: "%.1f MP", mp) : String(format: "%.2f MP", mp)
            } else {
                out.dimensionsText = "Không xác định"
            }

            var colorParts: [String] = []
            if let model = props[kCGImagePropertyColorModel] as? String {
                colorParts.append(model)
            }
            if let profile = props[kCGImagePropertyProfileName] as? String {
                colorParts.append("(\(profile))")
            }
            if let depth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue {
                colorParts.append("\(depth)-bit")
            }
            out.colorOrCodecText = colorParts.joined(separator: " ")

            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !make.isEmpty && !model.isEmpty {
                    out.cameraTitle = model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)"
                } else if !model.isEmpty {
                    out.cameraTitle = model
                } else if !make.isEmpty {
                    out.cameraTitle = make
                }
            }

            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                if let lens = exif[kCGImagePropertyExifLensModel] as? String {
                    out.lensSubtitle = lens
                }
                if let origDate = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                    out.captureDateText = formatExifDate(origDate)
                }

                var pills: [String] = []
                if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let iso = isoArr.first {
                    pills.append("ISO \(iso.intValue)")
                }
                if let fl = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue, fl > 0 {
                    pills.append(String(format: fl == floor(fl) ? "%.0f mm" : "%.1f mm", fl))
                }
                if let fNum = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue, fNum > 0 {
                    pills.append(String(format: "ƒ/%.1f", fNum))
                }
                if let exp = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue, exp > 0 {
                    if exp >= 1.0 {
                        pills.append(String(format: "%.1fs", exp))
                    } else {
                        let denom = Int(round(1.0 / exp))
                        pills.append("1/\(max(1, denom))s")
                    }
                }
                out.exifStripItems = pills
            }

            return out
        }
    }

    nonisolated private static func fourCCToCodecName(_ code: FourCharCode) -> String {
        let b1 = Character(UnicodeScalar(UInt8((code >> 24) & 0xFF)))
        let b2 = Character(UnicodeScalar(UInt8((code >> 16) & 0xFF)))
        let b3 = Character(UnicodeScalar(UInt8((code >> 8) & 0xFF)))
        let b4 = Character(UnicodeScalar(UInt8(code & 0xFF)))
        let raw = String([b1, b2, b3, b4]).trimmingCharacters(in: .whitespaces)
        switch raw.lowercased() {
        case "avc1", "h264": return "H.264 (AVC)"
        case "hvc1", "hev1": return "HEVC (H.265)"
        case "mp4v": return "MPEG-4"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        default: return raw.uppercased()
        }
    }

    nonisolated private static func formatExifDate(_ raw: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = parser.date(from: raw) else { return raw }
        return date.formatted(date: .long, time: .shortened)
    }
}
