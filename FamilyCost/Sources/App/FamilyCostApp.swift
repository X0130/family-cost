import SwiftUI

@main
struct FamilyCostApp: App {
    @StateObject private var viewModel = AppViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .task {
                    MultipeerSyncManager.shared.start()
                    await CloudKitSyncManager.shared.start()
                    viewModel.reload()
                }
        }
    }
}
