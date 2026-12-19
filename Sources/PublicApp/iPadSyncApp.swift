import SwiftUI

@main
struct iPadSyncApp: App {
    @StateObject private var syncStore = SyncStore.shared
    @StateObject private var quotaManager = StorageQuotaManager.shared
    @StateObject private var googleAuth = GoogleOAuthService.shared
    @StateObject private var lockManager = PasscodeLockManager.shared
    @StateObject private var mediaIndexer = MediaGalleryIndexer.shared

    @Environment(\.scenePhase) private var scenePhase
    @State private var didTriggerAutoSyncAfterUnlock = false

    var body: some Scene {
        WindowGroup {
            ZStack {
                if !lockManager.isLocked && lockManager.isPasscodeSet {
                    ApplePhotosMainView()
                        .environmentObject(syncStore)
                        .environmentObject(quotaManager)
                        .environmentObject(googleAuth)
                        .environmentObject(lockManager)
                        .environmentObject(mediaIndexer)
                        .onAppear {
                            quotaManager.refresh()
                            mediaIndexer.reloadLibrary()
                            if !didTriggerAutoSyncAfterUnlock {
                                didTriggerAutoSyncAfterUnlock = true
                                if syncStore.autoSyncOnLaunch {
                                    // Only auto-sync Public library on initial Tier-2 unlock so Private Vault names are never scanned or exposed!
                                    syncStore.syncEnabled(for: .publicFolder)
                                }
                            }
                        }
                } else {
                    PasscodeGateView()
                        .environmentObject(lockManager)
                }

                if lockManager.showPrivacyShield {
                    PrivacyAppSwitcherShieldView()
                        .transition(.opacity)
                        .zIndex(999)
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
