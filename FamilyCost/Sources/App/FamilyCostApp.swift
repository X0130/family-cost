import SwiftUI

@main
struct FamilyCostApp: App {
    @StateObject private var viewModel = AppViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .task {
                    await CloudKitSyncManager.shared.start()
                    await RemoteCloudSyncManager.shared.syncNow(reason: "启动同步")
                    viewModel.reload()
                    viewModel.startForegroundAutoSync()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task {
                            await RemoteCloudSyncManager.shared.syncNow(reason: "切回前台")
                            viewModel.reload()
                        }
                    }
                }
        }
    }
}
