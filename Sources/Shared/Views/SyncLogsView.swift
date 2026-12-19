import SwiftUI

struct SyncLogsView: View {
    @EnvironmentObject private var syncStore: SyncStore

    var body: some View {
        NavigationView {
            List {
                if syncStore.syncLogs.isEmpty {
                    Text("Chưa có lịch sử phiên đồng bộ nào.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(syncStore.syncLogs) { run in
                        NavigationLink(destination: SyncRunDetailView(record: run)) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Image(systemName: run.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundColor(run.succeeded ? .green : .orange)
                                    Text(run.pairTitle)
                                        .font(.headline)
                                    Spacer()
                                    Text(run.provider.shortName)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .cornerRadius(4)
                                }

                                Text(run.summaryMessage)
                                    .font(.subheadline)
                                    .foregroundColor(.primary)

                                Text("\(run.finishedAt.formatted(date: .abbreviated, time: .standard)) • Tải về \(StorageQuotaManager.formatBytes(run.bytesDownloaded)) • Đẩy lên \(StorageQuotaManager.formatBytes(run.bytesUploaded))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle("Nhật ký đồng bộ")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !syncStore.syncLogs.isEmpty {
                        Button("Xoá nhật ký", role: .destructive) {
                            syncStore.clearLogs()
                        }
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

struct SyncRunDetailView: View {
    let record: SyncRunRecord

    var body: some View {
        List {
            Section(header: Text("Tổng quan")) {
                HStack {
                    Text("Thư mục")
                    Spacer()
                    Text(record.pairTitle).foregroundColor(.secondary)
                }
                HStack {
                    Text("Thời gian")
                    Spacer()
                    Text(record.startedAt.formatted(date: .abbreviated, time: .standard)).foregroundColor(.secondary)
                }
                HStack {
                    Text("Tải về / Đẩy lên / Xoá")
                    Spacer()
                    Text("\(record.downloadedCount) / \(record.uploadedCount) / \(record.deletedCount)").foregroundColor(.secondary)
                }
                HStack {
                    Text("Kết quả")
                    Spacer()
                    Text(record.summaryMessage).foregroundColor(record.succeeded ? .green : .orange)
                }
            }

            Section(header: Text("Chi tiết từng tệp (\(record.events.count))")) {
                if record.events.isEmpty {
                    Text("Không có thay đổi tệp nào trong phiên này.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(record.events) { ev in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: ev.action.systemIcon)
                                .foregroundColor(ev.action == .error || ev.action == .skippedQuota ? .red : .accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.relativePath)
                                    .font(.subheadline)
                                HStack {
                                    Text(ev.action.label)
                                        .font(.caption.weight(.semibold))
                                    if ev.bytesTransferred > 0 {
                                        Text("• \(StorageQuotaManager.formatBytes(ev.bytesTransferred))")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                if let detail = ev.detail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("Chi tiết phiên Sync")
    }
}
