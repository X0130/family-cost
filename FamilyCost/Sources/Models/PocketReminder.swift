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

    func cardDates(day:Int, now:Date = Date(), calendar c:Calendar = .current) -> [DateComponents] {
        guard (1...31).contains(day), let start = c.dateInterval(of:.month,for:now)?.start else { return [] }
        var result = [DateComponents]()
        for offset in 0...12 {
            guard let month = c.date(byAdding:.month,value:offset,to:start),
                  let days = c.range(of:.day,in:.month,for:month) else { continue }
            var date = day <= 28 ? DateComponents() : c.dateComponents([.year,.month],from:month)
            date.hour = components.hour
            date.minute = components.minute
            date.day = min(day,days.count)
            if day <= 28 { return [date] }
            if (c.date(from:date) ?? now) > now { result.append(date) }
            if result.count == 12 { break }
        }
        return result
    }
}

struct PocketReminderStatus {
    let scheduled: PocketReminderTime?
    let denied: Bool
    var needsUpdate = false
}

@MainActor protocol PocketReminderScheduling {
    func status() async -> PocketReminderStatus
    func set(_ time:PocketReminderTime?) async throws
}

struct PocketCheck {
    static func last(_ id:String, defaults:UserDefaults = .standard) -> Date? {
        defaults.object(forKey:"fc_pocket_checked_" + id) as? Date
    }

    static func recordBatch(_ id:String, at now:Date = Date(), defaults:UserDefaults = .standard) {
        defaults.set(now,forKey:"fc_pocket_checked_" + id)
    }

    static func mark(_ id:String, at now:Date = Date(), defaults:UserDefaults = .standard) {
        recordBatch(id,at:now,defaults:defaults)
        defaults.set(now,forKey:"fc_pocket_done_" + id)
    }

    static func setDone(_ done:Bool, id:String, accounts:[String], now:Date = Date(),
                        defaults:UserDefaults = .standard) {
        if done { mark(id,at:now,defaults:defaults) }
        else { defaults.removeObject(forKey:"fc_pocket_done_" + id) }
        if complete(accounts,now:now,defaults:defaults) {
            defaults.set(now,forKey:PocketNotifications.skipKey)
        } else {
            defaults.removeObject(forKey:PocketNotifications.skipKey)
        }
    }

    static func complete(_ ids:[String], now:Date = Date(), defaults:UserDefaults = .standard) -> Bool {
        !ids.isEmpty && ids.allSatisfy { id in
            guard let date = defaults.object(forKey:"fc_pocket_done_" + id) as? Date else { return false }
            return Calendar.current.isDate(date,inSameDayAs:now)
        }
    }
}

struct ReminderSlot {
    let identifier:String
    var date:DateComponents
    var repeats = true
}

enum ReminderBatch {
    // Preserve unrelated reminders and recover the old schedule if adding a request fails.
    static func replace(_ old:[UNNotificationRequest], with requests:[UNNotificationRequest]) async throws {
        let center = UNUserNotificationCenter.current()
        let existing = Set(old.map(\.identifier)), wanted = Set(requests.map(\.identifier))
        let pending = await center.pendingNotificationRequests()
        guard wanted.isEmpty || Set(pending.map(\.identifier)).union(wanted).count <= 64 else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        do {
            for request in requests { try await center.add(request) }
            center.removePendingNotificationRequests(withIdentifiers:Array(existing.subtracting(wanted)))
        } catch {
            center.removePendingNotificationRequests(withIdentifiers:Array(wanted.subtracting(existing)))
            for request in old { try? await center.add(request) }
            throw error
        }
    }
}

struct PocketNotifications: PocketReminderScheduling {
    nonisolated static let identifier = "familycost.pocket.review"
    nonisolated static let skipKey = "fc_pocket_skip_day"
    var weekly = false

    nonisolated static func isPocket(_ id:String) -> Bool {
        id == identifier || id.hasPrefix(identifier + ".skip.")
    }
    private func owns(_ id:String) -> Bool { weekly ? id == "family-week" : Self.isPocket(id) }

    func slots(_ time:PocketReminderTime, skip:Date?, now:Date = Date(), calendar c:Calendar = .current) -> [ReminderSlot] {
        var parts = time.components
        if weekly {
            parts.weekday = 2
            return [ReminderSlot(identifier:"family-week",date:parts)]
        }
        guard let skip, c.isDate(skip,inSameDayAs:now),
              c.component(.hour,from:now) * 60 + c.component(.minute,from:now) <= time.minutes else {
            return [ReminderSlot(identifier:Self.identifier,date:parts)]
        }
        // Calendar triggers have no exclusion date. Cover six weekdays weekly
        // and the skipped weekday with dated requests until the next refresh.
        let weekday = c.component(.weekday,from:now)
        let prefix = Self.identifier + ".skip."
        var result = [ReminderSlot]()
        for day in 1...7 where day != weekday {
            parts.weekday = day
            result.append(ReminderSlot(identifier:prefix + "weekday-\(day)",date:parts))
        }
        for index in 1...8 {
            guard let day = c.date(byAdding:.day,value:7 * index,to:now) else { continue }
            var date = c.dateComponents([.year,.month,.day],from:day)
            date.hour = time.components.hour
            date.minute = time.components.minute
            result.append(ReminderSlot(identifier:prefix + "date-\(index)",date:date,repeats:false))
        }
        return result
    }

