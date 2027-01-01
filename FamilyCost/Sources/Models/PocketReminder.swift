import Foundation
import Combine
import UserNotifications

// Store local clock minutes, never a calendar day or a fixed notification time zone.
struct PocketReminderTime: Equatable {
    private static let defaultMinutes = 22 * 60
    static let defaultTime = PocketReminderTime(minutes:defaultMinutes)
    let minutes: Int

    init(minutes:Int) {
        self.minutes = (0..<1440).contains(minutes) ? minutes : Self.defaultMinutes
    }

    init?(_ components:DateComponents) {
        guard let hour = components.hour, let minute = components.minute,
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        self.init(minutes:hour * 60 + minute)
    }

    var components: DateComponents { DateComponents(hour:minutes / 60,minute:minutes % 60) }

    // The picker uses a fixed reference day in GMT so even a DST gap on the day
    // the user edits the reminder cannot change the selected hour.
    static let pickerZone = TimeZone(secondsFromGMT:0)!
    var pickerDate: Date { Date(timeIntervalSinceReferenceDate:TimeInterval(minutes * 60)) }
    init(pickerDate:Date) {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = Self.pickerZone
        self.init(minutes:calendar.component(.hour,from:pickerDate) * 60 + calendar.component(.minute,from:pickerDate))
    }
}

struct PocketReminderStatus {
    let scheduled: PocketReminderTime?
    let denied: Bool
}

@MainActor protocol PocketReminderScheduling {
    func status() async -> PocketReminderStatus
    func set(_ time:PocketReminderTime?) async throws
}

struct PocketNotifications: PocketReminderScheduling {
    nonisolated static let identifier = "familycost.pocket.review"

    func status() async -> PocketReminderStatus {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let requests = await center.pendingNotificationRequests()
        let request = requests.first { $0.identifier == Self.identifier }
        let trigger = request?.trigger as? UNCalendarNotificationTrigger
        let scheduled: PocketReminderTime? = trigger.flatMap { $0.repeats ? PocketReminderTime($0.dateComponents) : nil }
        return PocketReminderStatus(scheduled:scheduled,denied:settings.authorizationStatus == .denied)
    }

    func set(_ time:PocketReminderTime?) async throws {
        let center = UNUserNotificationCenter.current()
        guard let time else {
            center.removePendingNotificationRequests(withIdentifiers:[Self.identifier])
            return
        }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus != .denied else { return }
        if settings.authorizationStatus == .notDetermined {
            guard try await center.requestAuthorization(options:[.alert,.sound]) else { return }
        }
        let content = UNMutableNotificationContent()
        content.title = "小荷包对账"
        content.body = "用截图或账单核对今天的记录。"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching:time.components,repeats:true)
        // Replace the same request without cancelling the working reminder first.
        try await center.add(UNNotificationRequest(identifier:Self.identifier,content:content,trigger:trigger))
    }
}

@MainActor final class PocketReminder: ObservableObject {
    static let shared = PocketReminder(center:PocketNotifications(),defaults:.standard)
    private static let preference = "fc_pocket_reminder_minutes"
    private let center: PocketReminderScheduling
    private let defaults: UserDefaults
    private var revision = 0
    private(set) var writer: Task<Void,Never>?

    @Published private(set) var time: PocketReminderTime
    @Published private(set) var enabled = false
    @Published private(set) var ready = false
    @Published private(set) var denied = false
    @Published private(set) var issue: String?

    init(center:PocketReminderScheduling,defaults:UserDefaults) {
        self.center = center
        self.defaults = defaults
        time = Self.savedTime(defaults)
    }

    private static func savedTime(_ defaults:UserDefaults) -> PocketReminderTime {
        guard let minutes = defaults.object(forKey:preference) as? Int else { return .defaultTime }
        return PocketReminderTime(minutes:minutes)
    }

    func refresh() async {
        guard writer == nil else { return }
        revision += 1
        let stamp = revision
        let status = await center.status()
        guard stamp == revision, !Task.isCancelled else { return }
        apply(status)
    }

    private func apply(_ status:PocketReminderStatus) {
        if let scheduled = status.scheduled {
            defaults.set(scheduled.minutes,forKey:Self.preference)
        }
        time = status.scheduled ?? Self.savedTime(defaults)
        enabled = status.scheduled != nil
        denied = status.denied
        ready = true
        issue = nil
    }

    func change(enabled:Bool, time:PocketReminderTime) {
        guard ready, self.enabled != enabled || self.time != time else { return }
        if !enabled {
            // Preserve even a last-minute edit followed immediately by switching off.
            defaults.set(time.minutes,forKey:Self.preference)
        }
        self.enabled = enabled
        self.time = time
        issue = nil
        revision += 1
        // The compact picker may emit several changes. Keep just one writer alive
        // across sheet dismissal and let the most recent choice win.
        guard writer == nil else { return }
        writer = Task {
            defer { writer = nil }
            while true {
                let stamp = revision
                let requested = self.enabled ? self.time : nil
                // A failed replacement may leave the old reminder in place.
                // Only the notification center can confirm the effective time.
                try? await center.set(requested)
                let status = await center.status()
                guard revision == stamp else { continue }
                apply(status)
                if requested != status.scheduled && !status.denied {
                    issue = "提醒未能更新，请重试。"
                }
                return
            }
        }
    }
}
