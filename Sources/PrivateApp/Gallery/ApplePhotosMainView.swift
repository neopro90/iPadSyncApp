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

struct SettingsModalTarget: Identifiable {
    let id = UUID()
    let scopeMode: SyncPrivacyMode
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
    @State private var settingsModalTarget: SettingsModalTarget? = nil

    // Shared header controls state per active tab
    @State private var columnCount: Int = 5
    @State private var mediaFilter: GalleryMediaFilter = .all

    // Collapsed magnifying glass search state (expands inline on header bar)
    @State private var isSearchExpanded: Bool = false
    @State private var publicSearchText: String = ""
    @State private var privateSearchText: String = ""
    @State private var isSearchFieldFocused: Bool = false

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

    private var activeTabPrivacyMode: SyncPrivacyMode {
        activeVaultTab == .privateTab ? .privateVault : .publicFolder
    }

    private var activeSearchBinding: Binding<String> {
        activeVaultTab == .publicTab ? $publicSearchText : $privateSearchText
    }

    var body: some View {
        NavigationView {
            ZStack {
                VStack(spacing: 0) {
                    // Unified Top Header Bar (inline expandable search box right on header, never drops a bar below)
                    topHeaderBar

                    Divider()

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
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarHidden(true)
            .onAppear {
                refreshCloakedIndicators()
            }
            .onReceive(NotificationCenter.default.publisher(for: .iPadSyncDidFinishRun)) { _ in
                refreshCloakedIndicators()
            }
            .onChange(of: lockManager.factoryResetGeneration) { _ in
                settingsModalTarget = nil
                isSearchExpanded = false
                publicSearchText = ""
                privateSearchText = ""
                activeVaultTab = .publicTab
                refreshCloakedIndicators()
            }
            .onChange(of: lockManager.isLocked) { locked in
                if locked {
                    settingsModalTarget = nil
                }
            }
            .onChange(of: lockManager.isPrivateLibraryUnlocked) { unlocked in
                if !unlocked && settingsModalTarget?.scopeMode == .privateVault {
                    settingsModalTarget = nil
                }
            }
            .sheet(item: $settingsModalTarget) { target in
                SyncAndSettingsConsoleView(scopeMode: target.scopeMode)
                    .environmentObject(syncStore)
                    .environmentObject(indexer)
                    .environmentObject(lockManager)
                    .environmentObject(StorageQuotaManager.shared)
                    .environmentObject(GoogleOAuthService.shared)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    /// Width calculated for ~25-30 visible characters while guaranteeing >= 44pt gap from the "Riêng tư" tab.
    private func inlineSearchWidth(for totalWidth: CGFloat) -> CGFloat {
        let switcherHalfWidth: CGFloat = 98 // 196pt center switcher / 2
        let rightFixedChrome: CGFloat = 14 + 28 + 8 // trailing margin + view mode button + spacing
        let minSafeGapFromPrivateTab: CGFloat = 44
        let availableSpace = (totalWidth / 2) - switcherHalfWidth - rightFixedChrome - minSafeGapFromPrivateTab
        // 240pt total capsule (~196pt text area at 13.5pt font) fits ~28-30 chars; 213pt in Portrait fits ~25-26 chars
        return min(240, max(168, availableSpace))
    }

    private func collapseInlineSearch() {
        isSearchFieldFocused = false
        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
            activeSearchBinding.wrappedValue = ""
            isSearchExpanded = false
        }
    }

    private var topHeaderBar: some View {
        GeometryReader { geo in
            ZStack {
                // TOP-CENTER: Smooth Icon-Free "Thư viện" | "Riêng tư" Segmented Switcher (always anchored dead-center)
                HeaderVaultSwitcherView(
                    activeTab: activeVaultTab,
                    onTapTab: handleHeaderTabPress
                )

                HStack(spacing: 0) {
                    // TOP-LEFT: Settings Gear Button + Quick Sync Button right next to it
                    if isCurrentTabUnlocked {
                        HStack(spacing: 16) {
                            Button {
                                settingsModalTarget = SettingsModalTarget(scopeMode: activeTabPrivacyMode)
                            } label: {
                                Image(systemName: "gearshape")
                                    .font(.body)
                                    .foregroundColor(.primary)
                                    .frame(width: 28, height: 32)
                            }

                            Button {
                                triggerQuickSync()
                            } label: {
                                if syncStore.isSyncing(for: activeTabPrivacyMode) {
                                    ProgressView()
                                        .scaleEffect(0.85)
                                        .frame(width: 28, height: 32)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.body)
                                        .foregroundColor(.primary)
                                        .frame(width: 28, height: 32)
                                }
                            }
                            .disabled(syncStore.isSyncing(for: activeTabPrivacyMode))
                        }
                    }

                    Spacer(minLength: 0)

                    // TOP-RIGHT: Inline Expandable Search (outside) + View Mode Menu (innermost right corner)
                    if isCurrentTabUnlocked {
                        HStack(spacing: 8) {
                            if isSearchExpanded {
                                HStack(spacing: 6) {
                                    Button {
                                        collapseInlineSearch()
                                    } label: {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(magnifyingGlassColor)
                                    }
                                    .buttonStyle(.plain)

                                    InlineScrollingSearchField(
                                        placeholder: "Tìm kiếm...",
                                        text: activeSearchBinding,
                                        isFocused: $isSearchFieldFocused,
                                        onSubmit: {
                                            attemptInstantSearchPasswordRestore()
                                        }
                                    )
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                                    Button {
                                        if !activeSearchBinding.wrappedValue.isEmpty {
                                            activeSearchBinding.wrappedValue = ""
                                            isSearchFieldFocused = true
                                        } else {
                                            collapseInlineSearch()
                                        }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 9)
                                .frame(width: inlineSearchWidth(for: geo.size.width), height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(
                                            activeHasCloakedData
                                                ? Color(red: 0.24, green: 0.62, blue: 0.85).opacity(0.12)
                                                : Color(UIColor.secondarySystemFill)
                                        )
                                )
                                .transition(
                                    .asymmetric(
                                        insertion: .scale(scale: 0.82, anchor: .trailing).combined(with: .opacity),
                                        removal: .scale(scale: 0.82, anchor: .trailing).combined(with: .opacity)
                                    )
                                )
                            } else {
                                Button {
                                    withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                                        isSearchExpanded = true
                                    }
                                    isSearchFieldFocused = true
                                } label: {
                                    Image(systemName: "magnifyingglass")
                                        .font(.body)
                                        .foregroundColor(magnifyingGlassColor)
                                        .frame(width: 30, height: 32)
                                }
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
                                    .frame(width: 28, height: 32)
                            }
                        }
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 14)
            }
            .frame(width: geo.size.width, height: 44)
        }
        .frame(height: 44)
        .background(Color(UIColor.systemBackground))
    }

    private var magnifyingGlassColor: Color {
        if activeHasCloakedData {
            // Subtle muted slate-cyan / soft teal-blue cue when cloaked files exist in the active tab
            return Color(red: 0.24, green: 0.58, blue: 0.78)
        }
        if isSearchExpanded {
            return .accentColor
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
        let mode = activeTabPrivacyMode
        guard !syncStore.isSyncing(for: mode) else { return }
        let tabPairs = syncStore.syncPairs.filter { $0.privacyMode == mode }
        let enabledTabPairs = tabPairs.filter(\.isEnabled)
        if enabledTabPairs.isEmpty {
            let msg = tabPairs.isEmpty
                ? "Chưa có thư mục đồng bộ nào cho tab này trong Cài đặt"
                : "Các thư mục đồng bộ của tab này đang tạm tắt"
            headerToastMessage = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                if headerToastMessage == msg {
                    headerToastMessage = nil
                }
            }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        syncStore.syncEnabled(for: mode)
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
        .frame(width: 196, height: 32)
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

    private var panePrivacyMode: SyncPrivacyMode {
        isPrivateVaultPane ? .privateVault : .publicFolder
    }

    var body: some View {
        let paneState = syncStore.syncState(for: panePrivacyMode)
        return ZStack {
            VStack(spacing: 0) {
                if paneState.isSyncing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text(paneState.statusMessage)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        if paneState.totalSteps > 0 {
                            Text("\(paneState.completedSteps)/\(paneState.totalSteps)")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        Button("Dừng") {
                            syncStore.cancelActiveSync(for: panePrivacyMode)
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
        .alert(
            "Xoá \(selectedKeys.count) mục đã chọn?",
            isPresented: $showBatchDeleteConfirm
        ) {
            Button("Xoá \(selectedKeys.count) mục", role: .destructive) {
                let targets = paneAllItems.filter { selectedKeys.contains($0.storageKey) }
                indexer.deleteItems(targets)
                selectedKeys.removeAll()
                isSelectionMode = false
            }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Các ảnh/video đã chọn sẽ bị xoá khỏi thư viện trên iPad này.")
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

                Button {
                    onExportToApplePhotos()
                } label: {
                    Label("Chuyển đến \"Ảnh\"", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                }
                .disabled(selectedCount == 0)

                Spacer()

                Text(selectedCount == 0 ? "Chọn mục" : "Đã chọn \(selectedCount) mục")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)

                Spacer()

                Button(role: .destructive) {
                    onDeleteSelected()
                } label: {
                    Image(systemName: "trash")
                        .font(.title3)
                        .foregroundColor(selectedCount == 0 ? .secondary : .red)
                        .frame(width: 36, height: 32)
                }
                .disabled(selectedCount == 0)

                Button {
                    onCancelSelection()
                } label: {
                    Text("Xong")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(UIColor.secondarySystemFill))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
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
        .navigationBarHidden(false)
        .fullScreenCover(item: $viewerPayload) { payload in
            FullScreenMediaPagerView(items: payload.items, currentIndex: payload.startIndex)
                .environmentObject(indexer)
        }
        .alert(
            "Xoá \(selectedKeys.count) mục đã chọn?",
            isPresented: $showDeleteConfirm
        ) {
            Button("Xoá \(selectedKeys.count) mục", role: .destructive) {
                let targets = liveItems.filter { selectedKeys.contains($0.storageKey) }
                indexer.deleteItems(targets)
                selectedKeys.removeAll()
                isSelectionMode = false
            }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Các ảnh/video đã chọn trong album này sẽ bị xoá khỏi iPad.")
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

// MARK: - Inline Fixed-Width Horizontally-Scrolling Header Search Field

final class ScrollingInlineSearchTextField: UITextField {
    override var intrinsicContentSize: CGSize {
        // Never expand beyond the fixed SwiftUI frame width so internal UIFieldEditor
        // automatically scrolls leading characters out of view up to the blinking caret.
        CGSize(width: UIView.noIntrinsicMetric, height: 28)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isFirstResponder {
            scrollCaretToVisible()
        }
    }

    func scrollCaretToVisible() {
        guard isFirstResponder, markedTextRange == nil, let selectedRange = selectedTextRange else { return }
        let caret = caretRect(for: selectedRange.end)
        guard !caret.isNull, !caret.isInfinite else { return }
        for sub in subviews {
            if let scrollView = sub as? UIScrollView {
                let converted = convert(caret, to: scrollView)
                let padded = converted.insetBy(dx: -4, dy: 0)
                scrollView.scrollRectToVisible(padded, animated: false)
                break
            }
        }
    }
}

struct InlineScrollingSearchField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> ScrollingInlineSearchTextField {
        let tf = ScrollingInlineSearchTextField(frame: .zero)
        tf.placeholder = placeholder
        tf.text = text
        tf.font = UIFont.systemFont(ofSize: 13.5)
        tf.textColor = UIColor.label
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.clipsToBounds = true
        tf.adjustsFontSizeToFitWidth = false
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.spellCheckingType = .no
        tf.smartQuotesType = .no
        tf.smartDashesType = .no
        tf.returnKeyType = .search
        tf.clearButtonMode = .never
        tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)

        if isFocused {
            context.coordinator.requestFocusWhenAttached(tf, retries: 5)
        }
        return tf
    }

    func updateUIView(_ uiView: ScrollingInlineSearchTextField, context: Context) {
        context.coordinator.parent = self

        if uiView.markedTextRange == nil && uiView.text != text {
            uiView.text = text
            if text.isEmpty {
                for sub in uiView.subviews {
                    if let scrollView = sub as? UIScrollView {
                        scrollView.setContentOffset(.zero, animated: false)
                    }
                }
            } else {
                uiView.scrollCaretToVisible()
            }
        }

        if isFocused && !uiView.isFirstResponder {
            context.coordinator.requestFocusWhenAttached(uiView, retries: 3)
        } else if !isFocused && uiView.isFirstResponder && !context.coordinator.pendingUserFocus {
            DispatchQueue.main.async { [weak uiView] in
                uiView?.resignFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: InlineScrollingSearchField
        var pendingUserFocus: Bool = false

        init(_ parent: InlineScrollingSearchField) {
            self.parent = parent
        }

        func requestFocusWhenAttached(_ tf: UITextField, retries: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self, weak tf] in
                guard let self = self, let tf = tf, self.parent.isFocused else { return }
                if tf.window != nil {
                    if !tf.isFirstResponder {
                        tf.becomeFirstResponder()
                    }
                } else if retries > 0 {
                    self.requestFocusWhenAttached(tf, retries: retries - 1)
                }
            }
        }

        @objc func textDidChange(_ sender: ScrollingInlineSearchTextField) {
            let current = sender.text ?? ""
            if parent.text != current {
                parent.text = current
            }
            DispatchQueue.main.async { [weak sender] in
                sender?.scrollCaretToVisible()
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            pendingUserFocus = true
            DispatchQueue.main.async {
                self.parent.isFocused = true
                self.pendingUserFocus = false
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            pendingUserFocus = false
            if parent.isFocused {
                DispatchQueue.main.async {
                    self.parent.isFocused = false
                }
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            textField.resignFirstResponder()
            return true
        }
    }
}
