import SwiftUI
import UIKit

enum GalleryVaultTab: String, Hashable {
    case publicTab
    case privateTab
}

enum PhotosPrimarySection: String, CaseIterable, Identifiable {
    case library = "Thư viện"
    case albums = "Album"
    case favorites = "Yêu thích"

    var id: String { rawValue }
}

struct FullScreenViewerPayload: Identifiable {
    let id = UUID()
    let items: [VaultMediaItem]
    let startIndex: Int
}

struct ApplePhotosMainView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var lockManager: PasscodeLockManager

    @State private var activeVaultTab: GalleryVaultTab = .publicTab
    @State private var showSyncSettingsModal: Bool = false

    // Triple-tap emergency panic wipe trackers (3 taps within 0.85s window)
    @State private var publicTabTapTimes: [Date] = []
    @State private var privateTabTapTimes: [Date] = []

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch activeVaultTab {
                case .publicTab:
                    SingleVaultGalleryPaneView(
                        isPrivateVaultPane: false,
                        onOpenSettings: { showSyncSettingsModal = true }
                    )

                case .privateTab:
                    if lockManager.isPrivatePasscodeSet && lockManager.isPrivateLibraryUnlocked {
                        SingleVaultGalleryPaneView(
                            isPrivateVaultPane: true,
                            onOpenSettings: { showSyncSettingsModal = true }
                        )
                    } else {
                        // STRICT SECURITY: No gear/settings button on locked or unconfigured Passcode screen!
                        PasscodeGateView(tier: .privateLibrary)
                            .environmentObject(lockManager)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Custom iPadOS Frosted-Glass Bottom Tab Bar with Configurable Multi-Tap Emergency Trigger
            Divider()
            HStack(spacing: 0) {
                bottomTabButton(
                    title: "Thư viện",
                    systemIcon: "photo.on.rectangle",
                    isSelected: activeVaultTab == .publicTab,
                    activeColor: .accentColor
                ) {
                    handleTabPress(target: .publicTab)
                }

                bottomTabButton(
                    title: "Riêng tư",
                    systemIcon: "lock.shield.fill",
                    isSelected: activeVaultTab == .privateTab,
                    activeColor: .purple
                ) {
                    handleTabPress(target: .privateTab)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
        }
        .onChange(of: lockManager.factoryResetGeneration) { _ in
            showSyncSettingsModal = false
            activeVaultTab = .publicTab
        }
        .sheet(isPresented: $showSyncSettingsModal) {
            SyncAndSettingsConsoleView()
                .environmentObject(syncStore)
                .environmentObject(indexer)
                .environmentObject(lockManager)
                .environmentObject(StorageQuotaManager.shared)
                .environmentObject(GoogleOAuthService.shared)
        }
    }

    private func bottomTabButton(
        title: String,
        systemIcon: String,
        isSelected: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemIcon)
                    .font(.system(size: 20, weight: isSelected ? .semibold : .regular))
                Text(title)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
            }
            .foregroundColor(isSelected ? activeColor : .secondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func handleTabPress(target: GalleryVaultTab) {
        let now = Date()
        let windowSeconds: TimeInterval = 1.15
        let requiredTaps = min(5, max(2, lockManager.tabEmergencyTapLimit))

        switch target {
        case .publicTab:
            if activeVaultTab != .publicTab {
                activeVaultTab = .publicTab
                if lockManager.autoLockPrivateOnTabSwitch {
                    lockManager.lockPrivateLibrary()
                }
            }
            privateTabTapTimes.removeAll()
            publicTabTapTimes = publicTabTapTimes.filter { now.timeIntervalSince($0) <= windowSeconds }
            publicTabTapTimes.append(now)

            if publicTabTapTimes.count >= requiredTaps {
                publicTabTapTimes.removeAll()
                syncStore.executeTabEmergencyTrigger(for: .publicFolder)
            }

        case .privateTab:
            if activeVaultTab != .privateTab {
                activeVaultTab = .privateTab
            }
            publicTabTapTimes.removeAll()
            privateTabTapTimes = privateTabTapTimes.filter { now.timeIntervalSince($0) <= windowSeconds }
            privateTabTapTimes.append(now)

            if privateTabTapTimes.count >= requiredTaps {
                privateTabTapTimes.removeAll()
                syncStore.executeTabEmergencyTrigger(for: .privateVault)
            }
        }
    }
}

struct SingleVaultGalleryPaneView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var lockManager: PasscodeLockManager

    let isPrivateVaultPane: Bool
    let onOpenSettings: () -> Void

    @State private var primarySection: PhotosPrimarySection = .library
    @State private var mediaFilter: GalleryMediaFilter = .all
    @State private var columnCount: Int = 5
    @State private var searchText: String = ""

    @State private var isSelectionMode: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var viewerPayload: FullScreenViewerPayload? = nil
    @State private var showBatchDeleteConfirm: Bool = false

    // Covert Search-Bar Password Recovery States
    @State private var matchedCloakedArchives: [MatchedCloakedArchive] = []
    @State private var showRestorePrompt: Bool = false
    @State private var isRestoringArchives: Bool = false
    @State private var searchProbeTask: Task<Void, Never>? = nil

    private var paneAllItems: [VaultMediaItem] {
        isPrivateVaultPane ? indexer.privateItems : indexer.publicItems
    }

    private var paneAlbums: [VaultAlbum] {
        isPrivateVaultPane ? indexer.privateAlbums : indexer.publicAlbums
    }

    private var filteredLibraryItems: [VaultMediaItem] {
        let base: [VaultMediaItem]
        switch primarySection {
        case .library, .albums:
            base = paneAllItems
        case .favorites:
            base = indexer.favoriteItems(isPrivate: isPrivateVaultPane)
        }

        return base.filter { item in
            switch mediaFilter {
            case .all: break
            case .photos: if item.isVideo { return false }
            case .videos: if !item.isVideo { return false }
            }
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let q = searchText.lowercased()
                return item.name.lowercased().contains(q) || item.albumName.lowercased().contains(q)
            }
            return true
        }
    }

    private var navTitle: String {
        if isPrivateVaultPane {
            return "Riêng tư • \(primarySection.rawValue)"
        }
        return primarySection.rawValue
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if syncStore.isSyncing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text(syncStore.statusMessage)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        if syncStore.totalSteps > 0 {
                            Text("\(syncStore.completedSteps)/\(syncStore.totalSteps)")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        Button("Dừng") {
                            syncStore.cancelActiveSync()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.red)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Color(UIColor.secondarySystemBackground))
                }

                // Sub-bar: Thư viện | Album | Yêu thích + Media Filter
                HStack(spacing: 12) {
                    Picker("Chế độ xem", selection: $primarySection) {
                        ForEach(PhotosPrimarySection.allCases) { sec in
                            Text(sec.rawValue).tag(sec)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(maxWidth: 330)

                    Spacer()

                    if primarySection != .albums {
                        Picker("Bộ lọc", selection: $mediaFilter) {
                            ForEach(GalleryMediaFilter.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        .frame(maxWidth: 230)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(UIColor.systemBackground))

                Divider()

                if primarySection == .albums {
                    albumsGridView
                } else {
                    PhotoGridContentView(
                        items: filteredLibraryItems,
                        columnCount: columnCount,
                        isSelectionMode: isSelectionMode,
                        selectedKeys: $selectedKeys,
                        emptyTitle: emptyStateTitle,
                        onTapItem: { tappedList, idx in
                            viewerPayload = FullScreenViewerPayload(items: tappedList, startIndex: idx)
                        }
                    )
                }

                if isSelectionMode {
                    Divider()
                    HStack {
                        Button("Chọn tất cả") {
                            selectedKeys = Set(filteredLibraryItems.map(\.storageKey))
                        }
                        .disabled(filteredLibraryItems.isEmpty)

                        Spacer()

                        Text("Đã chọn \(selectedKeys.count) mục")
                            .font(.subheadline.weight(.semibold))

                        Spacer()

                        Button(role: .destructive) {
                            showBatchDeleteConfirm = true
                        } label: {
                            Label("Xoá (\(selectedKeys.count))", systemImage: "trash")
                        }
                        .disabled(selectedKeys.isEmpty)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial)
                }
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Tìm ảnh, video hoặc Album")
            .onChange(of: searchText) { newQuery in
                scheduleCovertRecoveryProbe(query: newQuery)
            }
            .overlay(
                Group {
                    if isRestoringArchives {
                        ZStack {
                            Color.black.opacity(0.45).ignoresSafeArea()
                            VStack(spacing: 12) {
                                ProgressView()
                                    .scaleEffect(1.2)
                                Text("Đang giải mã & khôi phục dữ liệu...")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(24)
                            .background(Color(white: 0.15))
                            .cornerRadius(16)
                        }
                    }
                }
            )
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    Button {
                        if isPrivateVaultPane {
                            lockManager.lockPrivateLibrary()
                        } else {
                            lockManager.lockImmediately()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isPrivateVaultPane ? "lock.shield.fill" : "lock.fill")
                            if isPrivateVaultPane {
                                Text("Khoá Tab")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }

                    if !syncStore.syncPairs.isEmpty {
                        Button {
                            if !syncStore.isSyncing {
                                syncStore.syncAllEnabled()
                            }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.subheadline)
                        }
                        .disabled(syncStore.isSyncing)
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if primarySection != .albums {
                        Menu {
                            Section {
                                Button { columnCount = 3 } label: {
                                    Label("Lưới lớn (3 cột)", systemImage: columnCount == 3 ? "checkmark" : "square.grid.3x2")
                                }
                                Button { columnCount = 5 } label: {
                                    Label("Lưới vừa (5 cột)", systemImage: columnCount == 5 ? "checkmark" : "square.grid.3x3")
                                }
                                Button { columnCount = 7 } label: {
                                    Label("Lưới thu nhỏ (7 cột)", systemImage: columnCount == 7 ? "checkmark" : "circle.grid.3x3")
                                }
                            }
                            Section {
                                Picker("Sắp xếp", selection: $indexer.sortOrder) {
                                    ForEach(GallerySortOrder.allCases) { order in
                                        Text(order.rawValue).tag(order)
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "square.grid.3x3")
                                .font(.subheadline)
                        }

                        Button(isSelectionMode ? "Xong" : "Chọn") {
                            isSelectionMode.toggle()
                            if !isSelectionMode {
                                selectedKeys.removeAll()
                            }
                        }
                        .font(.subheadline.weight(.medium))
                    }

                    // Small corner Settings gear icon (ONLY visible inside unlocked gallery, and gated by Passcode!)
                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape.fill")
                            .font(.subheadline)
                    }
                }
            }
            .fullScreenCover(item: $viewerPayload) { payload in
                FullScreenMediaPagerView(items: payload.items, currentIndex: payload.startIndex)
                    .environmentObject(indexer)
            }
            .confirmationDialog(
                "Xoá \(selectedKeys.count) mục đã chọn khỏi iPad?",
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Xoá \(selectedKeys.count) mục", role: .destructive) {
                    let targets = paneAllItems.filter { selectedKeys.contains($0.storageKey) }
                    indexer.deleteItems(targets)
                    selectedKeys.removeAll()
                    isSelectionMode = false
                }
                Button("Huỷ", role: .cancel) {}
            }
            .alert(isPresented: $showRestorePrompt) {
                let titles = matchedCloakedArchives.map(\.folderTitle).joined(separator: ", ")
                return Alert(
                    title: Text("Khôi phục dữ liệu đã ẩn"),
                    message: Text("Khớp mật khẩu mã hoá của \(matchedCloakedArchives.count) thư mục (\(titles)). Khôi phục các tệp và cấu hình ngay?"),
                    primaryButton: .default(Text("Khôi phục")) {
                        let toRestore = matchedCloakedArchives
                        matchedCloakedArchives = []
                        searchText = ""
                        isRestoringArchives = true
                        Task {
                            await CloakedArchiveService.shared.restoreArchives(toRestore)
                            await MainActor.run {
                                isRestoringArchives = false
                            }
                        }
                    },
                    secondaryButton: .cancel(Text("Huỷ")) {
                        matchedCloakedArchives = []
                        searchText = ""
                    }
                )
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func scheduleCovertRecoveryProbe(query: String) {
        searchProbeTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !isRestoringArchives, !showRestorePrompt else { return }
        let mode: SyncPrivacyMode = isPrivateVaultPane ? .privateVault : .publicFolder

        searchProbeTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let found = await Task.detached(priority: .utility) {
                CloakedArchiveService.shared.findMatchingArchives(forPassword: trimmed, inMode: mode)
            }.value
            if Task.isCancelled || found.isEmpty { return }
            await MainActor.run {
                self.matchedCloakedArchives = found
                self.showRestorePrompt = true
            }
        }
    }

    private var emptyStateTitle: String {
        if primarySection == .favorites {
            return "Chưa có mục Yêu thích"
        }
        return "Thư viện đang trống"
    }

    private var albumsGridView: some View {
        ScrollView {
            if paneAlbums.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 46))
                        .foregroundColor(.secondary.opacity(0.6))
                    Text("Chưa có Album")
                        .font(.headline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else {
                let cols = [GridItem(.adaptive(minimum: 175, maximum: 230), spacing: 18)]
                LazyVGrid(columns: cols, spacing: 20) {
                    ForEach(paneAlbums.filter {
                        searchText.isEmpty || $0.title.lowercased().contains(searchText.lowercased())
                    }) { album in
                        NavigationLink(
                            destination: AlbumDetailGridView(
                                album: album,
                                columnCount: columnCount
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 6) {
                                if let cover = album.coverItem {
                                    MediaThumbnailCellView(
                                        item: cover,
                                        isFavorite: false,
                                        isSelected: false,
                                        isSelectionMode: false
                                    )
                                    .cornerRadius(12)
                                } else {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(UIColor.secondarySystemBackground))
                                        .aspectRatio(1, contentMode: .fit)
                                }

                                HStack(spacing: 4) {
                                    Text(album.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: album.isPrivate ? "lock.fill" : "photo")
                                        .font(.caption2)
                                        .foregroundColor(album.isPrivate ? .purple : .blue)
                                }

                                Text("\(album.items.count) mục")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
        .refreshable {
            indexer.reloadLibrary()
        }
    }
}

struct PhotoGridContentView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer

    let items: [VaultMediaItem]
    let columnCount: Int
    let isSelectionMode: Bool
    @Binding var selectedKeys: Set<String>
    let emptyTitle: String
    let onTapItem: ([VaultMediaItem], Int) -> Void

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 2), count: max(2, columnCount))
    }

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 46))
                        .foregroundColor(.secondary.opacity(0.6))
                    Text(emptyTitle)
                        .font(.headline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        MediaThumbnailCellView(
                            item: item,
                            isFavorite: indexer.isFavorite(item),
                            isSelected: selectedKeys.contains(item.storageKey),
                            isSelectionMode: isSelectionMode
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isSelectionMode {
                                if selectedKeys.contains(item.storageKey) {
                                    selectedKeys.remove(item.storageKey)
                                } else {
                                    selectedKeys.insert(item.storageKey)
                                }
                            } else {
                                onTapItem(items, idx)
                            }
                        }
                        .contextMenu {
                            Button {
                                indexer.toggleFavorite(item)
                            } label: {
                                Label(
                                    indexer.isFavorite(item) ? "Bỏ Yêu thích" : "Yêu thích",
                                    systemImage: indexer.isFavorite(item) ? "heart.slash" : "heart"
                                )
                            }
                            Button(role: .destructive) {
                                indexer.deleteItems([item])
                            } label: {
                                Label("Xoá khỏi iPad", systemImage: "trash")
                            }
                        }
                    }
                }

                Text("\(items.count) ảnh & video")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 16)
            }
        }
        .refreshable {
            indexer.reloadLibrary()
        }
    }
}

