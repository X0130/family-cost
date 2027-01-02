import Foundation

@main
enum CashFlowChecks {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2024, month: month, day: day, hour: hour))!
        }

        let at = date(2, 29, 11)
        let day = calendar.dateInterval(of: .day, for: at)!
        let month = calendar.dateInterval(of: .month, for: at)!
        let year = calendar.dateInterval(of: .year, for: at)!
        let entries: [CashFlowSeries.Entry] = [
            .init(id: "b", date: at, income: nil, netCost: 1800),
            .init(id: "a", date: at, income: nil, netCost: 1800),
            .init(id: "transfer", date: at, income: nil, netCost: 0),
            .init(id: "refund", date: date(2, 29, 13), income: nil, netCost: -4000),
            .init(id: "income", date: day.start, income: 10101, netCost: 0),
            .init(id: "fee", date: day.end.addingTimeInterval(-1), income: nil, netCost: 1),
            .init(id: "march", date: day.end, income: 200, netCost: 0),
            .init(id: "first", date: month.start, income: nil, netCost: 999),
            .init(id: "nextYear", date: year.end, income: 1234, netCost: 0)
        ]
        func series(_ scale: CashFlowSeries.Scale, _ range: DateInterval, now: Date = .distantFuture) -> CashFlowSeries {
            CashFlowSeries(entries: entries, range: range, scale: scale, now: now, calendar: calendar)
        }

        let bills = series(.transaction, day)
        precondition(bills.points.map(\.id) == [.bill("income"), .bill("a"), .bill("b"), .bill("refund"), .bill("fee")])
        precondition(bills.points[0].netCost == nil && bills.points[1].income == nil)
        precondition(bills.point(at: 2.49)?.id == .bill("a") && bills.point(at: 2.51)?.id == .bill("b"))
        precondition(bills.point(at: -1)?.position == 1 && bills.point(at: 99)?.position == 5)
        precondition(bills.point(at: .nan) == nil)
        let first = bills.point(at: 1)!
        precondition(bills.point(at: Double(first.position + 1))?.id == .bill("a"))
        precondition(bills.point(at: 3 - 1)?.id == .bill("a") && bills.point(at: 2 + 1)?.id == .bill("b"))
        let days = series(.day, month).points
        precondition(days.count == 29 && days[28].id == .bucket(day.start))
        precondition(days[1].count == 0 && days[1].netCost == 0 && days[1].income == 0)
        precondition(days[28].count == 5 && days[28].netCost == -399 && days[28].income == 10101)
        let months = series(.month, year, now: date(4, 1)).points
        precondition(months.count == 4 && months[1].count == 6 && months[1].netCost == 600)
        precondition(months[1].income == 10101 && months[2].income == 200 && months[3].count == 0)
        precondition(series(.month, year).points.count == 12)
        precondition(series(.month, year, now: date(1, 1)).points.count == 3)
        let empty = series(.transaction, calendar.dateInterval(of: .day, for: date(1, 1))!)
        precondition(empty.points.isEmpty && empty.point(at: 1) == nil)
        let single = series(.transaction, calendar.dateInterval(of: .day, for: day.end)!)
        precondition(single.points.count == 1 && single.point(at: 0.5)?.income == 200)
        let recent = CashFlowSeries.recentMonth(through: date(3, 1, 12), calendar: calendar)
        precondition(recent.start == date(2, 2) && recent.end == date(3, 2))
        let recentBills = series(.transaction, recent)
        precondition(recentBills.points.map(\.id) == bills.points.map(\.id) + [.bill("march")])
        let recentDays = series(.day, recent)
        precondition(recentDays.points.count == 29 && recentDays.points[27].id == .bucket(day.start))
        precondition(recentDays.points.last?.income == 200 && recentDays.points.last?.count == 1)
        let partial = series(.month, recent)
        precondition(partial.points.count == 2 && partial.points[0].netCost == -399)
        precondition(partial.points[0].count == 5 && partial.points[1].count == 1)
        for summary in [recentDays, partial] {
            precondition(summary.points.map(\.count).reduce(0, +) == recentBills.points.count)
            precondition(summary.points.compactMap(\.netCost).reduce(0, +) == -399)
            precondition(summary.points.compactMap(\.income).reduce(0, +) == 10301)
        }
        let monthEnd = CashFlowSeries.recentMonth(through: date(3, 31), calendar: calendar)
        precondition(monthEnd.start == date(3, 1) && monthEnd.end == date(4, 1))
        let february = CashFlowSeries.recentMonth(through: date(3, 31), offset: -1, calendar: calendar)
        let january = CashFlowSeries.recentMonth(through: date(3, 31), offset: -2, calendar: calendar)
        precondition(february.start == date(2, 1) && february.end == monthEnd.start)
        precondition(january.start == date(1, 1) && january.end == february.start)
        let returned = CashFlowSeries.recentMonth(through: date(3, 31), offset: 0, calendar: calendar)
        precondition(returned == monthEnd)
        let mixed = Array(entries.prefix(3))
        for scale in [CashFlowSeries.Scale.transaction, .day, .month] {
            let chart = CashFlowSeries(entries: mixed, range: recent, scale: scale, calendar: calendar)
            precondition(mixed.count == 3 && chart.transactionCount == 2)
            precondition(chart.points.compactMap(\.netCost).reduce(0, +) == 3600)
        }
        let newYear = CashFlowSeries.recentMonth(through: year.end.addingTimeInterval(3600), calendar: calendar)
        precondition(newYear.start == date(12, 2) && newYear.end == year.end.addingTimeInterval(86400))
        precondition(series(.transaction, newYear).points.map(\.id) == [.bill("nextYear")])

        let dense = (0..<400).map { index in
            CashFlowSeries.Entry(id: String(index), date: recent.start, income: nil, netCost: 100)
        }
        let edges: [CashFlowSeries.Entry] = [
            .init(id: "before", date: recent.start.addingTimeInterval(-1), income: nil, netCost: 1),
            .init(id: "last", date: recent.end.addingTimeInterval(-1), income: 100, netCost: 0),
            .init(id: "after", date: recent.end, income: 100, netCost: 0)
        ]
        let all = CashFlowSeries(entries: dense + edges, range: recent, scale: .transaction, calendar: calendar)
        precondition(Set(all.points.map(\.id)).count == 401 && all.points.count == 401)
        precondition(all.point(at: 401)?.id == .bill("last"))
        precondition(series(.transaction, year).points.count == 7)
        print("Rolling month, per-bill navigation and partial bucket checks passed")
        let whole = CashFlowWindow(total: 100)
        let centered = whole.zoom(by: 2, anchor: 0.5, total: 100)
        precondition(centered.first == 26 && centered.last == 75)
        precondition(centered.zoom(by: 0.5, anchor: 0.5, total: 100) == whole)
        precondition(centered.revealing(25, total: 100).first == 25)
        precondition(centered.revealing(76, total: 100).last == 76)
        for total in [1, 2, 3, 29, 31, 365, 401] {
            let original = CashFlowWindow(total: total)
            let right = original.zoom(by: 1000, anchor: 1, total: total)
            precondition(right.first == total && right.count == 1)
            precondition(original.zoom(by: 1000, anchor: 0, total: total).first == 1)
            precondition(right.zoom(by: 0.001, anchor: 1, total: total) == original)
            precondition(right.zoom(by: .nan, anchor: 0, total: total) == right)
            for i in 1...total {
                let moved = right.revealing(i, total: total)
                precondition(moved.first == i && moved.last == i)
            }
        }
        print("Cash flow zoom checks passed")
        print("Cash flow series checks passed")
    }
}
