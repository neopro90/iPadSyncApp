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

    // Shared header controls state per active tab
    @State private var columnCount: Int = 5
    @State private var mediaFilter: GalleryMediaFilter = .all

    // Collapsed magnifying glass search state
    @State private var isSearchExpanded: Bool = false
    @State private var publicSearchText: String = ""
    @State private var privateSearchText: String = ""
    @FocusState private var isSearchFieldFocused: Bool

    // Subtle magnifying glass color signal states
    @State private var hasPublicCloakedData: Bool = false
    @State private var hasPrivateCloakedData: Bool = false
    @State private var isRestoringOverlayMessage: String? = nil
    @State private var headerToastMessage: String? = nil

    // Multi-tap emergency trackers on Header "Thư viện" / "Riêng tư"
    @State private var publicTabTapTimes: [Date] = []
    @State private var privateTabTapTimes: [Date] = []

    private var isPrivateUnlocked: Bool {
        lockManager.isPrivatePasscodeSet && lockManager.isPrivateLibraryUnlocked
    }

    private var isCurrentTabUnlocked: Bool {
        activeVaultTab == .publicTab || isPrivateUnlocked
    }

    private var activeHasCloakedData: Bool {
        activeVaultTab == .publicTab ? hasPublicCloakedData : hasPrivateCloakedData
    }

    private var activeSearchBinding: Binding<String> {
        activeVaultTab == .publicTab ? $publicSearchText : $privateSearchText
    }

    var body: some View {
        NavigationView {
            ZStack {
                VStack(spacing: 0) {
                    // Collapsible Search Bar (ONLY appears when user taps the Magnifying Glass icon)
                    if isSearchExpanded && isCurrentTabUnlocked {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.subheadline)
                                .foregroundColor(.secondary)

                            TextField("Tìm kiếm...", text: activeSearchBinding)
                                .font(.subheadline)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                                .focused($isSearchFieldFocused)
                                .submitLabel(.search)
                                .onSubmit {
                                    attemptInstantSearchPasswordRestore()
                                }

                            if !activeSearchBinding.wrappedValue.isEmpty {
                                Button {
                                    activeSearchBinding.wrappedValue = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            Button("Đóng") {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    activeSearchBinding.wrappedValue = ""
                                    isSearchFieldFocused = false
                                    isSearchExpanded = false
                                }
                            }
                            .font(.subheadline)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(UIColor.secondarySystemFill))
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Persistent Dual-Pane Container (zero rebuild flicker when switching Thư viện <-> Riêng tư!)
                    ZStack {
                        SingleVaultGalleryPaneView(
                            isPrivateVaultPane: false,
                            columnCount: $columnCount,
                            mediaFilter: $mediaFilter,
                            searchText: $publicSearchText
                        )
                        .opacity(activeVaultTab == .publicTab ? 1 : 0)
                        .allowsHitTesting(activeVaultTab == .publicTab)

                        Group {
                            if isPrivateUnlocked {
                                SingleVaultGalleryPaneView(
                                    isPrivateVaultPane: true,
                                    columnCount: $columnCount,
                                    mediaFilter: $mediaFilter,
                                    searchText: $privateSearchText
                                )
                            } else {
                                PasscodeGateView(tier: .privateLibrary)
                                    .environmentObject(lockManager)
                            }
                        }
                        .opacity(activeVaultTab == .privateTab ? 1 : 0)
                        .allowsHitTesting(activeVaultTab == .privateTab)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let hToast = headerToastMessage {
                    VStack {
                        Spacer()
                        Text(hToast)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.78))
                            .cornerRadius(20)
                            .padding(.bottom, 28)
                    }
                    .transition(.opacity)
                }

                if let busyMsg = isRestoringOverlayMessage {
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
                // TOP-LEFT: Settings Gear Button + Quick Sync Button right next to it
                ToolbarItem(placement: .navigationBarLeading) {
                    if isCurrentTabUnlocked {
                        HStack(spacing: 16) {
                            Button {
                                showSyncSettingsModal = true
                            } label: {
                                Image(systemName: "gearshape")
                                    .font(.body)
                                    .foregroundColor(.primary)
                            }

                            Button {
                                triggerQuickSync()
                            } label: {
                                if syncStore.isSyncing {
                                    ProgressView()
                                        .scaleEffect(0.85)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.body)
                                        .foregroundColor(.primary)
                                }
                            }
                            .disabled(syncStore.isSyncing)
                        }
                    }
                }

                // TOP-CENTER: Smooth Icon-Free "Thư viện" | "Riêng tư" Segmented Switcher
                ToolbarItem(placement: .principal) {
                    HeaderVaultSwitcherView(
                        activeTab: activeVaultTab,
                        onTapTab: handleHeaderTabPress
                    )
                }

                // TOP-RIGHT: Magnifying Glass (outside) + View Mode Menu (innermost in the right corner)
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isCurrentTabUnlocked {
                        HStack(spacing: 16) {
                            // Magnifying glass (outside): changes color subtly when hidden/cloaked files exist!
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isSearchExpanded.toggle()
                                    if isSearchExpanded {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                            isSearchFieldFocused = true
                                        }
                                    } else {
                                        activeSearchBinding.wrappedValue = ""
                                        isSearchFieldFocused = false
                                    }
                                }
                            } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.body.weight(isSearchExpanded ? .semibold : .regular))
                                    .foregroundColor(magnifyingGlassColor)
                            }

                            // View mode menu (tucked innermost into the top-right corner)
                            Menu {
                                Section(header: Text("Kích thước lưới")) {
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

                                Section(header: Text("Loại hiển thị")) {
                                    ForEach(GalleryMediaFilter.allCases) { filter in
                                        Button {
                                            mediaFilter = filter
                                        } label: {
                                            Label(filter.rawValue, systemImage: mediaFilter == filter ? "checkmark" : "line.3.horizontal.decrease")
                                        }
                                    }
                                }

                                Section(header: Text("Sắp xếp")) {
                                    ForEach(GallerySortOrder.allCases) { order in
                                        Button {
                                            indexer.sortOrder = order
                                        } label: {
                                            Label(order.rawValue, systemImage: indexer.sortOrder == order ? "checkmark" : "arrow.up.arrow.down")
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "square.grid.2x2")
                                    .font(.body)
                                    .foregroundColor(.primary)
                            }
                        }
                    }
                }
            }
            .onAppear {
                refreshCloakedIndicators()
            }
            .onReceive(NotificationCenter.default.publisher(for: .iPadSyncDidFinishRun)) { _ in
                refreshCloakedIndicators()
            }
            .onChange(of: lockManager.factoryResetGeneration) { _ in
                showSyncSettingsModal = false
                isSearchExpanded = false
                publicSearchText = ""
                privateSearchText = ""
                activeVaultTab = .publicTab
                refreshCloakedIndicators()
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
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var magnifyingGlassColor: Color {
        if isSearchExpanded {
            return .accentColor
        }
        if activeHasCloakedData {
            // Subtle muted slate-cyan / soft teal-blue cue when cloaked files exist in the active tab
            return Color(red: 0.24, green: 0.58, blue: 0.78)
        }
        return .primary
    }

    private func refreshCloakedIndicators() {
        Task.detached(priority: .utility) {
            let pubExists = CloakedArchiveService.shared.hasAnyCloakedArchives(inMode: .publicFolder)
            let privExists = CloakedArchiveService.shared.hasAnyCloakedArchives(inMode: .privateVault)
            await MainActor.run {
                self.hasPublicCloakedData = pubExists
                self.hasPrivateCloakedData = privExists
            }
        }
    }

    private func triggerQuickSync() {
        guard !syncStore.isSyncing else { return }
        let enabledPairs = syncStore.syncPairs.filter(\.isEnabled)
        if enabledPairs.isEmpty {
            let msg = syncStore.syncPairs.isEmpty
                ? "Chưa có thư mục đồng bộ nào trong Cài đặt"
                : "Các thư mục đồng bộ hiện đang tạm tắt"
            headerToastMessage = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                if headerToastMessage == msg {
                    headerToastMessage = nil
                }
            }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        syncStore.syncAllEnabled()
    }

    private func attemptInstantSearchPasswordRestore() {
        let query = activeSearchBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, isRestoringOverlayMessage == nil else { return }
        let mode: SyncPrivacyMode = (activeVaultTab == .privateTab) ? .privateVault : .publicFolder

        Task {
            let matches = await Task.detached(priority: .userInitiated) {
                CloakedArchiveService.shared.findMatchingArchives(forPassword: query, inMode: mode)
            }.value

            guard !matches.isEmpty else { return }

            await MainActor.run {
                self.activeSearchBinding.wrappedValue = ""
                self.isSearchFieldFocused = false
                self.isSearchExpanded = false
                self.isRestoringOverlayMessage = "Đang khôi phục dữ liệu..."
            }

            await CloakedArchiveService.shared.restoreArchives(matches)

            await MainActor.run {
                self.isRestoringOverlayMessage = nil
                self.refreshCloakedIndicators()
            }
        }
    }

    private func handleHeaderTabPress(_ target: GalleryVaultTab) {
        let now = Date()
        let windowSeconds: TimeInterval = 1.15
        let requiredTaps = min(5, max(2, lockManager.tabEmergencyTapLimit))

        switch target {
        case .publicTab:
            if activeVaultTab != .publicTab {
                withAnimation(.easeInOut(duration: 0.16)) {
                    activeVaultTab = .publicTab
                }
                isSearchExpanded = false
                isSearchFieldFocused = false
                if lockManager.autoLockPrivateOnTabSwitch {
                    lockManager.lockPrivateLibrary()
                }
                refreshCloakedIndicators()
            }
            privateTabTapTimes.removeAll()
            publicTabTapTimes = publicTabTapTimes.filter { now.timeIntervalSince($0) <= windowSeconds }
            publicTabTapTimes.append(now)

            if publicTabTapTimes.count >= requiredTaps {
                publicTabTapTimes.removeAll()
                syncStore.executeTabEmergencyTrigger(for: .publicFolder)
                refreshCloakedIndicators()
            }

        case .privateTab:
            if activeVaultTab != .privateTab {
                withAnimation(.easeInOut(duration: 0.16)) {
                    activeVaultTab = .privateTab
                }
                isSearchExpanded = false
                isSearchFieldFocused = false
                refreshCloakedIndicators()
            }
            publicTabTapTimes.removeAll()
            privateTabTapTimes = privateTabTapTimes.filter { now.timeIntervalSince($0) <= windowSeconds }
            privateTabTapTimes.append(now)

            if privateTabTapTimes.count >= requiredTaps {
                privateTabTapTimes.removeAll()
                syncStore.executeTabEmergencyTrigger(for: .privateVault)
                refreshCloakedIndicators()
            }
        }
    }
}

