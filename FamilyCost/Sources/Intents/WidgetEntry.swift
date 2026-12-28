import AppIntents
import Foundation

enum WidgetStore {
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
