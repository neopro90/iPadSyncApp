import SwiftUI

struct SyncPairsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager

    @State private var showAddSheet: Bool = false
    @State private var editingPair: SyncPair? = nil
    @State private var pairPendingDelete: SyncPair? = nil
    @State private var showDeleteDialog: Bool = false

    var body: some View {
        NavigationView {
            List {
                storageHeaderSection

                if syncStore.isSyncing {
                    activeSyncSection
                }

                Section(header: Text("Danh sách thư mục đồng bộ (\(syncStore.syncPairs.count))")) {
                    if syncStore.syncPairs.isEmpty {
                        VStack(alignment: .center, spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath.icloud")
                                .font(.system(size: 42))
                                .foregroundColor(.accentColor)
                            Text("Chưa có thư mục đồng bộ nào")
                                .font(.headline)
                            Text("Thêm thư mục từ máy chủ SMB (Windows/NAS/Router) hoặc Google Drive để đồng bộ 2 chiều trực tiếp về bộ nhớ Trên iPad của tôi.")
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
                        ForEach(syncStore.syncPairs) { pair in
                            syncPairRow(pair)
                        }
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle("iPadSync • SMB & Drive")
            .toolbar {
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
                AddEditSyncPairView(existingPair: nil)
            }
            .sheet(item: $editingPair) { pair in
                AddEditSyncPairView(existingPair: pair)
            }
            .confirmationDialog(
                "Xoá cấu hình đồng bộ \"\(pairPendingDelete?.title ?? "")\"?",
                isPresented: $showDeleteDialog,
                titleVisibility: .visible
            ) {
                Button("Chỉ xoá cấu hình (giữ lại file trên iPad)") {
                    if let p = pairPendingDelete {
                        syncStore.deletePair(p, removeLocalFiles: false)
                    }
                    pairPendingDelete = nil
                }
                Button("Xoá cả cấu hình và thư mục đã tải trên iPad", role: .destructive) {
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
                    Text("iPadSync: \(StorageQuotaManager.formatBytes(quotaManager.appSyncedBytes))")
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

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(pair.title)
                            .font(.headline)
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

                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.caption2)
                            .foregroundColor(.accentColor)
                        Text("Trên iPad của tôi / iPadSync / \(pair.localFolderName)")
                            .font(.caption)
                            .foregroundColor(.primary)
                        Text("• \(pair.direction.displayName)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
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

            HStack(spacing: 14) {
                Button {
                    editingPair = pair
                } label: {
                    Label("Cấu hình", systemImage: "slider.horizontal.3")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(syncStore.isSyncing)

                Button {
                    syncStore.importExistingLocalFilesToPhotos(pair)
                } label: {
                    Label("Đưa vào Ảnh", systemImage: "photo.on.rectangle.angled")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(syncStore.isSyncing)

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