    private func desired(_ time:PocketReminderTime) -> [ReminderSlot] {
        slots(time,skip:UserDefaults.standard.object(forKey:Self.skipKey) as? Date)
    }

    func status() async -> PocketReminderStatus {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let requests = await center.pendingNotificationRequests().filter { owns($0.identifier) }
        let trigger = requests.first?.trigger as? UNCalendarNotificationTrigger
        var parts = trigger?.dateComponents ?? DateComponents()
        if weekly && parts.minute == nil { parts.minute = 0 }
        let scheduled = PocketReminderTime(parts)
        let expected = scheduled.map { desired($0) } ?? []
        let changed = expected.count != requests.count || expected.contains { slot in
            let request = requests.first { $0.identifier == slot.identifier }
            guard let match = request?.trigger as? UNCalendarNotificationTrigger else { return true }
            return match.dateComponents != slot.date || match.repeats != slot.repeats
        }
        return PocketReminderStatus(scheduled:scheduled,denied:settings.authorizationStatus == .denied,needsUpdate:changed)
    }

    func set(_ time:PocketReminderTime?) async throws {
        let center = UNUserNotificationCenter.current()
        let current = await center.pendingNotificationRequests().filter { owns($0.identifier) }
        guard let time else {
            center.removePendingNotificationRequests(withIdentifiers:current.map(\.identifier))
            return
        }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus != .denied else { return }
        if settings.authorizationStatus == .notDetermined {
            guard try await center.requestAuthorization(options:[.alert,.sound]) else { return }
        }
        let content = UNMutableNotificationContent()
        content.title = weekly ? "FamilyCost · 家庭周报" : "小荷包对账"
        content.body = weekly ? "打开家庭动态，查看上周收支与待确认账单。" : "用截图或账单核对今天的记录。"
        content.sound = .default
        let requests = desired(time).map { slot in
            let trigger = UNCalendarNotificationTrigger(dateMatching:slot.date,repeats:slot.repeats)
            return UNNotificationRequest(identifier:slot.identifier,content:content,trigger:trigger)
        }
        try await ReminderBatch.replace(current,with:requests)
    }
}

@MainActor final class PocketReminder: ObservableObject {
    static let shared = PocketReminder(center:PocketNotifications(),defaults:.standard)
    static let weekly = PocketReminder(center:PocketNotifications(weekly:true),defaults:.standard,weekly:true)
    private let preference:String
    private let fallback:PocketReminderTime
    private let center: PocketReminderScheduling
    private let defaults: UserDefaults
    private var revision = 0
    private(set) var writer: Task<Void,Never>?

    @Published private(set) var time: PocketReminderTime
    @Published private(set) var enabled = false
    @Published private(set) var ready = false
    @Published private(set) var denied = false
    @Published private(set) var issue: String?

    init(center:PocketReminderScheduling,defaults:UserDefaults,weekly:Bool = false) {
        self.center = center
        self.defaults = defaults
        preference = weekly ? "fc_weekly_reminder_minutes" : "fc_pocket_reminder_minutes"
        fallback = weekly ? PocketReminderTime(minutes:540) : .defaultTime
        let minutes = defaults.object(forKey:preference) as? Int
        time = minutes.map { PocketReminderTime(minutes:$0) } ?? fallback
    }

    func reconcileToday() async {
        if let writer { await writer.value }
        await refresh()
        await writer?.value
    }

    func refresh() async {
        guard writer == nil else { return }
        revision += 1
        let stamp = revision
        let status = await center.status()
        guard stamp == revision, !Task.isCancelled else { return }
        apply(status)
        if status.needsUpdate && enabled && !denied {
            change(enabled:true,time:time,force:true)
        }
    }

    private func apply(_ status:PocketReminderStatus) {
        if let scheduled = status.scheduled {
            defaults.set(scheduled.minutes,forKey:preference)
        }
        let saved = defaults.object(forKey:preference) as? Int
        time = status.scheduled ?? saved.map { PocketReminderTime(minutes:$0) } ?? fallback
        enabled = status.scheduled != nil
        denied = status.denied
        ready = true
        issue = nil
    }

    func change(enabled:Bool, time:PocketReminderTime, force:Bool = false) {
        guard ready, force || self.enabled != enabled || self.time != time else { return }
        if !enabled {
            // Preserve even a last-minute edit followed immediately by switching off.
            defaults.set(time.minutes,forKey:preference)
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
                if (requested != status.scheduled || status.needsUpdate) && !status.denied {
                    issue = "提醒未能更新，请重试。"
                }
                return
            }
        }
    }
}
