import SwiftUI

struct UpdateCheckSectionView: View {
    @StateObject private var updater = GitHubUpdateService.shared
    @State private var showShareIPA: Bool = false

    var body: some View {
        Section(
            header: Text("Cập nhật ứng dụng từ GitHub"),
            footer: Text("Kiểm tra bản phát hành mới nhất từ github.com/\(GitHubUpdateService.repoOwner)/\(GitHubUpdateService.repoName). Hỗ trợ cài trực tiếp trên iPad qua SideStore / AltStore / TrollStore hoặc tải file \(VaultStorageConfig.githubAssetName) về máy.")
        ) {
            HStack {
                Text("Phiên bản đang cài")
                Spacer()
                Text("v\(updater.currentVersionString)")
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
            }

            if let release = updater.latestRelease {
                HStack {
                    Text("Bản mới nhất trên GitHub")
                    Spacer()
                    Text(release.tag_name)
                        .fontWeight(.bold)
                        .foregroundColor(updater.hasNewerVersion ? .green : .secondary)
                }
            }

            Button {
                Task { await updater.checkForUpdates() }
            } label: {
                HStack {
                    if updater.isChecking {
                        ProgressView()
                            .padding(.trailing, 4)
                    } else {
                        Image(systemName: "arrow.down.app.fill")
                    }
                    Text(updater.isChecking ? "Đang kiểm tra trên GitHub..." : "Check Update (Kiểm tra bản mới)")
                        .fontWeight(.medium)
                }
            }
            .disabled(updater.isChecking || updater.isDownloadingIPA)

            if let msg = updater.lastCheckMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundColor(updater.hasNewerVersion ? .green : .secondary)
            }

            if let release = updater.latestRelease, let notes = release.body, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nội dung bản phát hành (\(release.tag_name)):")
                        .font(.caption.weight(.semibold))
                    Text(notes)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(6)
                }
                .padding(.vertical, 2)
            }

            if updater.matchingAsset != nil {
                Group {
                    Button {
                        updater.installViaSideStore()
                    } label: {
                        Label("Cài cập nhật trực tiếp qua SideStore", systemImage: "bolt.horizontal.circle.fill")
                    }

                    Button {
                        updater.installViaAltStore()
                    } label: {
                        Label("Cài cập nhật trực tiếp qua AltStore", systemImage: "iphone.and.arrow.forward")
                    }

                    if updater.supportsTrollStore {
                        Button {
                            updater.installViaTrollStore()
                        } label: {
                            Label("Cài trực tiếp qua TrollStore (iPadOS 15–17.0)", systemImage: "checkmark.seal.fill")
                        }
                    }

                    Button {
                        Task { await updater.downloadIPAToDevice() }
                    } label: {
                        HStack {
                            if updater.isDownloadingIPA {
                                ProgressView().padding(.trailing, 4)
                            }
                            Label(
                                updater.isDownloadingIPA ? "Đang tải \(VaultStorageConfig.githubAssetName)..." : "Tải file \(VaultStorageConfig.githubAssetName) về iPad",
                                systemImage: "arrow.down.doc.fill"
                            )
                        }
                    }
                    .disabled(updater.isDownloadingIPA)

                    if let localIPA = updater.downloadedLocalIPAURL {
                        Button {
                            showShareIPA = true
                        } label: {
                            Label("Mở / Chia sẻ \(localIPA.lastPathComponent) sang app cài đặt", systemImage: "square.and.arrow.up")
                        }
                        .sheet(isPresented: $showShareIPA) {
                            ActivityShareSheet(items: [localIPA])
                        }
                    }

                    Button {
                        updater.openGitHubReleaseInSafari()
                    } label: {
                        Label("Mở trang tải trên trình duyệt Safari", systemImage: "safari")
                    }
                }
            }
        }
    }
}
