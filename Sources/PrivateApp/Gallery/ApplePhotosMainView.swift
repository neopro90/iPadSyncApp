import SwiftUI

enum PhotosPrimarySection: String, CaseIterable, Identifiable {
    case library = "Thư viện"
    case albums = "Album"
    case favorites = "Yêu thích"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .library: return "photo.fill.on.rectangle.fill"
        case .albums: return "rectangle.stack.fill"
        case .favorites: return "heart.fill"
        }
    }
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

    @State private var primarySection: PhotosPrimarySection = .library
    @State private var mediaFilter: GalleryMediaFilter = .all
    @State private var columnCount: Int = 5
    @State private var searchText: String = ""

    @State private var isSelectionMode: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var viewerPayload: FullScreenViewerPayload? = nil
    @State private var showSyncSettingsModal: Bool = false
    @State private var showBatchDeleteConfirm: Bool = false

    private var filteredLibraryItems: [VaultMediaItem] {
        let base: [VaultMediaItem]
        switch primarySection {
        case .library, .albums:
            base = indexer.allItems
        case .favorites:
            base = indexer.favoriteItems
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
            VStack(spacing: 0) {
                // Live sync progress ribbon right below header when background sync is active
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

                // Sub-bar: Section Switcher (Thư viện | Album | Yêu thích) + Media Filter
                HStack(spacing: 12) {
                    Picker("Chế độ xem", selection: $primarySection) {
                        ForEach(PhotosPrimarySection.allCases) { sec in
                            Text(sec.rawValue).tag(sec)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(maxWidth: 340)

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

                // Main Content Area
                if primarySection == .albums {
                    albumsGridView
                } else {
                    PhotoGridContentView(
                        items: filteredLibraryItems,
                        columnCount: columnCount,
                        isSelectionMode: isSelectionMode,
                        selectedKeys: $selectedKeys,
                        emptyTitle: primarySection == .favorites ? "Chưa có ảnh Yêu thích" : "Chưa có Ảnh hoặc Video nào",
                        emptySubtitle: "Bấm nút Cài đặt (⚙️) nhỏ ở góc trên bên phải để thêm thư mục đồng bộ từ SMB hoặc Google Drive.",
                        onOpenSettings: { showSyncSettingsModal = true },
                        onTapItem: { tappedList, idx in
                            viewerPayload = FullScreenViewerPayload(items: tappedList, startIndex: idx)
                        }
                    )
                }

                // Multi-select Bottom Action Bar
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
            .navigationTitle(primarySection.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Tìm ảnh, video hoặc tên Album")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    Button {
                        lockManager.lockImmediately()
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.subheadline)
                    }
                    .help("Khoá ngay lập tức")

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

                    // Small corner Settings button to configure SMB / Google Drive Sync & Security!
                    Button {
                        showSyncSettingsModal = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.subheadline)
                    }
                }
            }
            .fullScreenCover(item: $viewerPayload) { payload in
                FullScreenMediaPagerView(items: payload.items, currentIndex: payload.startIndex)
                    .environmentObject(indexer)
            }
            .sheet(isPresented: $showSyncSettingsModal) {
                SyncAndSettingsConsoleView()
                    .environmentObject(syncStore)
                    .environmentObject(indexer)
                    .environmentObject(lockManager)
                    .environmentObject(StorageQuotaManager.shared)
                    .environmentObject(GoogleOAuthService.shared)
            }
            .confirmationDialog(
                "Xoá \(selectedKeys.count) mục đã chọn khỏi iPad?",
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Xoá \(selectedKeys.count) mục", role: .destructive) {
                    let targets = indexer.allItems.filter { selectedKeys.contains($0.storageKey) }
                    indexer.deleteItems(targets)
                    selectedKeys.removeAll()
                    isSelectionMode = false
                }
                Button("Huỷ", role: .cancel) {}
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var albumsGridView: some View {
        ScrollView {
            if indexer.albums.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "rectangle.stack.badge.plus")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("Chưa có Album nào")
                        .font(.title3.weight(.semibold))
                    Text("Bấm nút ⚙️ nhỏ ở góc trên phải để thiết lập thư mục đồng bộ SMB hoặc Google Drive.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    Button {
                        showSyncSettingsModal = true
                    } label: {
                        Label("Mở Cài đặt Đồng bộ", systemImage: "gearshape.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 90)
            } else {
                let cols = [GridItem(.adaptive(minimum: 175, maximum: 230), spacing: 18)]
                LazyVGrid(columns: cols, spacing: 20) {
                    ForEach(indexer.albums.filter {
                        searchText.isEmpty || $0.title.lowercased().contains(searchText.lowercased())
                    }) { album in
                        NavigationLink(
                            destination: AlbumDetailGridView(
                                album: album,
                                columnCount: columnCount
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topLeading) {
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
                                }

                                HStack(spacing: 4) {
                                    Text(album.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: album.isPrivate ? "lock.fill" : "globe")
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
    let emptySubtitle: String
    let onOpenSettings: (() -> Void)?
    let onTapItem: ([VaultMediaItem], Int) -> Void

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 2), count: max(2, columnCount))
    }

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 50))
                        .foregroundColor(.secondary)
                    Text(emptyTitle)
                        .font(.title3.weight(.semibold))
                    Text(emptySubtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)

                    if let onOpenSettings = onOpenSettings {
                        Button(action: onOpenSettings) {
                            Label("Cấu hình Đồng bộ (⚙️)", systemImage: "gearshape.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 90)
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
        indexer.albums.first(where: { $0.id == album.id })?.items ?? album.items
    }

    var body: some View {
        VStack(spacing: 0) {
            PhotoGridContentView(
                items: liveItems,
                columnCount: columnCount,
                isSelectionMode: isSelectionMode,
                selectedKeys: $selectedKeys,
                emptyTitle: "Album trống",
                emptySubtitle: "Không còn ảnh hoặc video trong Album này.",
                onOpenSettings: nil,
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