/// Smooth native iOS UISegmentedControl-style switcher WITHOUT icons, supporting reliable multi-tap emergency triggers.
struct HeaderVaultSwitcherView: View {
    let activeTab: GalleryVaultTab
    let onTapTab: (GalleryVaultTab) -> Void

    @Namespace private var pillNamespace

    var body: some View {
        HStack(spacing: 0) {
            segmentButton(title: "Thư viện", tab: .publicTab)
            segmentButton(title: "Riêng tư", tab: .privateTab)
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(UIColor.secondarySystemFill))
        )
        .frame(width: 210, height: 32)
    }

    private func segmentButton(title: String, tab: GalleryVaultTab) -> some View {
        let isSelected = (activeTab == tab)
        return Button {
            onTapTab(tab)
        } label: {
            ZStack {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(Color(UIColor.systemBackground))
                        .shadow(color: Color.black.opacity(0.12), radius: 1.5, x: 0, y: 1)
                        .matchedGeometryEffect(id: "headerSegmentPill", in: pillNamespace)
                }

                Text(title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.interactiveSpring(response: 0.24, dampingFraction: 0.86), value: activeTab)
    }
}

struct SingleVaultGalleryPaneView: View {
    @EnvironmentObject private var indexer: MediaGalleryIndexer
    @EnvironmentObject private var syncStore: SyncStore

