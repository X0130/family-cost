import SwiftUI
import BackgroundTasks

enum PlanRefresh {
    static let identifier = "com.x0130.familycost.plan-refresh"

    static func schedule(_ items:[RecurringItem], now:Date = Date()) {
        let scheduler = BGTaskScheduler.shared
        let month = ScheduleMath.monthIndex(now)
        let nextPlan = items.compactMap { item -> Date? in
            guard item.automaticFrom != nil, item.personal || !UserDefaults.standard.bool(forKey:"fc15_localOnly") else { return nil }
            let start = max(month,item.firstMonth ?? month)
            for index in start...(start + 12) {
                if let anchor = ScheduleMath.startOfMonth(index), let day = item.due(in:anchor), day > now { return day }
            }
            return nil
        }.min()
        let c = Calendar.current
        let skip = UserDefaults.standard.object(forKey:PocketNotifications.skipKey) as? Date
        let restoreDaily = skip.flatMap { c.isDate($0,inSameDayAs:now) ? c.dateInterval(of:.day,for:now)?.end : nil }
        let config = RemoteCloudSyncManager.shared.loadConfig()
        let expenseCheck:Date? = FamilyExpenseAlerts.enabled && config.isConfigured && config.syncMode.usesNAS
            ? now.addingTimeInterval(15 * 60) : nil
        guard let next = [nextPlan,restoreDaily,expenseCheck].compactMap({ $0 }).min() else {
            scheduler.cancel(taskRequestWithIdentifier:identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier:identifier)
        request.earliestBeginDate = next
        // iOS can deny or delay background refresh. The foreground path uses the same cursor.
        try? scheduler.submit(request)
    }
}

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

                    if lockManager.isLocked && scenePhase == .active {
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
                    await PocketReminder.shared.refresh()
                    viewModel.reload()
                    let mode = RemoteCloudSyncManager.shared.loadConfig().syncMode
                    RemoteCloudSyncManager.shared.applyTransportLifecycle(for: mode)
                    FamilyExpenseAlerts.resume()
                    await CloudKitSyncManager.shared.start()
                    await RemoteCloudSyncManager.shared.syncNow(reason: "启动同步")
                    viewModel.reload()
                    viewModel.runScheduledBills()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        lockManager.lockIfEnabled()
                        PlanRefresh.schedule(viewModel.recurringItems)
                    } else if newPhase == .active {
                        FamilyExpenseAlerts.resume()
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
                            await PocketReminder.shared.refresh()
                            await RemoteCloudSyncManager.shared.syncNow(reason: "切回前台")
                            viewModel.reload()
                            viewModel.runScheduledBills()
                        }
                    }
                }
            }
        }
        .backgroundTask(.appRefresh(PlanRefresh.identifier)) {
            await processDuePlans()
        }
    }

    @MainActor private func processDuePlans() async {
        guard DatabaseManager.shared.startupError == nil else { return }
        viewModel.reload()
        PlanRefresh.schedule(viewModel.recurringItems)
        await PocketReminder.shared.refresh()
        FamilyExpenseAlerts.resume()
        if FamilyExpenseAlerts.enabled || viewModel.recurringItems.contains(where:{ !$0.personal && $0.automaticFrom != nil }),
           !UserDefaults.standard.bool(forKey:"fc15_localOnly") {
            await RemoteCloudSyncManager.shared.syncNow(reason:"后台家庭账单核对")
        }
        guard !Task.isCancelled else { return }
        viewModel.reload()
        viewModel.runScheduledBills()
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
