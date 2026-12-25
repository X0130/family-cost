import SwiftUI

@main
struct FamilyCostApp: App {
    @StateObject private var viewModel = AppViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            if let failure = DatabaseManager.shared.startupError {
                RecoveryScreen(failure: failure)
            } else {
                ContentView()
                .environmentObject(viewModel)
                .task {
                    let mode = RemoteCloudSyncManager.shared.loadConfig().syncMode
                    RemoteCloudSyncManager.shared.applyTransportLifecycle(for: mode)
                    await CloudKitSyncManager.shared.start()
                    await RemoteCloudSyncManager.shared.syncNow(reason: "启动同步")
                    viewModel.reload()
                    viewModel.startForegroundAutoSync()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        let mode = RemoteCloudSyncManager.shared.loadConfig().syncMode
                        RemoteCloudSyncManager.shared.applyTransportLifecycle(for: mode)
                        Task {
                            await RemoteCloudSyncManager.shared.syncNow(reason: "切回前台")
                            viewModel.reload()
                        }
                    }
                }
            }
        }
    }
}


private struct RecoveryScreen: View {
    let failure: String
    @State private var message = ""
    @State private var selected: URL?
    var body: some View {
        List {
            Section("账本未打开，已暂停同步") {
                Text(failure)
                Text("可先检查可用空间并重启。选择快照会创建独立副本，原文件保留。")
                Text(message)
            }
            ForEach((try? DatabaseManager.snapshots()) ?? [], id: \.self) { url in
                Button(url.lastPathComponent) { selected = url }
                ShareLink(item: url, label: { Text("导出快照（含个人账单）") })
            }
        }.confirmationDialog("切换到此快照？该时间之后的数据需另行核对。", isPresented: Binding(get: { selected != nil }, set: { _ in })) {
            Button("恢复到新副本") {
                guard let url = selected else { return }
                defer { selected = nil }
                do {
                    try DatabaseManager.shared.prepareRecovery(url)
                    message = "已创建恢复副本，请完全退出并重新打开应用"
                } catch { message = error.localizedDescription }
            }
            Button("取消", role: .cancel) { selected = nil }
        }
    }
}