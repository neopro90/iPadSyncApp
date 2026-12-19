import SwiftUI

struct LocalDiskNode: Identifiable {
    var id: String { url.path }
    let name: String
    let url: URL
    let isDirectory: Bool
    let size: Int64
    let modifiedDate: Date?
}

struct PreviewableFileItem: Identifiable {
    var id: String { url.path }
    let url: URL
}

struct LocalFileBrowserView: View {
    @EnvironmentObject private var quotaManager: StorageQuotaManager
    @EnvironmentObject private var syncStore: SyncStore

    private let rootDocsURL: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    var body: some View {
        NavigationView {
            DirectoryContentListView(
                directoryURL: rootDocsURL,
                title: "Trên iPad của tôi (iPadSync)",
                isRoot: true
            )
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

struct DirectoryContentListView: View {
    @EnvironmentObject private var quotaManager: StorageQuotaManager

    let directoryURL: URL
    let title: String
    let isRoot: Bool

    @State private var items: [LocalDiskNode] = []
    @State private var searchText: String = ""
    @State private var previewItem: PreviewableFileItem? = nil
    @State private var shareItem: PreviewableFileItem? = nil
    @State private var showImportPicker: Bool = false

    @State private var showNewFolderAlert: Bool = false
    @State private var newFolderName: String = ""

    @State private var showNewNoteAlert: Bool = false
    @State private var newNoteTitle: String = ""
    @State private var newNoteContent: String = ""

    private var filteredItems: [LocalDiskNode] {
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return items
        }
        let q = searchText.lowercased()
        return items.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if isRoot {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(.blue)
                        Text("Toàn bộ tệp tại đây cũng nằm trong ứng dụng Tệp (Files) -> Trên iPad của tôi -> iPadSync. Mọi tệp bạn thêm, sửa hoặc xoá sẽ được đồng bộ 2 chiều ở lần Sync tiếp theo.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Section(header: Text("Danh sách mục (\(filteredItems.count))")) {
                if filteredItems.isEmpty {
                    Text("Thư mục đang trống.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(filteredItems) { node in
                        if node.isDirectory {
                            NavigationLink(
                                destination: DirectoryContentListView(
                                    directoryURL: node.url,
                                    title: node.name,
                                    isRoot: false
                                )
                            ) {
                                nodeRow(node)
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteNode(node)
                                } label: {
                                    Label("Xoá thư mục", systemImage: "trash")
                                }
                            }
                        } else {
                            Button {
                                previewItem = PreviewableFileItem(url: node.url)
                            } label: {
                                nodeRow(node)
                            }
                            .contextMenu {
                                Button {
                                    previewItem = PreviewableFileItem(url: node.url)
                                } label: {
                                    Label("Xem nhanh (QuickLook)", systemImage: "eye")
                                }
                                Button {
                                    shareItem = PreviewableFileItem(url: node.url)
                                } label: {
                                    Label("Chia sẻ / Mở bằng ứng dụng khác", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) {
                                    deleteNode(node)
                                } label: {
                                    Label("Xoá tệp", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .onDelete(perform: deleteOffsets)
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .searchable(text: $searchText, prompt: "Tìm tệp hoặc thư mục")
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    showImportPicker = true
                } label: {
                    Label("Nhập tệp", systemImage: "square.and.arrow.down")
                }

                Menu {
                    Button {
                        newFolderName = ""
                        showNewFolderAlert = true
                    } label: {
                        Label("Tạo thư mục mới", systemImage: "folder.badge.plus")
                    }

                    Button {
                        newNoteTitle = "Ghi_chu_\(Int(Date().timeIntervalSince1970)).txt"
                        newNoteContent = ""
                        showNewNoteAlert = true
                    } label: {
                        Label("Tạo tệp văn bản nhanh (.txt)", systemImage: "doc.badge.plus")
                    }

                    Button {
                        reloadItems()
                    } label: {
                        Label("Làm mới danh sách", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .refreshable {
            reloadItems()
        }
        .onAppear {
            reloadItems()
        }
        .sheet(item: $previewItem) { item in
            QuickLookPreviewSheet(fileURL: item.url)
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showImportPicker) {
            DocumentImportPicker(destinationFolderURL: directoryURL) {
                reloadItems()
                quotaManager.refresh()
            }
        }
        .sheet(isPresented: $showNewFolderAlert) {
            NavigationView {
                Form {
                    Section(header: Text("Tên thư mục mới")) {
                        TextField("Ví dụ: Tai_lieu_moi", text: $newFolderName)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                }
                .navigationTitle("Tạo thư mục mới")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Huỷ") { showNewFolderAlert = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Tạo") {
                            createSubfolder()
                            showNewFolderAlert = false
                        }
                        .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
        .sheet(isPresented: $showNewNoteAlert) {
            NavigationView {
                Form {
                    Section(header: Text("Tên tệp (.txt)")) {
                        TextField("Ghi_chu.txt", text: $newNoteTitle)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                    Section(header: Text("Nội dung")) {
                        TextEditor(text: $newNoteContent)
                            .frame(minHeight: 180)
                    }
                }
                .navigationTitle("Tạo tệp văn bản")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Huỷ") { showNewNoteAlert = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Lưu tệp") {
                            createQuickTextFile()
                            showNewNoteAlert = false
                        }
                    }
                }
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
    }

    private func nodeRow(_ node: LocalDiskNode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconForNode(node))
                .font(.title3)
                .foregroundColor(node.isDirectory ? .accentColor : .secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(node.name)
                    .font(.body)
                    .foregroundColor(.primary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    if !node.isDirectory {
                        Text(StorageQuotaManager.formatBytes(node.size))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let mod = node.modifiedDate {
                        Text(mod.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func iconForNode(_ node: LocalDiskNode) -> String {
        if node.isDirectory { return "folder.fill" }
        let ext = node.url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "gif", "webp", "heic":
            return "photo"
        case "mp4", "mov", "mkv", "avi", "m4v":
            return "film"
        case "mp3", "m4a", "wav", "flac":
            return "music.note"
        case "pdf":
            return "doc.richtext"
        case "zip", "rar", "7z", "tar", "gz":
            return "doc.zipper"
        default:
            return "doc.text"
        }
    }

    private func reloadItems() {
        if !FileManager.default.fileExists(atPath: directoryURL.path) {
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            items = []
            return
        }

        var loaded: [LocalDiskNode] = []
        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let isDir = vals?.isDirectory ?? false
            let size = Int64(vals?.fileSize ?? 0)
            loaded.append(
                LocalDiskNode(
                    name: url.lastPathComponent,
                    url: url,
                    isDirectory: isDir,
                    size: size,
                    modifiedDate: vals?.contentModificationDate
                )
            )
        }

        items = loaded.sorted { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory && !b.isDirectory
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func createSubfolder() {
        let sanitized = SyncPair.sanitizeFolderName(newFolderName)
        guard !sanitized.isEmpty else { return }
        let target = directoryURL.appendingPathComponent(sanitized, isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        reloadItems()
    }

    private func createQuickTextFile() {
        var name = SyncPair.sanitizeFolderName(newNoteTitle)
        if !name.lowercased().hasSuffix(".txt") {
            name += ".txt"
        }
        let target = directoryURL.appendingPathComponent(name)
        try? newNoteContent.data(using: .utf8)?.write(to: target, options: .atomic)
        reloadItems()
        quotaManager.refresh()
    }

    private func deleteOffsets(_ offsets: IndexSet) {
        for idx in offsets {
            let node = filteredItems[idx]
            deleteNode(node)
        }
    }

    private func deleteNode(_ node: LocalDiskNode) {
        try? FileManager.default.removeItem(at: node.url)
        reloadItems()
        quotaManager.refresh()
    }
}
