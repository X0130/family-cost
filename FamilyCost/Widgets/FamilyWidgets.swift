import SwiftUI
import WidgetKit
import AppIntents

struct Snapshot: TimelineEntry {
    let date: Date
    var amounts: WidgetAmounts?
    var sharedContainer = true
}

struct BudgetProvider: TimelineProvider {
    var style = "Today"
    func placeholder(in context:Context) -> Snapshot { Snapshot(date:Date()) }

    func getSnapshot(in context:Context,completion:@escaping (Snapshot) -> Void) {
        completion(read(at:Date()))
    }

    private func read(at date:Date) -> Snapshot {
        guard let store = WidgetStore.defaults else { return Snapshot(date:date,sharedContainer:false) }
        let key = style == "Today" ? WidgetAmounts.key : "fc18_" + style
        let value = WidgetAmounts.load(from:store,key:key)
        if style == "Assets" && value?.day != Calendar.current.startOfDay(for:date) {
            return Snapshot(date:date)
        }
        return Snapshot(date:date,amounts:value?.forDay(date))
    }

    func getTimeline(in context:Context,completion:@escaping (Timeline<Snapshot>) -> Void) {
        let now = Date()
        let tomorrow = Calendar.current.dateInterval(of:.day,for:now)?.end ?? now.addingTimeInterval(86400)
        completion(Timeline(entries:[read(at:now),read(at:tomorrow)],policy:.after(tomorrow)))
    }
}

struct BudgetWidget: Widget {
    var style = "Today"
    private static func destination(_ ledger: String?) -> URL? {
        let base = WidgetStore.scheme + "://expense"
        switch ledger {
        case "家庭": return URL(string: base + "?book=family")
        case "我的": return URL(string: base + "?book=personal")
        default: return URL(string: base)
        }
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind:"FamilyCost" + style,provider:BudgetProvider(style:style)) { entry in
            BudgetFace(entry:entry,style:style)
                .widgetURL(Self.destination(entry.amounts?.ledger))
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName(Text(style == "Assets" ? "资产概览" : style == "Mini" ? "极简记账" : "今日消费"))
        .description(Text(style == "Assets" ? "最近估值、今日理财盈亏与日内变化。在外观与偏好中启用金额。" : style == "Mini" ? "今日消费，轻点记一笔。" : "今日消费、本月净支出和预算剩余。"))
        .supportedFamilies(style == "Today" ? [.systemSmall,.systemMedium,.accessoryCircular,.accessoryRectangular] : [.systemSmall,.systemMedium])
    }
}

struct BudgetFace: View {
    @Environment(\.widgetFamily) private var family
    let entry: Snapshot
    let style: String
    private var title:String {
        if let value = entry.amounts { return value.ledger + (style == "Assets" ? " · 净资产估值" : " · 今日消费") }
        return style == "Assets" ? "净资产估值" : "今日消费"
    }
    private var plus:some View {
        Image(systemName:"plus.circle.fill").font(.title3).foregroundStyle(.teal)
            .widgetAccentable().accessibilityLabel("记一笔")
    }
    @ViewBuilder private var accessory:some View {
        if family == .accessoryCircular {
            VStack(spacing:1) {
                Text("今日消费").font(.system(size:10,weight:.medium))
                Text(entry.amounts?.spent ?? "—").font(.system(size:14,weight:.bold,design:.rounded)).privacySensitive()
            }.frame(maxWidth:.infinity).accessibilityLabel(title + " " + (entry.amounts?.spent ?? "打开应用更新")).privacySensitive()
        } else {
            VStack(alignment:.leading,spacing:2) {
                HStack(spacing:4) {
                    Text(title).font(.caption.weight(.medium))
                    Spacer(minLength:2)
                    Image(systemName:"plus.circle.fill").accessibilityLabel("记一笔")
                }
                if let value = entry.amounts {
                    Text(value.spent).font(.headline.bold()).privacySensitive()
                } else { Text("打开应用更新").font(.caption) }
            }
        }
    }
    private func secondary(_ title:String,_ amount:String) -> some View {
        HStack(spacing:5) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Spacer(minLength:1)
            Text(amount).font(.caption.weight(.semibold)).privacySensitive()
        }
    }
    @ViewBuilder private var home:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:4) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength:0)
                plus
            }
            if let value = entry.amounts {
                let label = value.hasBudget ? "预算剩余" : "本月净支出"
                if style == "Mini" {
                    Spacer()
                    Text(value.spent).font(.system(size:32,weight:.bold,design:.rounded)).privacySensitive()
                    Spacer()
                    Label("记一笔",systemImage:"square.and.pencil").font(.subheadline.bold()).foregroundStyle(.teal)
                } else if style == "Assets" {
                    Text(value.spent).font(.system(size:25,weight:.bold,design:.rounded)).privacySensitive()
                    Spacer(minLength:0)
                    secondary("今日盈亏",value.net)
                    secondary("日内变化",value.monthly)
                } else if family == .systemMedium {
                    HStack(spacing:16) {
                        Text(value.spent).font(.system(size:30,weight:.bold,design:.rounded))
                            .frame(maxWidth:.infinity,alignment:.leading).privacySensitive()
                        Divider().frame(height:62)
                        VStack(spacing:10) {
                            secondary("月净支出",value.net)
                            secondary(value.hasBudget ? label : "预算",value.hasBudget ? value.monthly : "未设置")
                        }.frame(maxWidth:.infinity)
                    }.frame(maxHeight:.infinity)
                } else {
                    Text(value.spent).font(.system(size:26,weight:.bold,design:.rounded)).privacySensitive()
                    Spacer(minLength:0)
                    secondary("月净支出",value.net)
                    secondary(value.hasBudget ? label : "预算",value.hasBudget ? value.monthly : "未设置")
                }
            } else {
                Text("—").font(.title.bold())
                Text(entry.sharedContainer ? "打开应用更新" : "未连接共享数据").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }
    var body: some View {
        Group {
            if family == .accessoryCircular || family == .accessoryRectangular { accessory }
            else { home }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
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
        BudgetWidget(style:"Mini")
        BudgetWidget(style:"Assets")
        EntryControl()
    }
}
