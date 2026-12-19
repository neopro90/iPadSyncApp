import SwiftUI

struct SMBFolderPickerView: View {
    let config: SMBConnectionConfig
    let password: String
    let onSelectSubpath: (String) -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var pathStack: [String] = []
    @State private var folders: [RemoteItem] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil

    private var currentSubpath: String {
        pathStack.joined(separator: "/")
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "folder.fill")
                        .foregroundColor(.accentColor)
                    Text(currentSubpath.isEmpty ? "\\\\\(config.host)\\\(config.shareName)\\ (Gốc)" : "\\\\\(config.host)\\\(config.shareName)\\\(currentSubpath)")
                        .font(.footnote)
                        .lineLimit(2)
                    Spacer()
                    if !pathStack.isEmpty {
                        Button("Lên 1 cấp") {
                            _ = pathStack.popLast()
                            loadCurrentFolder()
                        }
                        .font(.footnote)
                    }
                }
                .padding()
                .background(Color(UIColor.secondarySystemBackground))

                if isLoading {
                    Spacer()
                    ProgressView("Đang đọc thư mục SMB...")
                    Spacer()
                } else if let err = errorMessage {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundColor(.orange)
                        Text(err)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("Thử lại") {
                            loadCurrentFolder()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                } else {
                    List {
                        Section {
                            Button {
                                onSelectSubpath(currentSubpath)
                                presentationMode.wrappedValue.dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                    Text(currentSubpath.isEmpty ? "Chọn toàn bộ Share (\(config.shareName))" : "Chọn thư mục này (\(currentSubpath))")
                                        .fontWeight(.semibold)
                                }
                            }
                        }

                        Section(header: Text("Thư mục con (\(folders.count))")) {
                            if folders.isEmpty {
                                Text("Không có thư mục con nào bên trong.")
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(folders) { item in
                                    Button {
                                        pathStack.append(item.name)
                                        loadCurrentFolder()
                                    } label: {
                                        HStack {
                                            Image(systemName: "folder")
                                                .foregroundColor(.accentColor)
                                            Text(item.name)
                                                .foregroundColor(.primary)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(InsetGroupedListStyle())
                }
            }
            .navigationTitle("Chọn thư mục SMB")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                loadCurrentFolder()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func loadCurrentFolder() {
        isLoading = true
        errorMessage = nil
        let subpath = currentSubpath
        Task {
            do {
                let list = try await SMBClientService.listSubfolders(
                    config: config,
                    password: password,
                    subpath: subpath
                )
                await MainActor.run {
                    self.folders = list
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }
}

struct GoogleDriveFolderPickerView: View {
    struct Crumb: Equatable {
        let id: String
        let name: String
    }

    let onSelectFolder: (String, String) -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var crumbs: [Crumb] = [Crumb(id: "root", name: "My Drive")]
    @State private var folders: [GoogleDriveSession.DriveFileDTO] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil

    private var currentCrumb: Crumb {
        crumbs.last ?? Crumb(id: "root", name: "My Drive")
    }

    private var breadcrumbPath: String {
        crumbs.map(\.name).joined(separator: " / ")
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "icloud.fill")
                        .foregroundColor(.blue)
                    Text(breadcrumbPath)
                        .font(.footnote)
                        .lineLimit(2)
                    Spacer()
                    if crumbs.count > 1 {
                        Button("Lên 1 cấp") {
                            _ = crumbs.popLast()
                            loadFolders()
                        }
                        .font(.footnote)
                    }
                }
                .padding()
                .background(Color(UIColor.secondarySystemBackground))

                if isLoading {
                    Spacer()
                    ProgressView("Đang tải thư mục Google Drive...")
                    Spacer()
                } else if let err = errorMessage {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundColor(.orange)
                        Text(err)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("Thử lại") {
                            loadFolders()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                } else {
                    List {
                        Section {
                            Button {
                                onSelectFolder(currentCrumb.id, breadcrumbPath)
                                presentationMode.wrappedValue.dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                    Text("Chọn thư mục này (\(currentCrumb.name))")
                                        .fontWeight(.semibold)
                                }
                            }
                        }

                        Section(header: Text("Thư mục con (\(folders.count))")) {
                            if folders.isEmpty {
                                Text("Không có thư mục con nào.")
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(folders, id: \.id) { folder in
                                    Button {
                                        crumbs.append(Crumb(id: folder.id, name: folder.name))
                                        loadFolders()
                                    } label: {
                                        HStack {
                                            Image(systemName: "folder.fill")
                                                .foregroundColor(.blue)
                                            Text(folder.name)
                                                .foregroundColor(.primary)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(InsetGroupedListStyle())
                }
            }
            .navigationTitle("Chọn thư mục Google Drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                loadFolders()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func loadFolders() {
        isLoading = true
        errorMessage = nil
        let targetId = currentCrumb.id
        Task {
            do {
                let session = GoogleDriveSession(rootFolderId: targetId)
                let children = try await session.listChildren(folderId: targetId, foldersOnly: true)
                let sorted = children.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                await MainActor.run {
                    self.folders = sorted
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }
}
