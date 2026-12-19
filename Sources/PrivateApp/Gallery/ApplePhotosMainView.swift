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

    // Multi-tap emergency trackers on Header "Thư viện" / "Riêng tư" buttons
    @State private var publicTabTapTimes: [Date] = []
    @State private var privateTabTapTimes: [Date] = []

    private var isPrivateUnlocked: Bool {
        lockManager.isPrivatePasscodeSet && lockManager.isPrivateLibraryUnlocked
    }

    var body: some View {
        VStack(spacing: 0) {
            if activeVaultTab == .publicTab {
                SingleVaultGalleryPaneView(
                    isPrivateVaultPane: false,
                    activeVaultTab: $activeVaultTab,
                    onHeaderTabTap: handleHeaderTabPress,
                    onOpenSettings: { showSyncSettingsModal = true }
                )
            } else {
                if isPrivateUnlocked {
                    SingleVaultGalleryPaneView(
                        isPrivateVaultPane: true,
                        activeVaultTab: $activeVaultTab,
                        onHeaderTabTap: handleHeaderTabPress,
                        onOpenSettings: { showSyncSettingsModal = true }
                    )
                } else {
                    // Locked / Setup screen for "Riêng tư": keep ONLY the top "Thư viện | Riêng tư" header switcher (NO gear button!)
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            HeaderVaultSwitcherView(
                                activeTab: activeVaultTab,
                                onTapTab: handleHeaderTabPress
                            )
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.08, green: 0.09, blue: 0.13))

                        PasscodeGateView(tier: .privateLibrary)
                            .environmentObject(lockManager)
                    }
                }
            }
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

    private func handleHeaderTabPress(_ target: GalleryVaultTab) {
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

/// Top-header segmented switcher for "Thư viện" and "Riêng tư" that registers EVERY consecutive tap reliably.
struct HeaderVaultSwitcherView: View {
    let activeTab: GalleryVaultTab
    let onTapTab: (GalleryVaultTab) -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button {
                onTapTab(.publicTab)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.caption.weight(.semibold))
                    Text("Thư viện")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(activeTab == .publicTab ? Color.accentColor : Color.clear)
                .foregroundColor(activeTab == .publicTab ? .white : .primary)
                .cornerRadius(7)
            }
            .buttonStyle(.plain)

            Button {
                onTapTab(.privateTab)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption.weight(.semibold))
                    Text("Riêng tư")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(activeTab == .privateTab ? Color.purple : Color.clear)
                .foregroundColor(activeTab == .privateTab ? .white : .primary)
                .cornerRadius(7)
            }
            .buttonStyle(.plain)
        }
        .padding(3)
        .background(Color(UIColor.tertiarySystemFill))
        .cornerRadius(9)
    }
}

