import SwiftUI
import AppIntents
import WidgetKit

@MainActor final class EntryRouter: ObservableObject {
    static let shared = EntryRouter()
    struct Request: Identifiable {
        let id = UUID()
        var mode: String
        var text: String
        var book: String?
    }
    @Published var request: Request?
    func open(_ mode: String, text: String = "", book: String? = nil) {
        guard ["expense","income","ask","voice"].contains(mode) else { return }
        request = Request(mode: mode, text: text, book: book)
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
    static func refresh(scope selected:ViewScope? = nil) {
        guard let store = WidgetStore.defaults else { return }
        let old = WidgetAmounts.load(from:store)
        let follows = UserDefaults.standard.bool(forKey:"fc161_widget_follows")
        let scope:ViewScope = UserDefaults.standard.bool(forKey:"fc15_localOnly") ? .personal : follows ? (selected ?? old.flatMap { ViewScope(rawValue:$0.ledger) } ?? .family) : .family
        let now = Date()
        let start = Calendar.current.startOfDay(for:now)
        let hidden = AppLockManager.shared.isLockEnabled || MoneyFormat.isHidden
        var snapshot:WidgetAmounts?
        if hidden {
            let mask = WidgetAmounts.mask
            snapshot = WidgetAmounts(day:start,ledger:scope.rawValue,spent:mask,net:mask,monthly:mask,hasBudget:scope != .all)
        } else if let bills = try? DatabaseManager.shared.fetchTransactions(scope:scope,month:now) {
            var totals = WidgetTotals(now:now)
            for bill in bills {
                totals.record(at:bill.occurredDate,expense:bill.type == .expense ? bill.amountCents : 0,net:bill.netCost)
            }
            let limit:Int
            switch scope {
            case .family:
                let family = try? DatabaseManager.shared.fetchLedgers().first { $0.id == DatabaseManager.familyLedgerID }
                limit = family?.monthlyBudgetCents ?? 0
            case .personal: limit = UserDefaults.standard.integer(forKey:"fc_personal_limit")
            case .all: limit = 0
            }
            snapshot = WidgetAmounts(day:start,ledger:scope.rawValue,
                spent:MoneyFormat.yuan(fromCents:totals.spent),net:MoneyFormat.yuan(fromCents:totals.dailyNet),
                monthly:MoneyFormat.yuan(fromCents:limit > 0 ? limit-totals.monthlyNet : totals.monthlyNet),hasBudget:limit > 0)
        }
        let legacy = store.object(forKey:"snapshot") != nil
        if legacy { store.removeObject(forKey:"snapshot") }
        if snapshot != old || legacy {
            if let snapshot, let encoded = try? JSONEncoder().encode(snapshot) {
                store.set(encoded,forKey:WidgetAmounts.key)
            } else {
                store.removeObject(forKey:WidgetAmounts.key)
            }
            WidgetCenter.shared.reloadTimelines(ofKind: "FamilyCostToday")
        }
    }
}
