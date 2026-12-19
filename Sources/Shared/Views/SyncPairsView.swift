import SwiftUI

struct SyncPairsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager

    let scopeMode: SyncPrivacyMode
    var onRequestAddPair: (() -> Void)? = nil

    @State private var showLocalAddSheet: Bool = false
    @State private var editingPair: SyncPair? = nil
    @State private var pairPendingDelete: SyncPair? = nil
    @State private var showDeleteDialog: Bool = false

    private var isPrivateScope: Bool {
        scopeMode == .privateVault
    }

    private var visiblePairs: [SyncPair] {
        syncStore.syncPairs.filter { $0.privacyMode == scopeMode }
    }

    private var scopeSyncState: TabSyncRuntimeState {
        syncStore.syncState(for: scopeMode)
    }

    private var shouldShowActiveSyncProgress: Bool {
        scopeSyncState.isSyncing
    }

    private func triggerAddPair() {
        if let onRequestAddPair = onRequestAddPair {
            onRequestAddPair()
        } else {
            showLocalAddSheet = true
        }
    }

    var body: some View {
        List {
            storageHeaderSection

            if shouldShowActiveSyncProgress {
                activeSyncSection
            }

            Section(
                header: Text(
                    isPrivateScope
                    ? "Nguồn đồng bộ Tab Riêng tư • Mã hoá (\(visiblePairs.count))"
                    : "Nguồn đồng bộ Tab Thư viện • Công khai (\(visiblePairs.count))"
                )
            ) {
                Button {
                    triggerAddPair()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundColor(isPrivateScope ? .purple : .accentColor)
                        Text(
                            isPrivateScope
                            ? "Thêm thư mục Riêng tư (SMB hoặc Google Drive)..."
                            : "Thêm thư mục Công khai (SMB hoặc Google Drive)..."
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isPrivateScope ? .purple : .accentColor)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .disabled(scopeSyncState.isSyncing)

                if visiblePairs.isEmpty {
                    VStack(alignment: .center, spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath.icloud")
                            .font(.system(size: 38))
                            .foregroundColor(.secondary.opacity(0.65))
                        Text("Chưa có thư mục đồng bộ nào")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else {
                    ForEach(visiblePairs) { pair in
                        syncPairRow(pair)
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .refreshable {
            quotaManager.refresh()
        }
        .sheet(isPresented: $showLocalAddSheet) {
            AddEditSyncPairView(existingPair: nil, scopeMode: scopeMode)
                .environmentObject(syncStore)
                .environmentObject(GoogleOAuthService.shared)
                .environmentObject(PasscodeLockManager.shared)
        }
        .sheet(item: $editingPair) { pair in
            AddEditSyncPairView(existingPair: pair, scopeMode: scopeMode)
                .environmentObject(syncStore)
                .environmentObject(GoogleOAuthService.shared)
                .environmentObject(PasscodeLockManager.shared)
        }
        .alert(
            "Xoá cấu hình \"\(pairPendingDelete?.displayScanTarget ?? "")\"?",
            isPresented: $showDeleteDialog
        ) {
            Button("Chỉ xoá cấu hình (giữ lại ảnh đã tải)") {
                if let p = pairPendingDelete {
                    syncStore.deletePair(p, removeLocalFiles: false)
                }
                pairPendingDelete = nil
            }
            Button("Xoá cả cấu hình và ảnh đã tải", role: .destructive) {
                if let p = pairPendingDelete {
                    syncStore.deletePair(p, removeLocalFiles: true)
                }
                pairPendingDelete = nil
            }
            Button("Huỷ", role: .cancel) {
                pairPendingDelete = nil
            }
        } message: {
            Text("Bạn muốn giữ lại các tệp đã tải trên iPad hay xoá toàn bộ dữ liệu của thư mục này?")
        }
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
                    Text("Đã lưu (\(isPrivateScope ? "Riêng tư" : "Thư viện")): \(StorageQuotaManager.formatBytes(quotaManager.syncedBytes(for: scopeMode)))")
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
                    Text(scopeSyncState.statusMessage)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button("Huỷ", role: .destructive) {
                        syncStore.cancelActiveSync(for: scopeMode)
                    }
                    .buttonStyle(.bordered)
                }

                if scopeSyncState.totalSteps > 0 {
                    ProgressView(value: Double(scopeSyncState.completedSteps), total: Double(scopeSyncState.totalSteps))
                    Text("Đã xử lý \(scopeSyncState.completedSteps) / \(scopeSyncState.totalSteps) tác vụ")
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
                        Text(pair.displayScanTarget)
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

                if scopeSyncState.activePairId == pair.id {
                    ProgressView()
                } else {
                    Button {
                        syncStore.syncSingle(pair)
                    } label: {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(scopeSyncState.isSyncing)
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
                    Label("Chỉnh sửa cấu hình", systemImage: "slider.horizontal.3")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(scopeSyncState.isSyncing)

                if pair.privacyMode == .publicFolder && pair.exportPublicToApplePhotos {
                    Button {
                        syncStore.importExistingLocalFilesToPhotos(pair)
                    } label: {
                        Label("Đưa vào Ảnh Apple", systemImage: "photo.on.rectangle.angled")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .disabled(scopeSyncState.isSyncing)
                }

                Spacer()

                Button(role: .destructive) {
                    pairPendingDelete = pair
                    showDeleteDialog = true
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                        .foregroundColor(.red)
                        .frame(width: 30, height: 26)
                }
                .buttonStyle(.borderless)
                .disabled(scopeSyncState.isSyncing)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 6)
    }
}