struct SingleVaultGalleryPaneView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var lockManager: PasscodeLockManager

    let isPrivateVaultPane: Bool
    @Binding var activeVaultTab: GalleryVaultTab
    let onHeaderTabTap: (GalleryVaultTab) -> Void
    let onOpenSettings: () -> Void

    @State private var primarySection: PhotosPrimarySection = .library
    @State private var mediaFilter: GalleryMediaFilter = .all
    @State private var columnCount: Int = 5
    @State private var searchText: String = ""

    @State private var isSelectionMode: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var viewerPayload: FullScreenViewerPayload? = nil
    @State private var showBatchDeleteConfirm: Bool = false

    // Covert Search-Bar Indicator & Instant Password Restoration
    @State private var hasCloakedData: Bool = false
    @State private var isBusyOverlayMessage: String? = nil
    @State private var toastMessage: String? = nil

    private var currentMode: SyncPrivacyMode {
        isPrivateVaultPane ? .privateVault : .publicFolder
    }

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

    var body: some View {
        NavigationView {
            ZStack {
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

                    // Custom Search Bar with Subtle Faint-Blue Indicator when Cloaked Archives Exist
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        TextField("Tìm ảnh, video hoặc Album", text: $searchText)
                            .font(.subheadline)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .submitLabel(.search)
                            .onSubmit {
                                attemptInstantSearchPasswordRestore()
                            }

                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(UIColor.secondarySystemFill))
                            if hasCloakedData {
                                // Imperceptible whisper-faint pale blue hue when cloaked archives are hidden
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(red: 0.42, green: 0.75, blue: 0.98).opacity(0.11))
                            }
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)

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
                            isSelectionMode: $isSelectionMode,
                            selectedKeys: $selectedKeys,
                            emptyTitle: emptyStateTitle,
                            onTapItem: { tappedList, idx in
                                viewerPayload = FullScreenViewerPayload(items: tappedList, startIndex: idx)
                            }
                        )
                    }

                    if isSelectionMode {
                        MultiSelectBottomActionBar(
                            totalAvailableCount: filteredLibraryItems.count,
                            selectedCount: selectedKeys.count,
                            onToggleSelectAll: {
                                if selectedKeys.count == filteredLibraryItems.count {
                                    selectedKeys.removeAll()
                                } else {
                                    selectedKeys = Set(filteredLibraryItems.map(\.storageKey))
                                }
                            },
                            onExportToApplePhotos: {
                                let targets = paneAllItems.filter { selectedKeys.contains($0.storageKey) }
                                exportBatchToApplePhotos(targets)
                            },
                            onDeleteSelected: {
                                showBatchDeleteConfirm = true
                            },
                            onCancelSelection: {
                                isSelectionMode = false
                                selectedKeys.removeAll()
                            }
                        )
                    }
                }

                if let toast = toastMessage {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.78))
                            .cornerRadius(20)
                            .padding(.bottom, isSelectionMode ? 70 : 24)
                    }
                    .transition(.opacity)
                }

                if let busyMsg = isBusyOverlayMessage {
                    ZStack {
                        Color.black.opacity(0.45).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                                .scaleEffect(1.2)
                            Text(busyMsg)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                        }
                        .padding(24)
                        .background(Color(white: 0.15))
                        .cornerRadius(16)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    Button {
                        if isPrivateVaultPane {
                            lockManager.lockPrivateLibrary()
                        } else {
                            lockManager.lockImmediately()
                        }
                    } label: {
                        Image(systemName: isPrivateVaultPane ? "lock.shield.fill" : "lock.fill")
                            .font(.subheadline)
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

                // HEADER CENTER: "Thư viện" | "Riêng tư" Switcher (just like v1.0 header style!)
                ToolbarItem(placement: .principal) {
                    HeaderVaultSwitcherView(
                        activeTab: activeVaultTab,
                        onTapTab: onHeaderTabTap
                    )
                }

                // HEADER TRAILING: Grid Menu + Small Gear Settings (NO "Chọn" button!)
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
                    }

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape.fill")
                            .font(.subheadline)
                    }
                }
            }
            .onAppear {
                refreshCloakedIndicator()
            }
            .onReceive(NotificationCenter.default.publisher(for: .iPadSyncDidFinishRun)) { _ in
                refreshCloakedIndicator()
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
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func refreshCloakedIndicator() {
        let mode = currentMode
        Task.detached(priority: .utility) {
            let exists = CloakedArchiveService.shared.hasAnyCloakedArchives(inMode: mode)
            await MainActor.run {
                self.hasCloakedData = exists
            }
        }
    }

    private func attemptInstantSearchPasswordRestore() {
        let candidate = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, isBusyOverlayMessage == nil else { return }
        let mode = currentMode

        Task {
            let matches = await Task.detached(priority: .userInitiated) {
                CloakedArchiveService.shared.findMatchingArchives(forPassword: candidate, inMode: mode)
            }.value

            guard !matches.isEmpty else { return }

            await MainActor.run {
                self.searchText = ""
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                self.isBusyOverlayMessage = "Đang khôi phục dữ liệu..."
            }

            await CloakedArchiveService.shared.restoreArchives(matches)

            await MainActor.run {
                self.isBusyOverlayMessage = nil
                self.refreshCloakedIndicator()
            }
        }
    }

    private func exportBatchToApplePhotos(_ targets: [VaultMediaItem]) {
        guard !targets.isEmpty else { return }
        isBusyOverlayMessage = "Đang chuyển sang 'Ảnh' của Apple..."
        Task {
            let result = await indexer.exportItemsToApplePhotos(targets)
            await MainActor.run {
                self.isBusyOverlayMessage = nil
                self.isSelectionMode = false
                self.selectedKeys.removeAll()
                if result.failed == 0 {
                    showToast("Đã chuyển \(result.imported) mục vào 'Ảnh' của Apple!")
                } else {
                    showToast("Đã chuyển \(result.imported) mục • Lỗi \(result.failed) mục")
                }
            }
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            if toastMessage == text {
                toastMessage = nil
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

struct MultiSelectBottomActionBar: View {
    let totalAvailableCount: Int
    let selectedCount: Int
    let onToggleSelectAll: () -> Void
    let onExportToApplePhotos: () -> Void
    let onDeleteSelected: () -> Void
    let onCancelSelection: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 16) {
                Button(selectedCount == totalAvailableCount && totalAvailableCount > 0 ? "Bỏ chọn" : "Chọn tất cả") {
                    onToggleSelectAll()
                }
                .font(.subheadline.weight(.medium))
                .disabled(totalAvailableCount == 0)

                Spacer()

                Button {
                    onExportToApplePhotos()
                } label: {
                    Label("Chuyển đến \"Ảnh\"", systemImage: "photo.on.rectangle.angled")
                        .font(.subheadline.weight(.medium))
                }
                .disabled(selectedCount == 0)

                Spacer()

                Button(role: .destructive) {
                    onDeleteSelected()
                } label: {
                    Label("Xoá (\(selectedCount))", systemImage: "trash")
                        .font(.subheadline.weight(.medium))
                }
                .disabled(selectedCount == 0)

                Button {
                    onCancelSelection()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }
}

struct PhotoGridContentView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer

    let items: [VaultMediaItem]
    let columnCount: Int
    @Binding var isSelectionMode: Bool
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
                        .onLongPressGesture(minimumDuration: 0.35) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            if !isSelectionMode {
                                isSelectionMode = true
                            }
                            selectedKeys.insert(item.storageKey)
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
    @State private var showDeleteConfirm: Bool = false
    @State private var isExporting: Bool = false
    @State private var toastText: String? = nil

    private var liveItems: [VaultMediaItem] {
        let pool = album.isPrivate ? indexer.privateAlbums : indexer.publicAlbums
        return pool.first(where: { $0.id == album.id })?.items ?? album.items
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                PhotoGridContentView(
                    items: liveItems,
                    columnCount: columnCount,
                    isSelectionMode: $isSelectionMode,
                    selectedKeys: $selectedKeys,
                    emptyTitle: "Thư viện đang trống",
                    onTapItem: { list, idx in
                        viewerPayload = FullScreenViewerPayload(items: list, startIndex: idx)
                    }
                )

                if isSelectionMode {
                    MultiSelectBottomActionBar(
                        totalAvailableCount: liveItems.count,
                        selectedCount: selectedKeys.count,
                        onToggleSelectAll: {
                            if selectedKeys.count == liveItems.count {
                                selectedKeys.removeAll()
                            } else {
                                selectedKeys = Set(liveItems.map(\.storageKey))
                            }
                        },
                        onExportToApplePhotos: {
                            let targets = liveItems.filter { selectedKeys.contains($0.storageKey) }
                            exportAlbumSelection(targets)
                        },
                        onDeleteSelected: {
                            showDeleteConfirm = true
                        },
                        onCancelSelection: {
                            isSelectionMode = false
                            selectedKeys.removeAll()
                        }
                    )
                }
            }

            if let toast = toastText {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.78))
                        .cornerRadius(20)
                        .padding(.bottom, isSelectionMode ? 70 : 24)
                }
            }

            if isExporting {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    ProgressView("Đang chuyển sang 'Ảnh' của Apple...")
                        .padding(20)
                        .background(Color(white: 0.15))
                        .foregroundColor(.white)
                        .cornerRadius(14)
                }
            }
        }
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $viewerPayload) { payload in
            FullScreenMediaPagerView(items: payload.items, currentIndex: payload.startIndex)
                .environmentObject(indexer)
        }
        .confirmationDialog(
            "Xoá \(selectedKeys.count) mục đã chọn?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Xoá \(selectedKeys.count) mục", role: .destructive) {
                let targets = liveItems.filter { selectedKeys.contains($0.storageKey) }
                indexer.deleteItems(targets)
                selectedKeys.removeAll()
                isSelectionMode = false
            }
            Button("Huỷ", role: .cancel) {}
        }
    }

    private func exportAlbumSelection(_ targets: [VaultMediaItem]) {
        guard !targets.isEmpty else { return }
        isExporting = true
        Task {
            let res = await indexer.exportItemsToApplePhotos(targets)
            await MainActor.run {
                self.isExporting = false
                self.isSelectionMode = false
                self.selectedKeys.removeAll()
                self.toastText = "Đã chuyển \(res.imported) mục vào 'Ảnh' của Apple!"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    self.toastText = nil
                }
            }
        }
    }
}
