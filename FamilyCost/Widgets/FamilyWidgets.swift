import SwiftUI
import WidgetKit
import AppIntents

struct Snapshot: TimelineEntry {
    let date: Date
    var amounts: [String] = []
}

struct BudgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> Snapshot { Snapshot(date: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) {
        completion(read())
    }

    private func read() -> Snapshot {
        let today = Calendar.current.startOfDay(for: Date())
        let data = WidgetStore.defaults?.stringArray(forKey: "snapshot") ?? []
        guard data.count == 3, data.last == String(Int(today.timeIntervalSince1970)) else { return Snapshot(date: Date()) }
        return Snapshot(date: Date(), amounts: data)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) {
        let tomorrow = Calendar.current.dateInterval(of: .day, for: Date())?.end ?? Date().addingTimeInterval(86400)
        completion(Timeline(entries: [read(), Snapshot(date: tomorrow)], policy: .after(tomorrow)))
    }
}

struct BudgetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FamilyCostToday", provider: BudgetProvider()) { entry in
            BudgetFace(entry: entry)
                .widgetURL(URL(string: "familycost-i4://expense"))
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("家庭账本")
        .description("查看今天的家庭净支出和剩余预算，轻点记一笔。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct BudgetFace: View {
    @Environment(\.widgetFamily) private var family
    let entry: Snapshot
    var body: some View {
        if family == .accessoryCircular {
            Image(systemName: "plus.circle.fill").font(.title).accessibilityLabel("记一笔")
        } else if family == .accessoryRectangular {
            Label("记一笔", systemImage: "plus.circle.fill").font(.headline)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("家庭 · 今日支出").font(.caption)
                    Spacer()
                    Image(systemName: "plus.circle.fill").foregroundStyle(.teal)
                }
                if entry.amounts.count == 3 {
                    Text(entry.amounts[0]).font(.title2.bold()).privacySensitive()
                    Text("预算剩余").font(.caption).foregroundStyle(.secondary)
                    Text(entry.amounts[1]).font(.headline).privacySensitive()
                } else {
                    Text("记一笔").font(.title2.bold())
                    Text("打开应用更新").font(.caption)
                }
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
        }
    }
}

struct EntryControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "FamilyCostAdd") {
            ControlWidgetButton(action: OpenEntryIntent()) {
                Label("记一笔", systemImage: "plus.circle.fill")
            }
        }
        .displayName("记一笔")
    }
}

@main struct FamilyWidgets: WidgetBundle {
    var body: some Widget {
        BudgetWidget()
        EntryControl()
    }
}
