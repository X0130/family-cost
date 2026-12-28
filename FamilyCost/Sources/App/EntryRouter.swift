import SwiftUI
import AppIntents
import WidgetKit

@MainActor final class EntryRouter: ObservableObject {
    static let shared = EntryRouter()
    struct Request: Identifiable {
        let id = UUID()
        var mode: String
        var text: String
    }
    @Published var request: Request?
    func open(_ mode: String, text: String = "") {
        guard ["expense","income","ask","voice"].contains(mode) else { return }
        request = Request(mode: mode, text: text)
    }
}

final class ShortcutDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = ShortcutScene.self
        if let item = options.shortcutItem { EntryRouter.shared.open(item.type) }
        return config
    }
}

final class ShortcutScene: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        EntryRouter.shared.open(shortcutItem.type)
        completionHandler(true)
    }
}

struct VoiceEntryIntent: AppIntent {
    static var title: LocalizedStringResource = "一句话记账"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "消费或收入", requestValueDialog: "请说一笔账，例如午饭花了28元")
    var sentence: String
    func perform() async throws -> some IntentResult {
        await EntryRouter.shared.open("voice", text: sentence)
        return .result()
    }
}

struct AskLedgerIntent: AppIntent {
    static var title: LocalizedStringResource = "问账本"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "要查什么", requestValueDialog: "你想查什么？例如上周打车花了多少")
    var question: String
    func perform() async throws -> some IntentResult {
        await EntryRouter.shared.open("ask", text: question)
        return .result()
    }
}

@MainActor enum WidgetSnapshot {
    static func refresh() {
        guard let store = WidgetStore.defaults else { return }
        let hide = AppLockManager.shared.isLockEnabled || MoneyFormat.isHidden
        let now = Date()
        let calendar = Calendar.current
        var daily = "••••"
        var remaining = "••••"
        if !hide, let bills = try? DatabaseManager.shared.fetchTransactions(scope: .family, month: now),
           let ledger = try? DatabaseManager.shared.fetchLedgers().first(where: { $0.id == DatabaseManager.familyLedgerID }) {
            daily = MoneyFormat.yuan(fromCents: bills.filter { calendar.isDateInToday($0.occurredDate) }.reduce(0) { $0 + $1.netCost })
            remaining = MoneyFormat.yuan(fromCents: ledger.monthlyBudgetCents - bills.reduce(0) { $0 + $1.netCost })
        }
        let result = [daily,remaining,String(Int(calendar.startOfDay(for: now).timeIntervalSince1970))]
        if store.stringArray(forKey: "snapshot") != result {
            store.set(result, forKey: "snapshot")
            WidgetCenter.shared.reloadTimelines(ofKind: "FamilyCostToday")
        }
    }
}
