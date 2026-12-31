import AppIntents
import Foundation

// Only formatted totals reach the widget. Never store unmasked amounts when privacy is on.
struct WidgetAmounts: Codable, Equatable {
    let day:Date
    let ledger:String
    let spent:String
    let net:String
    let monthly:String
    let hasBudget:Bool
    var partialAssets:Bool? = nil
    var partialGain:Bool? = nil

    static let key = "spending_snapshot_v2"
    static let mask = "••••"
    static func load(from store:UserDefaults,key:String = WidgetAmounts.key) -> Self? {
        guard let data = store.data(forKey:key) else { return nil }
        return try? JSONDecoder().decode(Self.self,from:data)
    }
    func forDay(_ date:Date,calendar:Calendar = .current) -> Self? {
        let start = calendar.startOfDay(for:date)
        guard start >= day else { return nil }
        if start == day { return self }
        // With no ledger writes since midnight the new day's local counters start at zero.
        let zero = spent == Self.mask ? Self.mask : "¥0.00"
        let sameMonth = calendar.isDate(start,equalTo:day,toGranularity:.month)
        let detail = sameMonth || spent == Self.mask ? monthly : "—"
        return Self(day:start,ledger:ledger,spent:zero,net:sameMonth ? net : zero,monthly:detail,hasBudget:hasBudget)
    }
}

enum WidgetStore {
    #if FAMILY_TESTFLIGHT
    static let scheme = "familycost-tf"
    #else
    static let scheme = "familycost-i4"
    #endif
    static var defaults: UserDefaults? {
        let group = "group.com.familycost.i4trial.widgets"
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else { return nil }
        return UserDefaults(suiteName: group)
    }
}

struct OpenEntryIntent: AppIntent {
    static var title: LocalizedStringResource = "快速记一笔"
    static var openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        #if FAMILY_WIDGET
        WidgetStore.defaults?.set(true, forKey: "newExpense")
        #else
        await EntryRouter.shared.open("expense")
        #endif
        return .result()
    }
}
