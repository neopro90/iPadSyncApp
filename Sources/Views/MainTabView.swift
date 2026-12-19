import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var syncStore: SyncStore

    var body: some View {
        TabView {
            SyncPairsView()
                .tabItem {
                    Label("Đồng bộ", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                }

            LocalFileBrowserView()
                .tabItem {
                    Label("Tệp trên iPad", systemImage: "folder.fill")
                }

            SyncLogsView()
                .tabItem {
                    Label("Nhật ký", systemImage: "clock.arrow.circlepath")
                }

            SettingsView()
                .tabItem {
                    Label("Cài đặt", systemImage: "gearshape.fill")
                }
        }
    }
}
