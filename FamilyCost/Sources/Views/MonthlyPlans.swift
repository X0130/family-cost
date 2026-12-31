import SwiftUI

struct MonthlyPlans: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    @Environment(\.scenePhase) private var phase
    @State private var now = Date()
    @State private var payments: [String: PlanPaymentState] = [:]
    @State private var add: PlanPreset?
    @State private var recording: RecurringItem?
    @State private var matching: RecurringItem?
    @State private var removing: RecurringItem?
    @State private var failed = false
    @State private var retry = 0

    private var key: String {
        "\(ScheduleMath.monthIndex(now))-\(model.scope.rawValue)-\(model.dataRevision)-\(retry)"
    }
    private func money(_ cents: Int) -> String { MoneyFormat.display(cents, hidden: hidden) }
    private var monthly: [RecurringItem] {
        model.visiblePlans.filter { $0.due(in: now) != nil }.sorted { $0.billingDay < $1.billingDay }
    }

    var body: some View {
        let current = monthly
        let later = model.visiblePlans.filter { $0.due(in: now) == nil && !$0.ended(on: now) }
        let ended = model.visiblePlans.filter { $0.ended(on: now) }
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(now.formatted(.dateTime.month(.wide)) + "固定支出计划")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(money(current.reduce(0) { $0 + $1.amountCents }))
                        .font(.largeTitle.bold().monospacedDigit()).foregroundStyle(LedgerPalette.pine)
                        .lineLimit(1).minimumScaleFactor(0.55)
                    if !current.isEmpty {
                        let booked = current.filter { payments[$0.id]?.booked == true }.count
                        let ready = current.allSatisfy { payments[$0.id] != nil }
                        Text(ready ? "共 \(current.count) 笔 · 已入账 \(booked) 笔" : "共 \(current.count) 笔")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 6)
                .listRowBackground(LedgerPalette.summary)
            }
            if failed {
                Button("账单状态读取失败，点此重试") { retry += 1 }
            }
            if model.visiblePlans.isEmpty {
                Section("新建计划") {
                    ForEach(PlanPreset.allCases, id: \.self) { option in
                        Button { add = option } label: {
                            Label(option.rawValue, systemImage: option.symbol).foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                }
            } else {
                if !current.isEmpty {
                    Section("本月安排") {
                        ForEach(current) { item in planRow(item) }
                    }
                }
                if !later.isEmpty {
                    Section("之后的计划") {
                        ForEach(later) { item in planRow(item) }
                    }
                }
                if !ended.isEmpty {
                    DisclosureGroup("已到期的计划（\(ended.count)）") {
                        ForEach(ended) { item in planRow(item) }
                    }
                }
            }
        }
        .modifier(LedgerWidth())
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("固定支出计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(PlanPreset.allCases) { option in
                        Button { add = option } label: { Label(option.rawValue,systemImage:option.symbol) }
                    }
                } label: { Label("新建固定支出计划", systemImage: "plus") }
            }
        }
        .sheet(item: $add) { option in AddRecurringSheet(scope: model.scope, preset: option) }
        .sheet(item: $recording) { item in PlanEntrySheet(item: item, month: now) }
        .sheet(item: $matching) { item in
            PlanMatchSheet(item: item, month: now) { retry += 1 }
        }
        .confirmationDialog("移除「\(removing?.name ?? "")」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("移除计划", role: .destructive) { model.deleteRecurringItem(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(item.personal ? "历史账单会保留。" : "家人的计划也会移除，历史账单会保留。")
        }
        .ledgerAlert(model)
        .onChange(of: phase) { _, value in if value == .active { now = Date() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .task(id: key) {
            let month = now
            failed = false
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try DatabaseManager.shared.paymentStates(current, in: month)
                }.value
                guard !Task.isCancelled else { return }
                payments = result
            } catch {
                guard !Task.isCancelled else { return }
                payments = [:]
                failed = true
            }
        }
    }

    private func planRow(_ item: RecurringItem) -> some View {
        let category = BillCategory.find(item.categoryId)
        let due = item.due(in: now)
        let expired = item.ended(on: now)
        let state = payments[item.id]
        return DisclosureGroup {
            if !expired {
                if due != nil && state == .pending {
                    Button("记入本月账单") { recording = item }
                }
                if due != nil && state == .similar {
                    Button("核对并关联已有账单") { matching = item }
                }
                if due != nil && (state == .linked || state == .outdated) {
                    Button("取消本机关联，保留账单") {
                        do {
                            try DatabaseManager.shared.matchPlan(item, month: now, billID: nil)
                            retry += 1
                        } catch { model.problem = error.localizedDescription }
                    }
                }
                if state?.booked != true || item.installmentCount == nil || item.period(in: now) != item.installmentCount {
                    PlanAutoSwitch(item: item)
                    Text("从开启当天起，打开应用或回到前台时补记到期支出。不关联账户，不发起付款。"
                         + (item.personal ? "" : "请家人都更新到新版，再选一台设备开启。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("移除计划", role: .destructive) { removing = item }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent {
                    Text(money(item.amountCents)).monospacedDigit().foregroundStyle(.primary)
                } label: {
                    Label(item.name, systemImage: category.symbol)
                }.font(.body.weight(.medium))
                Text(schedule(item, due: due)).font(.footnote).foregroundStyle(.secondary)
                if due != nil {
                    switch state {
                    case .recorded: Text("本期已入账").font(.footnote).foregroundStyle(LedgerPalette.pine)
                    case .linked: Text("本期已关联已有账单").font(.footnote).foregroundStyle(LedgerPalette.pine)
                    case .outdated: Text("关联账单已变更，暂停本期补记").font(.footnote).foregroundStyle(.secondary)
                    case .removed: Text("原账单已移除，不再补记").font(.footnote).foregroundStyle(.secondary)
                    case .similar: Text("已有同名同金额支出，已跳过自动入账").font(.footnote).foregroundStyle(.secondary)
                    case .pending:
                        Text("待入账").font(.footnote).foregroundStyle(LedgerPalette.apricot)
                    case nil: EmptyView()
                    }
                }
            }.padding(.vertical, 4)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("移除", role: .destructive) { removing = item }
            if due != nil && state == .pending {
                Button("入账") { recording = item }.tint(LedgerPalette.pine)
            }
        }
    }

    private func schedule(_ item: RecurringItem, due: Date?) -> String {
        var parts = [String]()
        if model.scope == .all { parts.append(item.personal ? "我的" : "家庭") }
        if let due {
            parts.append(due.formatted(.dateTime.month().day()))
        } else if item.ended(on: now) {
            parts.append("已停止排期")
        } else if let month = item.annualMonth {
            parts.append("每年 \(month) 月 \(item.billingDay) 日")
        } else { parts.append("下月起 · 每月 \(item.billingDay) 日") }
        if let count = item.installmentCount {
            if let index = item.period(in: now) {
                let booked = payments[item.id]?.booked == true
                let remaining = count - index + (booked ? 0 : 1)
                if remaining == 0 { parts.append("末期已记，计划结束") }
                else if booked { parts.append("剩余 \(remaining) 期") }
                else { parts.append("剩余 \(remaining) 期（含本期）") }
            } else { parts.append("共 \(count) 期") }
        }
        return parts.joined(separator: " · ")
    }
}

enum PlanPreset: String, Identifiable, CaseIterable {
    case car = "车贷", mortgage = "房贷", rent = "房租", subscription = "会员订阅", custom = "自定义"
    var id: String { rawValue }
    var category: String {
        switch self {
        case .car: return "car.loan"
        case .mortgage: return "housing.mortgage"
        case .rent: return "housing.rent"
        case .subscription: return "telecom.subscription"
        case .custom: return "utilities"
        }
    }
    var symbol: String { self == .custom ? "plus" : BillCategory.find(category).symbol }
}

struct AddRecurringSheet: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var personal: Bool
    @State private var name: String
    @State private var category: String
    @State private var amount = ""
    @State private var installments = ""
    @State private var firstMonth:Date
    @State private var advanced = false
    @State private var seeded: Bool
    let scanned: CaptureParser.Loan?
    let saved: (() -> Void)?
    @State private var cycle: RecurringCycle = .monthly
    @State private var day = 10
    @State private var month = Calendar.current.component(.month, from: Date())

    init(scope: ViewScope, preset: PlanPreset = .custom, scanned:CaptureParser.Loan? = nil,
         periods:String = "", saved:(() -> Void)? = nil) {
        self.scanned = scanned
        self.saved = saved
        _personal = State(initialValue: scope != .family)
        _name = State(initialValue: scanned?.name ?? (preset == .custom ? "" : preset.rawValue))
        _seeded = State(initialValue: scanned != nil || preset != .custom)
        _category = State(initialValue: scanned.map { PlanPreset(rawValue:$0.name)?.category ?? "other_expense" } ?? preset.category)
        _firstMonth = State(initialValue: scanned?.due ?? Date())
        if let scanned {
            _amount = State(initialValue:String(format:"%.2f",Double(scanned.cents)/100))
            _day = State(initialValue:Calendar.current.component(.day,from:scanned.due))
            _installments = State(initialValue:periods)
        }
    }

    private var cents: Int? { MoneyFormat.parse(amount.replacingOccurrences(of: ",", with: ".")) }
    private var count: Int? { cycle == .monthly ? Int(installments) : nil }
    private var validCount: Bool {
        cycle != .monthly || (!loan && installments.isEmpty) || (1...600).contains(count ?? 0)
    }
    private var first: Date {
        let c = Calendar.current
        if cycle == .monthly { return c.dateInterval(of:.month,for:firstMonth)?.start ?? firstMonth }
        let current = c.dateInterval(of: .month, for: Date())?.start ?? Date()
        let offset = (month - c.component(.month, from: current) + 12) % 12
        return c.date(byAdding:.month,value:offset,to:current) ?? current
    }
    private var loan: Bool { scanned != nil || category == "car.loan" || category == "housing.mortgage" }
    private var monthOptions: [Date] {
        let c = Calendar.current
        let base = c.dateInterval(of:.month,for:Date())?.start ?? Date()
        let choices = (0...11).compactMap { c.date(byAdding:.month,value:$0,to:base) }
        let extra = scanned.flatMap { c.dateInterval(of:.month,for:$0.due)?.start }
        return Array(Set(choices + [extra,first].compactMap{$0})).sorted()
    }
    private var title: String { seeded && !name.isEmpty ? name + "计划" : "新建固定支出计划" }
    @ViewBuilder private var details: some View {
                    LabeledContent("名称") {
                        TextField("车贷、房贷或订阅", text: $name).multilineTextAlignment(.trailing)
                            .onChange(of: name) { _, title in
                                guard category == "utilities", let option = PlanPreset(rawValue: title),
                                      option != .custom else { return }
                                category = option.category
                                if loan { cycle = .monthly }
                            }
                    }
                    CategoryButton(kind: .expense, value: category) { id in
                        category = id
                        if loan { cycle = .monthly }
                    }
    }
    private var scheduleText: String {
        guard let due = ScheduleMath.due(in:first,day:day,annualMonth:nil) else { return "" }
        let start = due.formatted(date:.abbreviated,time:.omitted)
        guard let count, validCount, let end = ScheduleMath.lastDue(first:first,count:count,day:day) else { return "首期 " + start }
        return start + " 至 " + end.formatted(date:.abbreviated,time:.omitted) + "，共 \(count) 期。"
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.scope == .all {
                        Picker("所属账本", selection: $personal) {
                            Text("我的").tag(true)
                            Text("家庭").tag(false)
                        }
                    }
                    if !seeded {
                        Menu {
                            ForEach(PlanPreset.allCases) { option in
                                Button {
                                    name = option == .custom ? "" : option.rawValue
                                    category = option.category
                                    cycle = .monthly
                                    seeded = option != .custom
                                } label: { Label(option.rawValue, systemImage: option.symbol) }
                            }
                        } label: { Label("从车贷、房租等模板开始", systemImage: "square.grid.2x2") }
                        details
                    }
                    LabeledContent(loan ? "月供（元）" : "金额（元）") {
                        TextField("0.00", text: $amount).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    if !loan {
                        Picker("周期", selection: $cycle) {
                            ForEach(RecurringCycle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    }
                    if cycle == .yearly {
                        Picker("月份", selection: $month) {
                            ForEach(1...12, id: \.self) { Text("\($0) 月").tag($0) }
                        }
                    } else {
                        Picker("首期",selection:Binding(get:{ first },set:{ firstMonth = $0 })) {
                            ForEach(monthOptions,id:\.self) { option in
                                Text(Calendar.current.isDate(option,equalTo:Date(),toGranularity:.month) ? "本月" :
                                        option.formatted(.dateTime.year().month())).tag(option)
                            }
                        }
                    }
                    Picker(loan ? "还款日" : "记账日", selection: $day) {
                        ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                    }
                    if cycle == .monthly {
                        LabeledContent("剩余期数（含首期）") {
                            TextField(loan ? "含首期，如 24" : "留空则长期重复", text: $installments)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        if !validCount && !installments.isEmpty {
                            Text("请输入 1 至 600 的整数，包含首期").font(.footnote).foregroundStyle(.red)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scheduleText)
                        if let due = ScheduleMath.due(in:first,day:day,annualMonth:nil), due < Calendar.current.startOfDay(for:Date()) {
                            Text("首期已过，请核对月份。保存后可手动入账。")
                        }
                        if day > 28 { Text("短月按月末计算。") }
                        if scanned != nil { Text("请确认每月金额相同，剩余期数需自行核对。") }
                    }
                }
                if seeded {
                    Section {
                        DisclosureGroup("更多设置",isExpanded:$advanced) { details }
                    }
                }
                Section {
                    Text((personal ? "仅本机可见。" : "家人可见。") + "保存后不自动记账。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.listRowBackground(Color.clear)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let cents, validCount else { return }
                        if model.addRecurringItem(name: name, cents: cents, cycle: cycle, billingDay: day,
                            billingMonth: month, categoryId: category, personal: personal, first: first, installments: count) {
                            dismiss()
                            saved?()
                        }
                    }.disabled(!validCount || (cents ?? 0) <= 0 || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .ledgerAlert(model)
        }
    }
}

private struct PlanAutoSwitch: View {
    let item: RecurringItem
    @EnvironmentObject private var model: AppViewModel
    @State private var on = false
    private var key: String { "fc_recurring_start_" + item.id }
    var body: some View {
        Toggle("自动入账", isOn: Binding(get: { on }, set: { value in
            on = value
            if value {
                UserDefaults.standard.set(Date(), forKey: key)
                model.runScheduledBills()
            } else { UserDefaults.standard.removeObject(forKey: key) }
        }))
        .onAppear { on = UserDefaults.standard.object(forKey: key) != nil }
    }
}

private struct PlanMatchSheet: View {
    let item: RecurringItem
    let month: Date
    let updated: () -> Void
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var choices: [TransactionRecord] = []
    @State private var selection = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(choices) { bill in
                        Button {
                            selection = bill.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(bill.merchant)
                                    Text(bill.occurredDate.formatted(date: .abbreviated, time: .shortened)
                                         + " · " + bill.paymentLabel)
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(MoneyFormat.display(bill.amountCents, hidden: hidden))
                                Image(systemName: selection == bill.id ? "checkmark.circle.fill" : "circle")
                            }
                        }.buttonStyle(.plain)
                        .accessibilityAddTraits(selection == bill.id ? .isSelected : [])
                    }
                } footer: {
                    Text("仅在本机标记本期已入账，不会新增或修改账单。")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
            }
            .navigationTitle("核对已有账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关联") {
                        guard model.visiblePlans.contains(item),
                              Calendar.current.isDate(month, equalTo: Date(), toGranularity: .month)
                        else { error = "计划或月份已变更，请重新打开。"; return }
                        do {
                            try DatabaseManager.shared.matchPlan(item, month: month, billID: selection)
                            updated()
                            dismiss()
                        } catch let issue { error = issue.localizedDescription }
                    }.disabled(selection.isEmpty)
                }
            }
            .task {
                do {
                    choices = try DatabaseManager.shared.planCandidates(item, month: month)
                    if choices.isEmpty { error = "没有可关联的普通支出，请在账单中核对重复记录或其他计划。" }
                } catch let issue { error = issue.localizedDescription }
            }
        }
    }
}

