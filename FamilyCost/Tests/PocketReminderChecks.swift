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
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let date = calendar.date(from:DateComponents(year:2024,month:2,day:5,hour:6))!
        let tomorrow = calendar.date(byAdding:.day,value:1,to:date)!
        let daily = PocketNotifications()
        let skipped = daily.slots(morning,skip:date,now:date,calendar:calendar)
        precondition(skipped.count == 14 && Set(skipped.map(\.identifier)).count == skipped.count)
        precondition(skipped.allSatisfy { PocketNotifications.isPocket($0.identifier) && $0.date.weekday != 2 })
        precondition(!PocketNotifications.isPocket("family-week"))
        for offset in 1...56 {
            let day = calendar.date(byAdding:.day,value:offset,to:date)!
            let target = calendar.date(bySettingHour:7,minute:35,second:0,of:day)!
            precondition(skipped.filter { calendar.date(target,matchesComponents:$0.date) }.count == 1)
        }
        precondition(daily.slots(morning,skip:date,now:tomorrow,calendar:calendar).map(\.identifier) == [PocketNotifications.identifier])
        let weekly = PocketNotifications(weekly:true).slots(midnight,skip:date,now:date,calendar:calendar)
        precondition(weekly.count == 1 && weekly[0].date.weekday == 2 && weekly[0].date.hour == 0)
        let card = morning.cardDates(day:31,now:date,calendar:calendar)
        precondition(card.count == 12 && card[0].day == 29 && card[1].day == 31 && card[0].minute == 35)
        precondition(midnight.cardDates(day:1,now:date,calendar:calendar) == [DateComponents(day:1,hour:0,minute:0)])
        precondition(midnight.cardDates(day:0,now:date,calendar:calendar).isEmpty)
        PocketCheck.recordBatch("a",at:date,defaults:defaults)
        precondition(!PocketCheck.complete(["a"],now:date,defaults:defaults))
        PocketCheck.mark("a",at:date,defaults:defaults)
        precondition(!PocketCheck.complete(["a","b"],now:date,defaults:defaults))
        PocketCheck.mark("b",at:date,defaults:defaults)
        precondition(PocketCheck.complete(["a","b"],now:date,defaults:defaults))
        precondition(!PocketCheck.complete(["a","b"],now:tomorrow,defaults:defaults))
        PocketCheck.setDone(true,id:"b",accounts:["a","b"],now:date,defaults:defaults)
        let skipDate = defaults.object(forKey:PocketNotifications.skipKey) as? Date
        precondition(skipDate == date)
        precondition(daily.slots(morning,skip:skipDate,now:tomorrow,calendar:calendar).count == 1)
        PocketCheck.setDone(false,id:"b",accounts:["a","b"],now:date,defaults:defaults)
        precondition(defaults.object(forKey:PocketNotifications.skipKey) == nil)
        precondition(!PocketCheck.complete(["a","b"],now:date,defaults:defaults))
        let monday = PocketReminder(center:TestNotifications(),defaults:defaults,weekly:true)
        await monday.refresh()
        precondition(monday.time.minutes == 540)
        monday.change(enabled:true,time:morning)
        await monday.writer?.value
        precondition(monday.enabled && monday.time == morning && reopened.time == midnight)
        print("POCKET_REMINDER_CHECKS_PASSED")
    }
}
