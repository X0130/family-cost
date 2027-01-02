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
        print("Cash flow series checks passed")
    }
}
