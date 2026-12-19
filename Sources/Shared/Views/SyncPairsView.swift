import SwiftUI

struct SyncPairsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager

    var allowPrivateAccess: Bool = true
    var onClose: (() -> Void)? = nil

    @State private var showAddSheet: Bool = false
    @State private var editingPair: SyncPair? = nil
    @State private var pairPendingDelete: SyncPair? = nil
    @State private var showDeleteDialog: Bool = false

    private var visiblePairs: [SyncPair] {
        syncStore.syncPairs.filter { allowPrivateAccess || $0.privacyMode == .publicFolder }
    }

    var body: some View {
        NavigationView {
            List {
                storageHeaderSection

                if syncStore.isSyncing {
                    activeSyncSection
                }

                Section(header: Text("Danh sách nguồn đồng bộ (\(visiblePairs.count))")) {
                    if visiblePairs.isEmpty {
                        VStack(alignment: .center, spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath.icloud")
                                .font(.system(size: 42))
                                .foregroundColor(.accentColor)
                            Text("Chưa có thư mục đồng bộ nào")
                                .font(.headline)
                            Text("Thêm thư mục từ máy chủ SMB (Windows/NAS/Router R3P) hoặc Google Drive. Mỗi thư mục có thể chọn chế độ Riêng tư (ẩn hoàn toàn khỏi Ảnh & Tệp của Apple) hoặc Công khai (đưa thẳng vào Ảnh của Apple).")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                showAddSheet = true
                            } label: {
                                Label("Thêm thư mục đầu tiên", systemImage: "plus.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        ForEach(visiblePairs) { pair in
                            syncPairRow(pair)
                        }
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle("Nguồn Đồng bộ SMB & Drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if let onClose = onClose {
                        Button("Đóng") {
                            onClose()
                        }
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        syncStore.syncAllEnabled()
                    } label: {
                        Label("Đồng bộ tất cả", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(syncStore.isSyncing || syncStore.syncPairs.filter(\.isEnabled).isEmpty)

                    Button {
                        showAddSheet = true
                    } label: {
                        Label("Thêm", systemImage: "plus")
                    }
                    .disabled(syncStore.isSyncing)
                }
            }
            .refreshable {
                quotaManager.refresh()
            }
            .sheet(isPresented: $showAddSheet) {
                AddEditSyncPairView(existingPair: nil, allowPrivateOption: allowPrivateAccess)
                    .environmentObject(PasscodeLockManager.shared)
            }
            .sheet(item: $editingPair) { pair in
                AddEditSyncPairView(existingPair: pair, allowPrivateOption: allowPrivateAccess)
                    .environmentObject(PasscodeLockManager.shared)
            }
            .confirmationDialog(
                "Xoá cấu hình đồng bộ \"\(pairPendingDelete?.title ?? "")\"?",
                isPresented: $showDeleteDialog,
                titleVisibility: .visible
            ) {
                Button("Chỉ xoá cấu hình (giữ lại ảnh đã tải)") {
                    if let p = pairPendingDelete {
                        syncStore.deletePair(p, removeLocalFiles: false)
                    }
                    pairPendingDelete = nil
                }
                Button("Xoá cả cấu hình và toàn bộ ảnh đã tải", role: .destructive) {
                    if let p = pairPendingDelete {
                        syncStore.deletePair(p, removeLocalFiles: true)
                    }
                    pairPendingDelete = nil
                }
                Button("Huỷ", role: .cancel) {
                    pairPendingDelete = nil
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var storageHeaderSection: some View {
        Section(header: Text("Bộ nhớ iPad")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(
                        "Trống \(StorageQuotaManager.formatBytes(quotaManager.availableBytes)) / \(StorageQuotaManager.formatBytes(quotaManager.totalCapacityBytes))",
                        systemImage: "ipad.landscape"
                    )
                    .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("Đã lưu: \(StorageQuotaManager.formatBytes(quotaManager.appSyncedBytes))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                ProgressView(value: quotaManager.usageFraction)
                    .tint(quotaManager.availableBytes < quotaManager.minimumFreeReserveBytes ? .red : .accentColor)

                HStack {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.caption)
                        .foregroundColor(.green)
                    Text("Ngưỡng bảo vệ chống đầy máy: giữ trống tối thiểu \(String(format: "%.1f", quotaManager.minimumFreeReserveGB)) GB")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var activeSyncSection: some View {
        Section(header: Text("Tiến trình đang chạy")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ProgressView()
                        .padding(.trailing, 4)
                    Text(syncStore.statusMessage)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button("Huỷ", role: .destructive) {
                        syncStore.cancelActiveSync()
                    }
                    .buttonStyle(.bordered)
                }

                if syncStore.totalSteps > 0 {
                    ProgressView(value: Double(syncStore.completedSteps), total: Double(syncStore.totalSteps))
                    Text("Đã xử lý \(syncStore.completedSteps) / \(syncStore.totalSteps) tác vụ")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func syncPairRow(_ pair: SyncPair) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Image(systemName: pair.provider.systemIcon)
                    .font(.title3)
                    .foregroundColor(pair.provider == .smb ? .orange : .blue)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(pair.title)
                            .font(.headline)

                        HStack(spacing: 3) {
                            Image(systemName: pair.privacyMode.systemIcon)
                            Text(pair.privacyMode.shortBadge)
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((pair.privacyMode == .privateVault ? Color.purple : Color.blue).opacity(0.15))
                        .foregroundColor(pair.privacyMode == .privateVault ? .purple : .blue)
                        .cornerRadius(6)

                        if !pair.isEnabled {
                            Text("Tạm tắt")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.2))
                                .cornerRadius(4)
                        }
                    }

                    Text(pair.remoteDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Text("Album: \(pair.localFolderName) • \(pair.direction.displayName)")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack(spacing: 4) {
                        let hasKey = CloakedArchiveService.shared.hasConfiguredEncryptionPassword(for: pair.id)
                        Image(systemName: hasKey ? "key.fill" : "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundColor(hasKey ? .green : .orange)
                        Text(hasKey ? "Đã có Password mã hoá riêng" : "Chưa đặt Password mã hoá riêng (bấm Sửa để đặt)")
                            .font(.caption2)
                            .foregroundColor(hasKey ? .secondary : .orange)
                    }
                }

                Spacer()

                if syncStore.activePairId == pair.id {
                    ProgressView()
                } else {
                    Button {
                        syncStore.syncSingle(pair)
                    } label: {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(syncStore.isSyncing)
                }
            }

            if let lastDate = pair.lastSyncDate {
                HStack(spacing: 6) {
                    Image(systemName: (pair.lastSyncSucceeded ?? true) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor((pair.lastSyncSucceeded ?? true) ? .green : .orange)
                        .font(.caption)
                    Text("\(lastDate.formatted(date: .abbreviated, time: .shortened)): \(pair.lastSyncSummary ?? "")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 16) {
                Button {
                    editingPair = pair
                } label: {
                    Label("Sửa / Đổi Riêng tư", systemImage: "slider.horizontal.3")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(syncStore.isSyncing)

                if pair.privacyMode == .publicFolder && pair.exportPublicToApplePhotos {
                    Button {
                        syncStore.importExistingLocalFilesToPhotos(pair)
                    } label: {
                        Label("Đưa vào Ảnh Apple", systemImage: "photo.on.rectangle.angled")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .disabled(syncStore.isSyncing)
                }

                Spacer()

                Button(role: .destructive) {
                    pairPendingDelete = pair
                    showDeleteDialog = true
                } label: {
                    Label("Xoá", systemImage: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(syncStore.isSyncing)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 6)
    }
}
