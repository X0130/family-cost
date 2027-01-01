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
    @AppStorage("fc_start_ledger") private var startLedger = ""
    @AppStorage("fc15_localOnly") private var personalOnly = false
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc18_show_budget") private var showBudget = true
    @AppStorage("fc18_show_pins") private var showPins = true
    @AppStorage("fc18_show_change") private var showChange = false
    @AppStorage("fc_theme_v13") private var theme = 0
    @AppStorage("fc_layout_v13") private var order = HomeLayout.standard
    @AppStorage("fc_defaults_v13") private var suggest = true
    @AppStorage("fc_icons_v13") private var icons = true
    @AppStorage("fc_color_amounts") private var colorAmounts = true
    @AppStorage("fc_default_ledger") private var defaultLedger = "family"
    @State private var error = ""
    @State private var rememberedKeys = [String]()
    @State private var resetAccounts = false
    private func loadAccounts() {
        rememberedKeys = UserDefaults.standard.dictionaryRepresentation().keys.filter {
            $0.hasPrefix(TransactionRecord.accountPreferencePrefix)
        }.sorted()
    }
    @State private var icon = UIApplication.shared.alternateIconName ?? ""
    var body: some View {
        List {
            Section("记一笔") {
                if model.scope == .all {
                    Picker("「全部」默认记入", selection: $defaultLedger) {
                        Text("家庭账本").tag("family")
                        Text("个人账本").tag("personal")
                    }
                }
                if model.scope != .personal { EntryPreferences(family:true, showScope:model.scope == .all) }
                if model.scope != .family { EntryPreferences(family:false, showScope:model.scope == .all) }
            }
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
                }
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
            Section {
                Picker("启动时打开",selection:$startLedger) {
                    Text("上次使用的账本").tag("")
                    ForEach(ViewScope.allCases,id:\.self) { scope in Text(scope.rawValue).tag(scope.rawValue) }
                }
                Toggle("家庭自动记账",isOn:Binding(
                    get:{ !personalOnly },
                    set:{ enabled in
                        personalOnly = !enabled
                        PlanRefresh.schedule(model.recurringItems)
                    }))
            } footer: {
                Text("关闭后，自动记账只记入个人账本，小荷包通知和家庭计划自动入账暂停。小组件、记账链接和持仓移动也仅限个人账本。")
            }
            if !rememberedKeys.isEmpty {
                Section {
                    Button("取消记住入账账户") { resetAccounts = true }
                        .confirmationDialog("清除本机自动记账时记住的账户？",isPresented:$resetAccounts,titleVisibility:.visible) {
                            Button("清除账户偏好",role:.destructive) {
                                for key in rememberedKeys { UserDefaults.standard.removeObject(forKey:key) }
                                loadAccounts()
                            }
                        } message: {
                            Text("已有账单不变。以后会重新匹配账户，无法确定的账单进入「待核对」。")
                        }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }.navigationTitle("记账与外观")
        .onAppear { loadAccounts() }
    }
}

struct EntryPreferences: View {
    let family: Bool
    let showScope: Bool
    @AppStorage("fc15_entry_grid") private var legacyGrid = false
    @AppStorage("fc15_entry_note") private var legacyNote = true
    @AppStorage("fc17_family_grid") private var familyGrid: Bool?
    @AppStorage("fc17_personal_grid") private var personalGrid: Bool?
    @AppStorage("fc17_family_note") private var familyNote: Bool?
    @AppStorage("fc17_personal_note") private var personalNote: Bool?
    @AppStorage("fc17_family_recents") private var familyRecents = true
    @AppStorage("fc17_personal_recents") private var personalRecents = true
    private var prefix: String { showScope ? (family ? "家庭 · " : "我的 · ") : "" }
    private var mode: Binding<Int> {
        Binding(get:{
            if (family ? familyGrid : personalGrid) ?? legacyGrid { return 2 }
            return (family ? familyRecents : personalRecents) ? 1 : 0
        },set:{ value in
            if family { familyGrid = value == 2; familyRecents = value == 1 }
            else { personalGrid = value == 2; personalRecents = value == 1 }
        })
    }
    var body: some View {
        Picker(prefix + "常用分类",selection:mode) {
            Text("关闭").tag(0)
            Text("最近常用").tag(1)
            Text("网格").tag(2)
        }
        Toggle(prefix + "显示备注栏",isOn:Binding(get:{
            (family ? familyNote : personalNote) ?? legacyNote
        },set:{ if family { familyNote = $0 } else { personalNote = $0 } }))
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