    let isPrivateVaultPane: Bool
    @Binding var columnCount: Int
    @Binding var mediaFilter: GalleryMediaFilter
    @Binding var searchText: String

    @State private var primarySection: PhotosPrimarySection = .library
    @State private var isSelectionMode: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var viewerPayload: FullScreenViewerPayload? = nil
    @State private var showBatchDeleteConfirm: Bool = false
    @State private var isBusyExportingMessage: String? = nil
    @State private var toastMessage: String? = nil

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

                // Sub-bar: Thư viện | Album | Yêu thích
                HStack {
                    Picker("Phân mục", selection: $primarySection) {
                        ForEach(PhotosPrimarySection.allCases) { sec in
                            Text(sec.rawValue).tag(sec)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(maxWidth: 320)

                    Spacer()

                    if mediaFilter != .all {
                        Button {
                            mediaFilter = .all
                        } label: {
                            HStack(spacing: 4) {
                                Text("Lọc: \(mediaFilter.rawValue)")
                                Image(systemName: "xmark.circle.fill")
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.14))
                            .cornerRadius(12)
                        }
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

            if let busyMsg = isBusyExportingMessage {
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

    private func exportBatchToApplePhotos(_ targets: [VaultMediaItem]) {
        guard !targets.isEmpty else { return }
        isBusyExportingMessage = "Đang chuyển sang 'Ảnh' của Apple..."
        Task {
            let result = await indexer.exportItemsToApplePhotos(targets)
            await MainActor.run {
                self.isBusyExportingMessage = nil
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

                                Text(album.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)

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
