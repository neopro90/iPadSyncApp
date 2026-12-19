import SwiftUI

@main
struct iPadSyncApp: App {
    @StateObject private var syncStore = SyncStore.shared
    @StateObject private var quotaManager = StorageQuotaManager.shared
    @StateObject private var googleAuth = GoogleOAuthService.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var didTriggerLaunchSync = false

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(syncStore)
                .environmentObject(quotaManager)
                .environmentObject(googleAuth)
                .onAppear {
                    quotaManager.refresh()
                    if !didTriggerLaunchSync {
                        didTriggerLaunchSync = true
                        if syncStore.autoSyncOnLaunch {
                            syncStore.syncAllEnabled()
                        }
                    }
                }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .active {
                        quotaManager.refresh()
                    }
                }
        }
    }
}
