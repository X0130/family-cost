import SwiftUI

extension EnvironmentValues {
    @Entry var ledgerAccent: Color = .accentColor
}

enum HomeLayout {
    static let standard = "摘要,预算,常用"
    static func sections(_ value: String) -> [String] {
        let defaults = standard.components(separatedBy: ",")
        var result = [String]()
        for key in value.components(separatedBy: ",") + defaults where defaults.contains(key) && !result.contains(key) {
            result.append(key)
        }
        return result
    }
    static func tint(_ id: Int, dark: Bool) -> Color {
        switch id {
        case 1: return .blue
        case 2: return .indigo
        case 3: return .pink
        case 4: return .orange
        default: return LedgerPalette.pine
        }
    }
}

struct LedgerAppearanceSection: View {
    @AppStorage(LedgerAppearance.key) private var appearance = LedgerAppearance.system
    @Environment(\.dynamicTypeSize) private var textSize

    private var options: some View {
        Picker("外观模式", selection: $appearance) {
            ForEach(LedgerAppearance.allCases, id: \.self) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .labelsHidden()
    }

    var body: some View {
        Section("外观模式") {
            if textSize >= .xxLarge {
                options.pickerStyle(.inline)
            } else {
                options.pickerStyle(.segmented)
            }
        }
    }
}

struct HomePreferences: View {
    @AppStorage("fc15_localOnly") private var personal = false
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc18_show_budget") private var showBudget = true
    @AppStorage("fc18_show_pins") private var showPins = true
    @AppStorage("fc18_show_change") private var showChange = false
    @AppStorage("fc_theme_v13") private var theme = 0
    @AppStorage("fc_layout_v13") private var order = HomeLayout.standard
    @AppStorage("fc_defaults_v13") private var suggest = true
    @AppStorage("fc_icons_v13") private var icons = true
    @AppStorage("fc_color_amounts") private var colorAmounts = true
    @AppStorage("fc_personal_limit") private var budget = 0
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var input = ""
    @State private var error = ""
    @State private var icon = UIApplication.shared.alternateIconName ?? ""
    var body: some View {
        List {
            LedgerAppearanceSection()
            Section("主题色") {
                HStack {
                    ForEach(0..<5, id: \.self) { i in
                        Button { theme = i } label: {
                            Circle().fill(HomeLayout.tint(i, dark: false)).frame(width: 36, height: 36)
                                .overlay { if theme == i { Image(systemName: "checkmark").foregroundStyle(.white) } }
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.plain).accessibilityLabel(["松绿与杏色","海蓝","靛紫","玫瑰","橙色"][i])
                            .accessibilityAddTraits(theme == i ? .isSelected : [])
                    }
                }
                if UIApplication.shared.supportsAlternateIcons {
                    Picker("应用图标", selection: Binding(get: { icon }, set: { value in
                        UIApplication.shared.setAlternateIconName(value.isEmpty ? nil : value) { issue in
                            DispatchQueue.main.async {
                                if let issue { error = issue.localizedDescription }
                                else { icon = value; error = "" }
                            }
                        }
                    })) {
                        Text("经典").tag("")
                        Text("夜航").tag("NightIcon")
                        Text("晨光").tag("DawnIcon")
                    }
                }
                Toggle("逐笔着色", isOn: $colorAmounts)
                Toggle("显示商户图标", isOn: $icons)
            }
            if WidgetStore.defaults != nil {
                Section {
                    WidgetOptions(style:"Mini",title:"极简记账")
                    WidgetOptions(style:"Today",title:"今日消费")
                    WidgetOptions(style:"Assets",title:"资产概览")
                } header: { Text("桌面小组件") } footer: {
                    Text("应用锁和全局隐藏优先。资产按最近估值显示，日内变化以当天首次显示金额时为准。")
                }.onChange(of:budget) { WidgetSnapshot.refresh(scope:model.scope) }
            }
            Section("记账与首页") {
                Toggle("根据历史推荐分类和账户", isOn: $suggest)
                Toggle("预算进度",isOn:$showBudget)
                Toggle("常用账单",isOn:$showPins)
                Toggle("与上月同期对比",isOn:$showChange)
            }
            Section("首页顺序") {
                ForEach(HomeLayout.sections(order), id: \.self) { key in
                    Text(key == "常用" ? "常用账单" : key == "预算" ? "预算进度" : "收支摘要")
                }.onMove { source, destination in
                    var modules = HomeLayout.sections(order)
                    modules.move(fromOffsets: source, toOffset: destination)
                    order = modules.joined(separator: ",")
                }
            }.environment(\.editMode, .constant(.active))
            if model.scope != .family {
            Section {
                Toggle(isOn: $personal) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("默认打开我的账本")
                        Text("开启后，小组件只显示个人账本，家庭记账链接和持仓跨账本移动将停用。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                LabeledContent("个人月预算", value: budget > 0 ? MoneyFormat.display(budget, hidden: hidden) : "未设置")
                TextField("输入金额，填 0 关闭", text: $input).keyboardType(.decimalPad)
                Button("更新预算") {
                    guard let cents = MoneyFormat.parse(input), cents <= 99999999999 else { error = "请核对预算金额"; return }
                    budget = cents; input = ""; error = ""
                }.disabled(input.isEmpty)
            } footer: { Text("个人预算仅保存在本机。长按账单可设为常用。") }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }.navigationTitle("外观与偏好")
    }
}

struct CalendarPanel: View {
    @Environment(\.ledgerAccent) private var accent
    let rows: [TransactionRecord]
    let month: Date
    @Binding var chosen: Date?
    @Binding var expanded: Bool
    @AppStorage("fc_hide_amounts") private var hidden = false
    private let cal = Calendar.current

    var body: some View {
        let first = cal.dateInterval(of: .month, for: month)?.start ?? month
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 0
        let pad = (cal.component(.weekday, from: first) + 5) % 7
        let days = Dictionary(grouping: rows) { cal.startOfDay(for: $0.occurredDate) }
        DisclosureGroup(isExpanded: $expanded) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(["一","二","三","四","五","六","日"], id: \.self) { Text($0).foregroundStyle(.secondary).font(.caption) }
                ForEach(0..<(pad + count), id: \.self) { index in
                    if index < pad { Color.clear }
                    else if let day = cal.date(byAdding: .day, value: index - pad, to: first) {
                        let group = days[day] ?? []
                        let total = group.reduce(0) { $0 + $1.netCost }
                        let income = group.reduce(0) { $0 + ($1.type == .income ? $1.amountCents : 0) }
                        Button { chosen = chosen == day ? nil : day } label: {
                            VStack(spacing: 3) {
                                Text("\(index - pad + 1)").font(.subheadline.weight(cal.isDateInToday(day) ? .bold : .regular))
                                Text(total == 0 ? " " : hidden ? "•" : String(format:"%.2f",Double(-total)/100))
                                    .foregroundStyle(.primary)
                                    .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.45)
                                Text(income == 0 ? " " : hidden ? "•" : String(format:"+%.2f",Double(income)/100))
                                    .foregroundStyle(accent)
                                    .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.45)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(.primary)
                            .background(chosen == day ? accent.opacity(0.13) : group.isEmpty ? Color.clear : Color(.tertiarySystemFill),in:RoundedRectangle(cornerRadius:10))
                            .overlay { if chosen == day { RoundedRectangle(cornerRadius:10).strokeBorder(accent,lineWidth:1.5) } }
                        }.buttonStyle(.plain)
                    }
                }
            }
        } label: { Label(month.formatted(.dateTime.year().month(.wide)), systemImage: "calendar") }
    }
}

