import Foundation

/// Ordinal positions keep even simultaneous payments individually selectable.
struct CashFlowSeries {
    enum Scale: String {
        case transaction = "逐笔"
        case day = "按日"
        case month = "按月"
    }

    // Compute both boundaries from the original anchor. March 31 must survive a trip
    // through February, with no overlap or skipped days between adjacent windows.
    static func recentMonth(through date: Date, offset: Int = 0, calendar: Calendar = .current) -> DateInterval {
        let anchor = calendar.startOfDay(for: date)
        func boundary(_ delta: Int) -> Date {
            let day = calendar.date(byAdding: .month, value: delta, to: anchor) ?? anchor
            return calendar.dateInterval(of: .day, for: day)?.end ?? day
        }
        return DateInterval(start: boundary(offset - 1), end: boundary(offset))
    }

    struct Entry {
        let id: String
        let date: Date
        let income: Int?
        let netCost: Int
    }

    struct Point: Identifiable {
        enum ID: Hashable {
            case bill(String)
            case bucket(Date)
        }

        let id: ID
        let position: Int
        var income: Int?
        var netCost: Int?
        var count: Int
    }

    let scale: Scale
    let transactionCount: Int
    let points: [Point]

    init(entries: [Entry], range: DateInterval, scale: Scale, now: Date = Date(),
         calendar: Calendar = .current) {
        self.scale = scale
        let included = entries.filter {
            $0.date >= range.start && $0.date < range.end && ($0.income != nil || $0.netCost != 0)
        }
        transactionCount = included.count
        guard !included.isEmpty else { points = []; return }

        if scale == .transaction {
            let ordered = included.sorted {
                $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date
            }
            points = ordered.enumerated().map { offset, entry in
                Point(id: .bill(entry.id), position: offset + 1,
                      income: entry.income, netCost: entry.income == nil ? entry.netCost : nil, count: 1)
            }
            return
        }

        // Fill elapsed gaps with zero. Future days/months are not zero-spend observations.
        let component: Calendar.Component = scale == .day ? .day : .month
        let last = max(now, included.map(\.date).max() ?? range.start)
        var buckets: [Point] = []
        var indices: [Date: Int] = [:]
        // A custom range may start in the middle of its first calendar bucket.
        var start = calendar.dateInterval(of: component, for: range.start)?.start ?? range.start
        while start < range.end && start <= last {
            indices[start] = buckets.count
            buckets.append(Point(id: .bucket(start), position: buckets.count + 1,
                                 income: 0, netCost: 0, count: 0))
            guard let next = calendar.dateInterval(of: component, for: start)?.end, next > start else { break }
            start = next
        }
        for entry in included {
            guard let key = calendar.dateInterval(of: component, for: entry.date)?.start,
                  let index = indices[key] else { continue }
            buckets[index].income? += entry.income ?? 0
            buckets[index].netCost? += entry.netCost
            buckets[index].count += 1
        }
        points = buckets
    }

    func point(at position: Double) -> Point? {
        guard !points.isEmpty, position.isFinite else { return nil }
        let bounded = min(max(1, position.rounded()), Double(points.count))
        return points[Int(bounded) - 1]
    }
}

// One-based absolute positions, matching Point.position and Chart's x values.
// Keep the underlying period and its totals unchanged while inspecting a slice.
struct CashFlowWindow: Equatable {
    let first: Int
    let last: Int
    var count: Int { last - first + 1 }

    init(total: Int, start: Int = 1, length: Int? = nil) {
        let size = min(max(1, length ?? total), max(0, total))
        first = min(max(1, start), max(1, total - size + 1))
        last = first + size - 1
    }

    func zoom(by factor: Double, anchor: Double, total: Int) -> Self {
        guard total > 1, count > 0, factor.isFinite, factor > 0, anchor.isFinite else { return self }
        let size = Int(min(Double(total), max(1, (Double(count) / factor).rounded())))
        let shift = Int((Double(count - size) * min(1, max(0, anchor))).rounded())
        return Self(total: total, start: first + shift, length: size)
    }

    func revealing(_ position: Int, total: Int) -> Self {
        let start = min(position, max(first, position - count + 1))
        return Self(total: total, start: start, length: count)
    }
}