struct AlbumDetailGridView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer

    let album: VaultAlbum
    @State var columnCount: Int

    @State private var isSelectionMode: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var viewerPayload: FullScreenViewerPayload? = nil

    private var liveItems: [VaultMediaItem] {
        let pool = album.isPrivate ? indexer.privateAlbums : indexer.publicAlbums
        return pool.first(where: { $0.id == album.id })?.items ?? album.items
    }

    var body: some View {
        VStack(spacing: 0) {
            PhotoGridContentView(
                items: liveItems,
                columnCount: columnCount,
                isSelectionMode: isSelectionMode,
                selectedKeys: $selectedKeys,
                emptyTitle: "Thư viện đang trống",
                onTapItem: { list, idx in
                    viewerPayload = FullScreenViewerPayload(items: list, startIndex: idx)
                }
            )

            if isSelectionMode {
                Divider()
                HStack {
                    Button("Chọn tất cả") {
                        selectedKeys = Set(liveItems.map(\.storageKey))
                    }
                    Spacer()
                    Button(role: .destructive) {
                        let targets = liveItems.filter { selectedKeys.contains($0.storageKey) }
                        indexer.deleteItems(targets)
                        selectedKeys.removeAll()
                        isSelectionMode = false
                    } label: {
                        Label("Xoá (\(selectedKeys.count))", systemImage: "trash")
                    }
                    .disabled(selectedKeys.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
            }
        }
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(isSelectionMode ? "Xong" : "Chọn") {
                    isSelectionMode.toggle()
                    if !isSelectionMode { selectedKeys.removeAll() }
                }
            }
        }
        .fullScreenCover(item: $viewerPayload) { payload in
            FullScreenMediaPagerView(items: payload.items, currentIndex: payload.startIndex)
                .environmentObject(indexer)
        }
    }
}
