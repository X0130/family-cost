import Foundation
import LocalAuthentication
import SwiftUI
import UserNotifications

enum AutoNotifyPreference {
    private static let key = "fc_auto_notify_enabled_v1"

    static var isEnabled: Bool {
        get {
            let store = UserDefaults(suiteName: DatabaseManager.appGroupID) ?? .standard
            return store.bool(forKey: key)
        }
        set {
            let store = UserDefaults(suiteName: DatabaseManager.appGroupID) ?? .standard
            store.set(newValue, forKey: key)
        }
    }

    static func requestPermissionAndEnable(_ enable: Bool, completion: @escaping (Bool) -> Void) {
        guard enable else {
            isEnabled = false
            completion(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                isEnabled = granted
                completion(granted)
            }
        }
    }

    static func postComment() {
        guard UserDefaults.standard.bool(forKey:"fc15_comments") else { return }
        let content = UNMutableNotificationContent()
        content.title = "FamilyCost"
        content.body = "家人在你的账单上留下了新消息。"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"family-comment",content:content,trigger:nil))
    }
    static func postFamilyAlert() {
        guard isEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "FamilyCost"
        content.body = "家庭账本有新的大额支出，打开统计查看。"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "family-large", content: content, trigger: nil))
    }

    /// Posts a privacy-safe local banner after silent SMS/Apple Pay recording.
    /// Strictly omits card numbers, balances, and raw SMS text.
    static func postRecordedBanner(merchant: String, amountCents: Int, type: TransactionType) {
        guard isEnabled else { return }
        let content = UNMutableNotificationContent()
        let limit = UserDefaults.standard.integer(forKey: "fc_alert_amount")
        let large = type == .expense && amountCents >= (limit > 0 ? limit : 1000) * 100
        content.title = large ? "FamilyCost · 大额支出，请核对" : "FamilyCost 已自动记账"
        let sign = type == .expense ? "-" : (type == .transfer ? "⇄ " : "+")
        content.body = (MoneyFormat.isHidden || UserDefaults.standard.bool(forKey: "fc_faceid_lock_enabled_v1")) ? "已记录一笔\(type.displayName)" : "\(merchant) \(sign)\(MoneyFormat.yuan(fromCents: amountCents))"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "fc_auto_\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

@MainActor
final class AppLockManager: ObservableObject {
    static let shared = AppLockManager()
    private static let lockKey = "fc_faceid_lock_enabled_v1"

    @Published var isLocked: Bool = false
    @Published var authErrorText: String?

    var isLockEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.lockKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.lockKey)
            if !newValue { isLocked = false }
            objectWillChange.send()
        }
    }

    private init() {
        if isLockEnabled {
            isLocked = true
        }
    }

    func lockIfEnabled() {
        if isLockEnabled {
            isLocked = true
            authErrorText = nil
        }
    }

    func unlock() {
        guard isLockEnabled else {
            isLocked = false
            return
        }
        let ctx = LAContext()
        var error: NSError?
        // deviceOwnerAuthentication automatically falls back to iPhone passcode if Face ID fails
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "验证身份以查看 FamilyCost 账本") { [weak self] success, evalError in
            Task { @MainActor in
                if success {
                    self?.isLocked = false
                    self?.authErrorText = nil
                } else if let evalError {
                    self?.authErrorText = evalError.localizedDescription
                }
            }
        }
    }
}
