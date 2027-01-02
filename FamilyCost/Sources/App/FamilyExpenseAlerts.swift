import SwiftUI
import UserNotifications

// Local delivery on each member's device, after the ledger write or merge commits.
// No notification text, merchant, payer, card details or amounts enter the payload.
enum FamilyExpenseAlerts {
    static let key = "fc_family_notice_alerts"
    static let prefix = "fc-expense."
    private static let startKey = "fc_family_notice_since"
    static var enabled:Bool {
        (UserDefaults.standard.object(forKey:key) as? Bool ?? true) &&
        !UserDefaults.standard.bool(forKey:"fc15_localOnly")
    }

    static func startIfNeeded(reset:Bool = false) {
        let prefs = UserDefaults.standard
        if reset || prefs.double(forKey:startKey) == 0 {
            prefs.set(Date().timeIntervalSince1970.rounded(.down),forKey:startKey)
        }
    }

    static func qualifies(_ row:TransactionRecord) -> Bool {
        guard row.isFamilyBill, row.type == .expense, row.amountCents > 0, row.includedInReceipt,
              !row.needsReview else { return false }
        return row.isBankNotice || (row.id.hasPrefix(PocketWire.billPrefix) && row.pocketCheckedAt != nil)
    }

    static func recent(_ row:TransactionRecord,since:Int64,now:Int64) -> Bool {
        let stamp = row.pocketCheckedAt.map { $0 / 1000 } ?? row.updatedAt
        return qualifies(row) && stamp >= since && stamp <= now + 300
    }

    static var since:Int64 { Int64(UserDefaults.standard.double(forKey:startKey)) }

    enum Permission:Equatable { case request, settings, allowed }
    static func permission(_ status:UNAuthorizationStatus) -> Permission {
        switch status {
        case .notDetermined: return .request
        case .denied: return .settings
        case .authorized,.provisional,.ephemeral: return .allowed
        @unknown default: return .settings
        }
    }

    static func resume() {
        guard enabled else { return }
        Task { await ExpenseDelivery.shared.drain() }
    }

    // The same worker is used by the simulator with a failing notification sink.
    static func sendPending(_ db:DatabaseManager, known:Set<String>,
                            send:(String,Bool) async throws -> Void) async throws {
        var failed = false
        for id in try db.pendingExpenseAlerts() {
            try Task.checkCancellation()
            do {
                if !known.contains(prefix + id), let live = try db.transaction(id:id), qualifies(live) {
                    try await send(id,live.isBankNotice)
                }
                try db.acknowledgeExpense(id)
            } catch { failed = true }
        }
        if failed { throw LedgerError("部分提醒将稍后重试") }
    }
}

private actor ExpenseDelivery {
    static let shared = ExpenseDelivery()
    private var busy = false
    private var more = false

    func drain(retry:Bool = true) async {
        if busy { more = true; return }
        busy = true
        defer { busy = false }
        let db = DatabaseManager.shared
        let center = UNUserNotificationCenter.current()
        repeat {
            more = false
            guard FamilyExpenseAlerts.enabled, db.startupError == nil,
                  (try? db.pendingExpenseAlerts().isEmpty) == false else { return }
            let settings = await center.notificationSettings()
            switch FamilyExpenseAlerts.permission(settings.authorizationStatus) {
            case .request:
                guard (try? await center.requestAuthorization(options:[.alert,.sound])) == true else { return }
            case .settings: return
            case .allowed: break
            }
            // A process may have ended after iOS accepted a request but before the local acknowledgement.
            let delivered = await center.deliveredNotifications()
            let pending = await center.pendingNotificationRequests()
            let known = Set(delivered.map { $0.request.identifier } + pending.map(\.identifier))
            do {
                try await FamilyExpenseAlerts.sendPending(db,known:known) { id,bank in
                    guard FamilyExpenseAlerts.enabled else { return }
                    let message = UNMutableNotificationContent()
                    message.title = "家庭账本 · 支出已入账"
                    message.body = bank ? "银行通知已记为一笔家庭支出，轻点查看。" : "小荷包已确认一笔家庭支出，轻点查看。"
                    message.threadIdentifier = "family-expenses"
                    message.sound = .default
                    try await center.add(UNNotificationRequest(identifier:FamilyExpenseAlerts.prefix + id,content:message,trigger:nil))
                }
            } catch {
                if retry {
                    Task {
                        try? await Task.sleep(for:.seconds(8))
                        await self.drain(retry:false)
                    }
                }
            }
        } while more
    }
}

struct FamilyExpenseSettings:View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @AppStorage(FamilyExpenseAlerts.key) private var enabled = true
    @State private var permission:FamilyExpenseAlerts.Permission?
    var body:some View {
        Section {
            Toggle("家庭支出通知",isOn:$enabled)
                .onChange(of:enabled) { _,newValue in
                    if newValue {
                        FamilyExpenseAlerts.startIfNeeded(reset:true)
                        Task { await authorize() }
                    } else {
                        try? DatabaseManager.shared.dismissPendingExpenses()
                    }
                }
            if enabled && permission == .request {
                Button("待授权 · 允许发送通知") { Task { await authorize() } }
            } else if enabled && permission == .settings {
                Button("在系统设置中允许通知") {
                    if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        } footer: {
            Text("小荷包或银行通知记为家庭支出后，本机逐笔提醒。家人同步后收到提醒，锁屏不显示姓名和金额。")
        }
        .task(id:phase) { await refresh() }
    }
    private func authorize() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
        await refresh()
    }
    private func refresh() async {
        let current = await UNUserNotificationCenter.current().notificationSettings()
        permission = FamilyExpenseAlerts.permission(current.authorizationStatus)
        if permission == .allowed { FamilyExpenseAlerts.resume() }
    }
}