struct FavoritesBar: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_favorites_v13") private var pins = ""
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var items = [TransactionRecord]()
    let copy: (TransactionRecord) -> Void
    var body: some View {
        let visible = items.filter { model.scope == .all || ($0.isFamilyBill ? ViewScope.family : .personal) == model.scope }
        VStack(alignment:.leading,spacing:0) {
            if !visible.isEmpty && !hidden {

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(visible) { tx in
                            Button { copy(tx) } label: {
                                VStack(spacing:5) {
                                    MerchantBadge(tx:tx)
                                    Text(tx.merchant).font(.caption).lineLimit(1)
                                }.frame(width:66)
                            }.buttonStyle(.plain)
                            .contextMenu {
                                Button("移除常用", role: .destructive) { pins = pins.components(separatedBy: ",").filter { $0 != tx.id }.joined(separator: ",") }
                            }
                        }
                    }
                }
            }
        }
        .listRowInsets(visible.isEmpty ? EdgeInsets() : nil)
        .listRowBackground(visible.isEmpty ? Color.clear : LedgerPalette.panel)
        .environment(\.defaultMinListRowHeight,visible.isEmpty ? 0 : 44)
        .task(id: pins + ":" + String(model.dataRevision)) {
            do { items = try DatabaseManager.shared.pinnedTransactions(pins.components(separatedBy: ",").filter { !$0.isEmpty }) }
            catch { items = []; model.problem = error.localizedDescription }
        }
    }
}
