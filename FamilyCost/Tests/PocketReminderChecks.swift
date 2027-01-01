import Foundation

@MainActor private final class TestNotifications: PocketReminderScheduling {
    var scheduled: PocketReminderTime?
    var denied = false
    var fail = false
    var changes = 0
    var duringWrite: (() -> Void)?

    func status() async -> PocketReminderStatus {
        PocketReminderStatus(scheduled:scheduled,denied:denied)
    }

    func set(_ time:PocketReminderTime?) async throws {
        changes += 1
        let action = duringWrite
        duringWrite = nil
        action?()
        if fail { throw CocoaError(.fileWriteUnknown) }
        if !denied || time == nil { scheduled = time }
    }
}

@main struct PocketReminderChecks {
    @MainActor static func main() async {
        let suite = "fc-reminder-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let center = TestNotifications()
        precondition(PocketNotifications.identifier == "familycost.pocket.review")
        let old = PocketReminderTime(DateComponents(hour:22,minute:0))!
        let morning = PocketReminderTime(DateComponents(hour:7,minute:35))!
        let midnight = PocketReminderTime(minutes:0)
        precondition(PocketReminderTime(minutes:-1) == old && PocketReminderTime(minutes:1440) == old)
        precondition(PocketReminderTime(DateComponents(hour:24,minute:0)) == nil)
        for minute in 0..<1440 {
            let time = PocketReminderTime(minutes:minute)
            let components = time.components
            precondition(components.hour == minute / 60 && components.minute == minute % 60)
            precondition(components.timeZone == nil && components.day == nil && components.weekday == nil)
            precondition(PocketReminderTime(components) == time)
            precondition(PocketReminderTime(pickerDate:time.pickerDate) == time)
        }

        let model = PocketReminder(center:center,defaults:defaults)
        await model.refresh()
        precondition(model.ready && !model.enabled && model.time == old && center.changes == 0)
        center.scheduled = old
        await model.refresh()
        precondition(model.enabled && model.time == old && center.changes == 0)
        center.denied = true
        await model.refresh()
        precondition(model.enabled && model.denied && center.changes == 0)
        center.denied = false
        await model.refresh()
        precondition(model.enabled && !model.denied && center.changes == 0)
        model.change(enabled:true,time:morning)
        await model.writer?.value
        precondition(model.time == morning && center.scheduled == morning && model.issue == nil)

        center.fail = true
        model.change(enabled:true,time:old)
        await model.writer?.value
        precondition(model.enabled && model.time == morning && model.issue != nil)
        center.fail = false
        center.duringWrite = {
            model.change(enabled:true,time:morning)
            model.change(enabled:true,time:midnight)
        }
        model.change(enabled:true,time:PocketReminderTime(minutes:1439))
        await model.writer?.value
        precondition(model.time == midnight && center.scheduled == midnight && model.issue == nil)
        model.change(enabled:false,time:model.time)
        await model.writer?.value
        precondition(!model.enabled && center.scheduled == nil)

        let reopened = PocketReminder(center:center,defaults:defaults)
        await reopened.refresh()
        precondition(!reopened.enabled && reopened.time == midnight)
        center.denied = true
        reopened.change(enabled:true,time:reopened.time)
        await reopened.writer?.value
        precondition(reopened.denied && !reopened.enabled && center.scheduled == nil)
        center.denied = false
        await reopened.refresh()
        reopened.change(enabled:true,time:reopened.time)
        await reopened.writer?.value
        precondition(!reopened.denied && reopened.enabled && center.scheduled == midnight)
        center.duringWrite = { reopened.change(enabled:false,time:morning) }
        reopened.change(enabled:true,time:morning)
        await reopened.writer?.value
        precondition(!reopened.enabled && center.scheduled == nil && reopened.time == morning)
        reopened.change(enabled:true,time:morning)
        reopened.change(enabled:true,time:midnight)
        reopened.change(enabled:false,time:reopened.time)
        await reopened.writer?.value
        precondition(!reopened.enabled && center.scheduled == nil && reopened.time == midnight)
        print("POCKET_REMINDER_CHECKS_PASSED")
    }
}
