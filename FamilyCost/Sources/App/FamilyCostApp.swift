import SwiftUI

enum LedgerAppearance: String, CaseIterable {
    static let key = "fc_appearance_mode_v1"
    case system, light, dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@main
struct FamilyCostApp: App {
    @AppStorage(LedgerAppearance.key) private var appearance = LedgerAppearance.system
    @UIApplicationDelegateAdaptor(ShortcutDelegate.self) private var shortcutDelegate
    @StateObject private var viewModel = AppViewModel()
    @StateObject private var lockManager = AppLockManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            if let failure = DatabaseManager.shared.startupError {
                RecoveryScreen(failure: failure)
                    .preferredColorScheme(appearance.scheme)
            } else {
                ZStack {
                    ContentView()
                        .environmentObject(viewModel)
                        .blur(radius: lockManager.isLocked ? 18 : 0)
                        .allowsHitTesting(!lockManager.isLocked)

                    if lockManager.isLocked {
                        VStack(spacing: 18) {
                            Image(systemName: "faceid")
                                .font(.system(.largeTitle, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("FamilyCost 已锁定")
                                .font(.title3.weight(.semibold))
                            if let err = lockManager.authErrorText {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 32)
                            }
                            Button("使用面容 ID 解锁") {
                                lockManager.unlock()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.ultraThinMaterial)
                        .transition(.opacity)
                    }
                }
                .preferredColorScheme(appearance.scheme)
                .onOpenURL { url in
                    if url.scheme == WidgetStore.scheme, let mode = url.host {
                        let book = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "book" }?.value
                        EntryRouter.shared.open(mode, book: book)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: lockManager.isLocked)
                .task {
                    if lockManager.isLocked {
                        lockManager.unlock()
                    }
                    viewModel.reload()
                    let mode = RemoteCloudSyncManager.shared.loadConfig().syncMode
                    RemoteCloudSyncManager.shared.applyTransportLifecycle(for: mode)
                    await CloudKitSyncManager.shared.start()
                    await RemoteCloudSyncManager.shared.syncNow(reason: "启动同步")
                    viewModel.reload()
                    viewModel.runScheduledBills()
                    viewModel.startForegroundAutoSync()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        lockManager.lockIfEnabled()
                    } else if newPhase == .active {
                        Task.detached(priority:.utility) {
                            do { try DatabaseManager.shared.checkpoint() }
                            catch { UserDefaults.standard.set(error.localizedDescription,forKey:"fc_backup_error") }
                        }
                        if WidgetStore.defaults?.bool(forKey: "newExpense") == true {
                            WidgetStore.defaults?.removeObject(forKey: "newExpense")
                            EntryRouter.shared.open("expense")
                        }
                        if lockManager.isLocked {
                            lockManager.unlock()
                        }
                        let mode = RemoteCloudSyncManager.shared.loadConfig().syncMode
                        RemoteCloudSyncManager.shared.applyTransportLifecycle(for: mode)
                        Task {
                            await RemoteCloudSyncManager.shared.syncNow(reason: "切回前台")
                            viewModel.reload()
                            viewModel.runScheduledBills()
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
                Text("请检查可用空间并重启。恢复快照时会创建副本，保留原文件。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message) }
            }
            ForEach((try? DatabaseManager.snapshots()) ?? [], id: \.self) { url in
                Button(url.lastPathComponent) {
                    do {
                        let counts = try DatabaseManager.inspectSnapshot(url)
                        message = "快照包含 " + String(counts.0) + " 笔未删除账单和 " + String(counts.1) + " 个账户"
                        selected = url
                    } catch { message = error.localizedDescription }
                }
                ShareLink(item: url, label: { Text("导出快照（含个人账单）") })
            }
        }.confirmationDialog(message + "。切换到此快照？该时间之后的数据需另行核对。", isPresented: Binding(get: { selected != nil }, set: { _ in })) {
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
