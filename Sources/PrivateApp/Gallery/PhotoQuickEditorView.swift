import SwiftUI
import UIKit
import AVFoundation

enum CropAspectPreset: String, CaseIterable, Identifiable {
    case free = "Tự do"
    case square = "1:1"
    case fourThree = "4:3"
    case threeFour = "3:4"
    case sixteenNine = "16:9"
    case nineSixteen = "9:16"

    var id: String { rawValue }

    var ratioWidthOverHeight: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1.0
        case .fourThree: return 4.0 / 3.0
        case .threeFour: return 3.0 / 4.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}

struct PhotoQuickEditorView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @Environment(\.presentationMode) private var presentationMode

    let mediaItem: VaultMediaItem
    let onSaved: () -> Void

    @State private var originalImage: UIImage? = nil
    @State private var workingImage: UIImage? = nil
    /// Normalized crop rect in [0...1] coordinates of `workingImage`
    @State private var cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var selectedPreset: CropAspectPreset = .free
    @State private var isSaving: Bool = false
    @State private var showSaveOptions: Bool = false
    @State private var errorMessage: String? = nil

    // Gesture tracking baselines
    @State private var dragBaseRect: CGRect? = nil

    @State private var hasEdits: Bool = false

    private var isModifiedFromOriginal: Bool {
        hasEdits ||
        abs(cropRect.minX) > 0.002 ||
        abs(cropRect.minY) > 0.002 ||
        abs(cropRect.width - 1.0) > 0.002 ||
        abs(cropRect.height - 1.0) > 0.002
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                // Apple Photos-style Dark Studio Header Bar (no UINavigationBar popover clipping!)
                HStack(spacing: 14) {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Text("Huỷ")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(white: 0.2))
                            .clipShape(Capsule())
                    }

                    Spacer()

                    if isModifiedFromOriginal {
                        Button {
                            workingImage = originalImage
                            selectedPreset = .free
                            cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                            hasEdits = false
                        } label: {
                            Text("ĐẶT LẠI")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.yellow)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                        }
                    } else {
                        Text("Chỉnh sửa")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white.opacity(0.85))
                    }

                    Spacer()

                    Button {
                        showSaveOptions = true
                    } label: {
                        if isSaving {
                            ProgressView()
                                .tint(.black)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(Color.yellow)
                                .clipShape(Capsule())
                        } else {
                            Text("Xong")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(workingImage == nil ? Color.gray : Color.yellow)
                                .clipShape(Capsule())
                        }
                    }
                    .disabled(workingImage == nil || isSaving)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color(white: 0.07))

                if let img = workingImage {
                    VStack(spacing: 0) {
                        // Interactive Crop Canvas
                        GeometryReader { geo in
                            let canvasRect = CGRect(origin: .zero, size: geo.size).insetBy(dx: 20, dy: 20)
                            let fittedRect = AVMakeRect(aspectRatio: img.size, insideRect: canvasRect)

                            ZStack {
                                Image(uiImage: img)
                                    .resizable()
                                    .frame(width: fittedRect.width, height: fittedRect.height)
                                    .position(x: fittedRect.midX, y: fittedRect.midY)

                                cropOverlay(in: fittedRect)
                            }
                        }

                        // Aspect Ratio Bar
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(CropAspectPreset.allCases) { preset in
                                    Button {
                                        selectedPreset = preset
                                        applyAspectPreset(preset, imageSize: img.size)
                                    } label: {
                                        Text(preset.rawValue)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(selectedPreset == preset ? Color.yellow : Color.white.opacity(0.15))
                                            .foregroundColor(selectedPreset == preset ? .black : .white)
                                            .cornerRadius(14)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }

                        // Bottom Rotate & Flip Controls
                        HStack(spacing: 26) {
                            editorToolButton(title: "Xoay trái", icon: "rotate.left") {
                                hasEdits = true
                                transformWorkingImage { Self.rotate90($0, clockwise: false) }
                            }

                            editorToolButton(title: "Xoay phải", icon: "rotate.right") {
                                hasEdits = true
                                transformWorkingImage { Self.rotate90($0, clockwise: true) }
                            }

                            editorToolButton(title: "Lật ngang", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                                hasEdits = true
                                transformWorkingImage { Self.flip($0, horizontal: true) }
                            }

                            editorToolButton(title: "Lật dọc", icon: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                                hasEdits = true
                                transformWorkingImage { Self.flip($0, horizontal: false) }
                            }

                            editorToolButton(title: "Đặt lại", icon: "arrow.counterclockwise") {
                                workingImage = originalImage
                                selectedPreset = .free
                                cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                                hasEdits = false
                            }
                        }
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                        .background(Color(white: 0.11))
                    }
                } else if let err = errorMessage {
                    Spacer()
                    Text(err)
                        .foregroundColor(.red)
                        .padding()
                    Spacer()
                } else {
                    Spacer()
                    ProgressView()
                        .tint(.white)
                    Spacer()
                }
            }
        }
        .statusBar(hidden: true)
        .onAppear(perform: loadSourceImage)
        .alert("Lưu ảnh đã chỉnh sửa", isPresented: $showSaveOptions) {
            Button("Lưu đè lên ảnh hiện tại") {
                commitSave(asNewCopy: false)
            }
            Button("Lưu thành bản sao mới") {
                commitSave(asNewCopy: true)
            }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Chọn lưu thay thế trực tiếp lên ảnh hiện tại hoặc tạo một bản sao mới trong cùng thư mục.")
        }
    }

    private func editorToolButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.caption2)
            }
            .foregroundColor(.white)
        }
    }

    // MARK: - Interactive Crop Box & Handles

    private func cropOverlay(in imageFrame: CGRect) -> some View {
        let box = CGRect(
            x: imageFrame.minX + cropRect.minX * imageFrame.width,
            y: imageFrame.minY + cropRect.minY * imageFrame.height,
            width: cropRect.width * imageFrame.width,
            height: cropRect.height * imageFrame.height
        )

        return ZStack {
            // Dimmed outside region
            Path { path in
                path.addRect(imageFrame)
                path.addRect(box)
            }
            .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // Interior drag to pan crop box + rule-of-thirds grid
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: max(24, box.width - 36), height: max(24, box.height - 36))
                .position(x: box.midX, y: box.midY)
                .gesture(
                    DragGesture()
                        .onChanged { val in
                            let base = dragBaseRect ?? cropRect
                            if dragBaseRect == nil { dragBaseRect = cropRect }
                            let dx = val.translation.width / max(1, imageFrame.width)
                            let dy = val.translation.height / max(1, imageFrame.height)
                            let nx = min(max(0, base.minX + dx), 1.0 - base.width)
                            let ny = min(max(0, base.minY + dy), 1.0 - base.height)
                            cropRect = CGRect(x: nx, y: ny, width: base.width, height: base.height)
                        }
                        .onEnded { _ in dragBaseRect = nil }
                )

            // Border & Grid Lines
            ZStack {
                Rectangle()
                    .stroke(Color.yellow, lineWidth: 2)

                // Thirds vertical & horizontal lines
                Path { p in
                    let w = box.width
                    let h = box.height
                    p.move(to: CGPoint(x: w / 3, y: 0)); p.addLine(to: CGPoint(x: w / 3, y: h))
                    p.move(to: CGPoint(x: 2 * w / 3, y: 0)); p.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                    p.move(to: CGPoint(x: 0, y: h / 3)); p.addLine(to: CGPoint(x: w, y: h / 3))
                    p.move(to: CGPoint(x: 0, y: 2 * h / 3)); p.addLine(to: CGPoint(x: w, y: 2 * h / 3))
                }
                .stroke(Color.white.opacity(0.38), lineWidth: 0.8)
            }
            .frame(width: box.width, height: box.height)
            .position(x: box.midX, y: box.midY)
            .allowsHitTesting(false)

            // 4 Corner Resize Handles
            cornerHandle(at: CGPoint(x: box.minX, y: box.minY), imageFrame: imageFrame, isLeft: true, isTop: true)
            cornerHandle(at: CGPoint(x: box.maxX, y: box.minY), imageFrame: imageFrame, isLeft: false, isTop: true)
            cornerHandle(at: CGPoint(x: box.minX, y: box.maxY), imageFrame: imageFrame, isLeft: true, isTop: false)
            cornerHandle(at: CGPoint(x: box.maxX, y: box.maxY), imageFrame: imageFrame, isLeft: false, isTop: false)
        }
    }

    private func cornerHandle(at point: CGPoint, imageFrame: CGRect, isLeft: Bool, isTop: Bool) -> some View {
        Circle()
            .fill(Color.yellow)
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture()
                    .onChanged { val in
                        let base = dragBaseRect ?? cropRect
                        if dragBaseRect == nil { dragBaseRect = cropRect }
                        let dx = val.translation.width / max(1, imageFrame.width)
                        let dy = val.translation.height / max(1, imageFrame.height)
                        let minFrac: CGFloat = 0.12

                        var minX = base.minX
                        var maxX = base.maxX
                        var minY = base.minY
                        var maxY = base.maxY

                        if isLeft {
                            minX = min(max(0, base.minX + dx), maxX - minFrac)
                        } else {
                            maxX = max(min(1, base.maxX + dx), minX + minFrac)
                        }

                        if isTop {
                            minY = min(max(0, base.minY + dy), maxY - minFrac)
                        } else {
                            maxY = max(min(1, base.maxY + dy), minY + minFrac)
                        }

                        var updated = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

                        if let ratio = selectedPreset.ratioWidthOverHeight,
                           let img = workingImage, img.size.height > 0, img.size.width > 0 {
                            // Normalized height for desired visual ratio: (w * imgW) / (h * imgH) = ratio => h = w * imgW / (ratio * imgH)
                            let normRatioFactor = img.size.width / (ratio * img.size.height)
                            var targetH = updated.width * normRatioFactor
                            var targetW = updated.width
                            if targetH > 1.0 {
                                targetH = 1.0
                                targetW = targetH / normRatioFactor
                            }
                            let anchorX = isLeft ? maxX - targetW : minX
                            let anchorY = isTop ? maxY - targetH : minY
                            if anchorX >= 0 && (anchorX + targetW) <= 1.0 && anchorY >= 0 && (anchorY + targetH) <= 1.0 && targetW >= minFrac && targetH >= minFrac {
                                updated = CGRect(x: anchorX, y: anchorY, width: targetW, height: targetH)
                            } else {
                                return
                            }
                        }

                        cropRect = updated
                    }
                    .onEnded { _ in dragBaseRect = nil }
            )
    }

    private func applyAspectPreset(_ preset: CropAspectPreset, imageSize: CGSize) {
        guard let ratio = preset.ratioWidthOverHeight, imageSize.width > 0, imageSize.height > 0 else {
            return
        }
        let imgRatio = imageSize.width / imageSize.height
        var normW: CGFloat = 1.0
        var normH: CGFloat = 1.0
        if ratio > imgRatio {
            normW = 1.0
            normH = imgRatio / ratio
        } else {
            normH = 1.0
            normW = ratio / imgRatio
        }
        cropRect = CGRect(
            x: (1.0 - normW) / 2.0,
            y: (1.0 - normH) / 2.0,
            width: normW,
            height: normH
        )
    }

    // MARK: - Loading, Transforming & Encrypted Saving

    private func loadSourceImage() {
        let item = mediaItem
        Task.detached(priority: .userInitiated) {
            let loaded: UIImage?
            if item.isPrivateVault {
                if let plain = try? VaultCryptoService.shared.decryptFileToMemory(at: item.url) {
                    loaded = UIImage(data: plain)
                } else {
                    loaded = nil
                }
            } else {
                loaded = UIImage(contentsOfFile: item.url.path)
            }

            let normalized = loaded.map { Self.normalizeOrientation($0) }
            await MainActor.run {
                if let normalized = normalized {
                    self.originalImage = normalized
                    self.workingImage = normalized
                } else {
                    self.errorMessage = "Không đọc được dữ liệu ảnh để chỉnh sửa."
                }
            }
        }
    }

    private func transformWorkingImage(_ block: (UIImage) -> UIImage) {
        guard let current = workingImage else { return }
        let next = block(current)
        workingImage = next
        if selectedPreset == .free {
            cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        } else {
            applyAspectPreset(selectedPreset, imageSize: next.size)
        }
    }

    private func commitSave(asNewCopy: Bool) {
        guard let current = workingImage else { return }
        isSaving = true
        let rect = cropRect
        let item = mediaItem

        Task.detached(priority: .userInitiated) {
            let finalImg = Self.cropImage(current, normalizedRect: rect)
            let ext = item.url.pathExtension.lowercased()
            let encoded: Data?
            if ext == "png" {
                encoded = finalImg.pngData()
            } else {
                encoded = finalImg.jpegData(compressionQuality: 0.93)
            }

            guard let data = encoded else {
                await MainActor.run {
                    self.isSaving = false
                    self.errorMessage = "Không xuất được dữ liệu ảnh sau chỉnh sửa."
                }
                return
            }

            let targetURL: URL
            if asNewCopy {
                let dir = item.url.deletingLastPathComponent()
                let stem = item.url.deletingPathExtension().lastPathComponent
                let outExt = (ext == "png") ? "png" : "jpg"
                let stamp = Int(Date().timeIntervalSince1970)
                targetURL = dir.appendingPathComponent("\(stem)_edit_\(stamp).\(outExt)")
            } else {
                targetURL = item.url
            }

            do {
                if item.isPrivateVault {
                    try VaultCryptoService.shared.writeEncryptedData(data, to: targetURL)
                } else {
                    try data.write(to: targetURL, options: .atomic)
                }
                await VaultThumbnailCache.shared.invalidateThumbnail(for: item)

                await MainActor.run {
                    self.isSaving = false
                    self.indexer.reloadLibrary()
                    self.onSaved()
                    self.presentationMode.wrappedValue.dismiss()
                }
            } catch {
                await MainActor.run {
                    self.isSaving = false
                    self.errorMessage = "Lỗi lưu ảnh: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Pixel-Accurate CoreGraphics Operations

    nonisolated static func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up, image.cgImage != nil {
            return image
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }

    nonisolated static func cropImage(_ image: UIImage, normalizedRect: CGRect) -> UIImage {
        let fullNorm = CGRect(x: 0, y: 0, width: 1, height: 1)
        if abs(normalizedRect.minX - fullNorm.minX) < 0.002 &&
           abs(normalizedRect.minY - fullNorm.minY) < 0.002 &&
           abs(normalizedRect.width - fullNorm.width) < 0.002 &&
           abs(normalizedRect.height - fullNorm.height) < 0.002 {
            return image
        }
        guard let cg = image.cgImage else { return image }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let pixelRect = CGRect(
            x: round(normalizedRect.minX * w),
            y: round(normalizedRect.minY * h),
            width: max(1, round(normalizedRect.width * w)),
            height: max(1, round(normalizedRect.height * h))
        ).intersection(CGRect(x: 0, y: 0, width: w, height: h))

        guard !pixelRect.isEmpty, let croppedCG = cg.cropping(to: pixelRect) else {
            return image
        }
        return UIImage(cgImage: croppedCG, scale: 1.0, orientation: .up)
    }

    nonisolated static func rotate90(_ image: UIImage, clockwise: Bool) -> UIImage {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let newSize = CGSize(width: h, height: w)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { ctx in
            let cgCtx = ctx.cgContext
            cgCtx.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            cgCtx.rotate(by: clockwise ? (.pi / 2) : (-.pi / 2))
            image.draw(in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        }
    }

    nonisolated static func flip(_ image: UIImage, horizontal: Bool) -> UIImage {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let size = CGSize(width: w, height: h)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cgCtx = ctx.cgContext
            if horizontal {
                cgCtx.translateBy(x: w, y: 0)
                cgCtx.scaleBy(x: -1, y: 1)
            } else {
                cgCtx.translateBy(x: 0, y: h)
                cgCtx.scaleBy(x: 1, y: -1)
            }
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