private struct PlanEntrySheet: View {
    let item: RecurringItem
    let month: Date
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var accountID = ""
    private var accounts: [AccountBalanceSummary] {
        item.personal ? model.privateAccounts : model.sharedAccounts
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(item.name, value: MoneyFormat.display(item.amountCents, hidden: hidden))
                    LabeledContent("记入账本", value: item.personal ? "我的" : "家庭")
                    Picker("付款账户", selection: $accountID) {
                        Text("不关联账户").tag("")
                        ForEach(accounts) { account in Text(account.account.name).tag(account.id) }
                    }
                } footer: {
                    Text("按今天的日期记录本期支出。只记账，不会发起付款。")
                }
            }
            .navigationTitle("确认入账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("入账") {
                        guard Calendar.current.isDate(month, equalTo: Date(), toGranularity: .month) else {
                            model.problem = "月份已切换，请重新打开本期计划"
                            return
                        }
                        let selected = accounts.first { $0.id == accountID }?.account
                        guard accountID.isEmpty || selected != nil else {
                            model.problem = "账户已变更，请重新选择"
                            return
                        }
                        if model.recordRecurringItemNow(item, account: selected) { dismiss() }
                    }
                }
            }
            .ledgerAlert(model)
        }
        .presentationDetents([.medium, .large])
    }
}
