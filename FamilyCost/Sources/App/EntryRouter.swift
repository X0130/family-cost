import SwiftUI
import AppIntents
import WidgetKit
import UserNotifications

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

final class ShortcutDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        FamilyExpenseAlerts.startIfNeeded()
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter, willPresent notification:UNNotification,
                                           withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions) -> Void) {
        let expense = notification.request.identifier.hasPrefix(FamilyExpenseAlerts.prefix)
        completionHandler(expense && FamilyExpenseAlerts.enabled ? [.banner,.list,.sound] : [])
    }

    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter, didReceive response:UNNotificationResponse,
                                            withCompletionHandler completionHandler:@escaping () -> Void) {
        let identifier = response.notification.request.identifier
        if identifier.hasPrefix(FamilyExpenseAlerts.prefix), response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let id = String(identifier.dropFirst(FamilyExpenseAlerts.prefix.count))
            Task { @MainActor in EntryRouter.shared.request = EntryRouter.Request(mode:"familyExpense",text:id) }
        } else if PocketNotifications.isPocket(response.notification.request.identifier),
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in
                EntryRouter.shared.request = EntryRouter.Request(mode:"pocket",text:"",book:nil)
            }
        }
        completionHandler()
    }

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
        for style in ["Today","Mini","Assets"] {
            update(style,store:store,selected:selected)
        }
    }
    private static func update(_ style:String,store:UserDefaults,selected:ViewScope?) {
        let key = style == "Today" ? WidgetAmounts.key : "fc18_" + style
        let old = WidgetAmounts.load(from:store,key:key)
        let defaults = UserDefaults.standard
        let choice = defaults.string(forKey:"fc18_book_" + style) ?? "家庭"
        let follows = style == "Today" ? defaults.bool(forKey:"fc161_widget_follows") : choice == "跟随"
        let fixed: ViewScope = choice == "我的" ? .personal : .family
        let scope:ViewScope = defaults.bool(forKey:"fc15_localOnly") ? .personal : follows ? (selected ?? old.flatMap { ViewScope(rawValue:$0.ledger) } ?? .family) : fixed
        let now = Date()
        let start = Calendar.current.startOfDay(for:now)
        let hidden = AppLockManager.shared.isLockEnabled || MoneyFormat.isHidden ||
            (defaults.object(forKey:"fc18_hide_" + style) as? Bool ?? (style == "Assets"))
        var snapshot:WidgetAmounts?
        if hidden {
            let mask = WidgetAmounts.mask
            snapshot = WidgetAmounts(day:start,ledger:scope.rawValue,spent:mask,net:mask,monthly:mask,hasBudget:scope != .all)
        } else if style == "Assets" {
            snapshot = assets(scope,start)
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
                spent:MoneyFormat.yuan(fromCents:totals.spent),net:MoneyFormat.yuan(fromCents:totals.monthlyNet),
                monthly:MoneyFormat.yuan(fromCents:limit > 0 ? limit-totals.monthlyNet : totals.monthlyNet),hasBudget:limit > 0)
        }
        let legacy = store.object(forKey:"snapshot") != nil
        if legacy { store.removeObject(forKey:"snapshot") }
        if snapshot != old || legacy {
            if let snapshot, let encoded = try? JSONEncoder().encode(snapshot) {
                store.set(encoded,forKey:key)
            } else {
                store.removeObject(forKey:key)
            }
            WidgetCenter.shared.reloadTimelines(ofKind:"FamilyCost" + style)
        }
    }

    private static func assets(_ scope:ViewScope,_ start:Date) -> WidgetAmounts? {
        let db = DatabaseManager.shared
        let defaults = UserDefaults.standard
        guard let accounts = try? db.fetchAccountBalanceSummaries(),
              let goals = try? db.fetchSavingsGoals() else { return nil }
        let archive = WalletPrefs.archived
        let portfolio = PortfolioRows(scope:scope,privateData:defaults.data(forKey:"fc15_holdings") ?? Data(),goals:goals)
        let quotes = WalletQuotes()
        guard !portfolio.incomplete else { return nil }
        let summary = quotes.summary(portfolio)
        var balance = 0
        var hasBalance = false
        for account in accounts where scope.includes(account.account.scope) && !archive.contains(account.id) {
            hasBalance = true
            let next = balance.addingReportingOverflow(account.currentBalanceCents)
            guard !next.overflow else { return nil }
            balance = next.partialValue
        }
        if let value = summary.value {
            hasBalance = true
            let next = balance.addingReportingOverflow(value)
            guard !next.overflow else { return nil }
            balance = next.partialValue
        }
        guard balance != Int.min else { return nil }
        let prefix = "fc18_asset_base_" + scope.rawValue
        // Never establish a baseline from a partial valuation, or report a
        // missing/restored quote as an intraday withdrawal/deposit.
        if !summary.partialValue, (defaults.object(forKey:prefix+"Date") as? Date) != start {
            defaults.set(balance,forKey:prefix)
            defaults.set(start,forKey:prefix+"Date")
        }
        let delta = balance.subtractingReportingOverflow(defaults.integer(forKey:prefix))
        let change = summary.partialValue || delta.overflow || delta.partialValue == Int.min ? "—" : MoneyFormat.yuan(fromCents:delta.partialValue,signed:true)
        let total = summary.partialValue && !hasBalance ? "—" : MoneyFormat.yuan(fromCents:balance)
        return WidgetAmounts(day:start,ledger:scope.rawValue,spent:total,net:summary.gain?.amount ?? "—",
                             monthly:change,hasBudget:false,partialAssets:summary.partialValue,
                             partialGain:summary.gain != nil && summary.partialGain)
    }
}
