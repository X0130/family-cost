import Foundation

/// Day charts use ordinal positions so payments with the same timestamp stay selectable.
struct CashFlowSeries {
    enum Scale {
        case transaction, day, month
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
    let points: [Point]

    init(entries: [Entry], range: DateInterval, scale: Scale, now: Date = Date(),
         calendar: Calendar = .current) {
        self.scale = scale
        let included = entries.filter {
            $0.date >= range.start && $0.date < range.end && ($0.income != nil || $0.netCost != 0)
        }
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
        var start = range.start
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
