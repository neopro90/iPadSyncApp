import SwiftUI
import UIKit

struct SMBFolderPickerView: View {
    let config: SMBConnectionConfig
    let password: String
    /// Callback: `(parentSubpath, selectedChildSubfolders)` — `selectedChildSubfolders` is empty when selecting the whole directory.
    let onSelectFolders: (String, [String]) -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var pathStack: [String] = []
    @State private var folders: [RemoteItem] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil

    // Long-press Multi-Select state
    @State private var isMultiSelectMode: Bool = false
    @State private var selectedFolderNames: Set<String> = []
    @State private var didBootstrapInitialPath: Bool = false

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
                            exitMultiSelect()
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
                        HStack(spacing: 12) {
                            Button("Thử lại") {
                                loadCurrentFolder()
                            }
                            .buttonStyle(.borderedProminent)

                            if !pathStack.isEmpty {
                                Button("Về gốc \(config.shareName)") {
                                    exitMultiSelect()
                                    pathStack.removeAll()
                                    loadCurrentFolder()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    Spacer()
                } else {
                    List {
                        if !isMultiSelectMode {
                            Section {
                                Button {
                                    onSelectFolders(currentSubpath, [])
                                    presentationMode.wrappedValue.dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.green)
                                        Text(currentSubpath.isEmpty ? "Đồng bộ toàn bộ Share (\(config.shareName))" : "Đồng bộ toàn bộ thư mục \(config.shareName)/\(currentSubpath)")
                                            .fontWeight(.semibold)
                                    }
                                }
                            }
                        }

                        Section(
                            header: Text("Thư mục con (\(folders.count))"),
                            footer: Text(folders.isEmpty ? "" : "Chạm để mở vào trong • Nhấn giữ để tích chọn nhiều thư mục cùng cấp.")
                        ) {
                            if folders.isEmpty {
                                Text("Không có thư mục con nào bên trong.")
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(folders) { item in
                                    let isChecked = selectedFolderNames.contains(item.name)
                                    HStack(spacing: 12) {
                                        if isMultiSelectMode {
                                            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundColor(isChecked ? .accentColor : .secondary)
                                        }

                                        Image(systemName: "folder.fill")
                                            .foregroundColor(.accentColor)

                                        Text(item.name)
                                            .foregroundColor(.primary)

                                        Spacer()

                                        if !isMultiSelectMode {
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if isMultiSelectMode {
                                            toggleSelection(item.name)
                                        } else {
                                            pathStack.append(item.name)
                                            loadCurrentFolder()
                                        }
                                    }
                                    .onLongPressGesture(minimumDuration: 0.35) {
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                        if !isMultiSelectMode {
                                            isMultiSelectMode = true
                                        }
                                        selectedFolderNames.insert(item.name)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(InsetGroupedListStyle())
                }

                if isMultiSelectMode {
                    Divider()
                    HStack(spacing: 14) {
                        Button(selectedFolderNames.count == folders.count && !folders.isEmpty ? "Bỏ chọn" : "Chọn tất cả") {
                            if selectedFolderNames.count == folders.count {
                                selectedFolderNames.removeAll()
                            } else {
                                selectedFolderNames = Set(folders.map(\.name))
                            }
                        }
                        .font(.subheadline)

                        Button("Huỷ chọn") {
                            exitMultiSelect()
                        }
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                        Spacer()

                        Button {
                            let ordered = folders.map(\.name).filter { selectedFolderNames.contains($0) }
                            onSelectFolders(currentSubpath, ordered)
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Text("Chọn (\(selectedFolderNames.count))")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedFolderNames.isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial)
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
                if !didBootstrapInitialPath {
                    didBootstrapInitialPath = true
                    let cleanSub = RemoteItem.normalizeRelativePath(config.remoteSubpath)
                    if !cleanSub.isEmpty {
                        pathStack = cleanSub.split(separator: "/").map(String.init)
                    }
                    if let preselected = config.selectedSubfolders, !preselected.isEmpty {
                        isMultiSelectMode = true
                        selectedFolderNames = Set(preselected)
                    }
                }
                loadCurrentFolder()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func toggleSelection(_ name: String) {
        if selectedFolderNames.contains(name) {
            selectedFolderNames.remove(name)
        } else {
            selectedFolderNames.insert(name)
        }
    }

    private func exitMultiSelect() {
        isMultiSelectMode = false
        selectedFolderNames.removeAll()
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

    let initialSelectedSubfolders: [GoogleDriveSubfolderTarget]
    /// Callback: `(parentFolderId, parentBreadcrumbPath, selectedChildFolders)` — `selectedChildFolders` is empty when selecting the whole directory.
    let onSelectFolders: (String, String, [GoogleDriveSubfolderTarget]) -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var crumbs: [Crumb] = [Crumb(id: "root", name: "My Drive")]
    @State private var folders: [GoogleDriveSession.DriveFileDTO] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil

    // Long-press Multi-Select state
    @State private var isMultiSelectMode: Bool = false
    @State private var selectedFolderIds: Set<String> = []

    init(
        initialSelectedSubfolders: [GoogleDriveSubfolderTarget] = [],
        onSelectFolders: @escaping (String, String, [GoogleDriveSubfolderTarget]) -> Void
    ) {
        self.initialSelectedSubfolders = initialSelectedSubfolders
        self.onSelectFolders = onSelectFolders
    }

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
                            exitMultiSelect()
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
                        if !isMultiSelectMode {
                            Section {
                                Button {
                                    onSelectFolders(currentCrumb.id, breadcrumbPath, [])
                                    presentationMode.wrappedValue.dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.green)
                                        Text("Đồng bộ toàn bộ thư mục này (\(currentCrumb.name))")
                                            .fontWeight(.semibold)
                                    }
                                }
                            }
                        }

                        Section(
                            header: Text("Thư mục con (\(folders.count))"),
                            footer: Text(folders.isEmpty ? "" : "Chạm để mở vào trong • Nhấn giữ để tích chọn nhiều thư mục cùng cấp.")
                        ) {
                            if folders.isEmpty {
                                Text("Không có thư mục con nào.")
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(folders, id: \.id) { folder in
                                    let isChecked = selectedFolderIds.contains(folder.id)
                                    HStack(spacing: 12) {
                                        if isMultiSelectMode {
                                            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundColor(isChecked ? .blue : .secondary)
                                        }

                                        Image(systemName: "folder.fill")
                                            .foregroundColor(.blue)

                                        Text(folder.name)
                                            .foregroundColor(.primary)

                                        Spacer()

                                        if !isMultiSelectMode {
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if isMultiSelectMode {
                                            toggleSelection(folder.id)
                                        } else {
                                            crumbs.append(Crumb(id: folder.id, name: folder.name))
                                            loadFolders()
                                        }
                                    }
                                    .onLongPressGesture(minimumDuration: 0.35) {
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                        if !isMultiSelectMode {
                                            isMultiSelectMode = true
                                        }
                                        selectedFolderIds.insert(folder.id)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(InsetGroupedListStyle())
                }

                if isMultiSelectMode {
                    Divider()
                    HStack(spacing: 14) {
                        Button(selectedFolderIds.count == folders.count && !folders.isEmpty ? "Bỏ chọn" : "Chọn tất cả") {
                            if selectedFolderIds.count == folders.count {
                                selectedFolderIds.removeAll()
                            } else {
                                selectedFolderIds = Set(folders.map(\.id))
                            }
                        }
                        .font(.subheadline)

                        Button("Huỷ chọn") {
                            exitMultiSelect()
                        }
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                        Spacer()

                        Button {
                            let targets = folders
                                .filter { selectedFolderIds.contains($0.id) }
                                .map { GoogleDriveSubfolderTarget(folderId: $0.id, folderName: $0.name) }
                            onSelectFolders(currentCrumb.id, breadcrumbPath, targets)
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Text("Chọn (\(selectedFolderIds.count))")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedFolderIds.isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial)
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

    private func toggleSelection(_ id: String) {
        if selectedFolderIds.contains(id) {
            selectedFolderIds.remove(id)
        } else {
            selectedFolderIds.insert(id)
        }
    }

    private func exitMultiSelect() {
        isMultiSelectMode = false
        selectedFolderIds.removeAll()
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
                    let preIds = Set(self.initialSelectedSubfolders.map(\.folderId))
                    let matchingHere = sorted.map(\.id).filter { preIds.contains($0) }
                    if !matchingHere.isEmpty {
                        self.isMultiSelectMode = true
                        self.selectedFolderIds = Set(matchingHere)
                    }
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
