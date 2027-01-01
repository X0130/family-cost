import SwiftUI

private struct PendingPeriod: Identifiable {
    let item: RecurringItem
    let month: Date
    var id: String { item.paymentID(month) }
}

struct MonthlyPlans: View {
    @State private var earlier:PendingPeriod?
    private var previous:[PendingPeriod] {
        let index = ScheduleMath.monthIndex(now)
        var result = [PendingPeriod]()
        for item in model.visiblePlans {
            for stamp in model.deferredMonths[item.id] ?? [] where stamp < index {
                if let date = ScheduleMath.startOfMonth(stamp) {
                    result.append(PendingPeriod(item:item,month:date))
                }
            }
        }
        return result.sorted { $0.month < $1.month }
    }
    @ViewBuilder private var earlierSection:some View {
        let prior = previous
        if !prior.isEmpty {
            Section("往期待核对") {
                ForEach(prior) { period in
                    Button { earlier = period } label: {
                        LabeledContent(period.item.name,value:period.month.formatted(.dateTime.year().month()))
                    }
                }
            }
        }
    }
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    @Environment(\.scenePhase) private var phase
    @State private var now = Date()
    @State private var payments: [String: PlanPaymentState] = [:]
    @State private var add: PlanPreset?
    @State private var recording: RecurringItem?
    @State private var revision: PlanRevision?
    @State private var matching: RecurringItem?
    @State private var removing: RecurringItem?
    @State private var repairing:RecurringItem?
    @State private var billDetail:TransactionRecord?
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
            if !current.isEmpty {
                Section { PlanMonthSummary(items:current,payments:payments,hidden:hidden) }
            }
            earlierSection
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
        .navigationTitle("定期计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(PlanPreset.allCases) { option in
                        Button { add = option } label: { Label(option.rawValue,systemImage:option.symbol) }
                    }
                } label: { Label("新建定期计划", systemImage: "plus") }
            }
        }
        .sheet(item: $add) { option in AddRecurringSheet(scope: model.scope, preset: option) }
        .sheet(item: $recording) { item in PlanEntrySheet(item: item, month: now) }
        .sheet(item:$repairing) { item in PlanTransferRepair(item:item) }
        .sheet(item:$billDetail,onDismiss:{ retry += 1 }) { bill in TransactionDetail(tx:bill) }
        .sheet(item:$revision) { edit in
            AddRecurringSheet(scope:model.scope,revision:edit)
        }
        .sheet(item:$earlier) { period in
            PlanMatchSheet(item:period.item,month:period.month) {
                model.clearDeferred(period.item,month:period.month)
                retry += 1
            }
        }
        .sheet(item: $matching) { item in
            PlanMatchSheet(item: item, month: now) {
                model.clearDeferred(item,month:now)
                retry += 1
            }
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
                for item in current where result[item.id]?.booked == true || result[item.id] == .removed {
                    model.clearDeferred(item,month:month)
                }
            } catch {
                guard !Task.isCancelled else { return }
                payments = [:]
                failed = true
            }
        }
    }

    private func status(_ item:RecurringItem) -> String {
        if item.isTransfer && model.planPair(item) == nil { return "请重选转账账户" }
        let account = model.planAccounts(personal:item.personal).first { $0.id == item.paymentAccountID }
        if item.automaticFrom != nil && !item.paymentAccountID.isEmpty && account == nil {
            return "已暂停 · 请重新选择扣款账户"
        }
        if model.deferredMonths[item.id]?.contains(ScheduleMath.monthIndex(now)) == true {
            return "本期待核对 · 请手动确认入账"
        }
        guard let start = item.automaticFrom, let due = item.due(in:now),
              due >= Calendar.current.startOfDay(for:start) else { return "待入账" }
        if item.isTransfer { return "到期自动入账" }
        return "到期自动入账 · " + (account?.name ?? "未关联账户")
    }

    private func openBill(_ item:RecurringItem) {
        do {
            guard let bill = try DatabaseManager.shared.planBill(item,month:now) else {
                retry += 1
                model.problem = "本期账单已移除或关联已变更，请核对计划状态。"
                return
            }
            billDetail = bill
        } catch { model.problem = error.localizedDescription }
    }

    private func planRow(_ item: RecurringItem) -> some View {
        let category = BillCategory.find(item.categoryId)
        let due = item.due(in: now)
        let expired = item.ended(on: now)
        let state = payments[item.id]
        let broken = item.isTransfer && model.planPair(item) == nil
        return DisclosureGroup {
            if due != nil && state?.booked == true {
                Button("查看本期账单") { openBill(item) }
            }
            if broken && (!expired || model.deferredMonths[item.id]?.isEmpty == false) {
                Button("重选转账账户") { repairing = item }
            }
            if !expired {
                if due != nil && state == .pending && !broken {
                    Button(model.deferredMonths[item.id]?.contains(ScheduleMath.monthIndex(now)) == true
                           ? "确认补记本期" : "记入本月账单") { recording = item }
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
                if !broken, let change = PlanRevision(item:item,month:now,state:state) {
                    Button("调整后续计划") { revision = change }
                }
                if state?.booked != true || item.installmentCount == nil || item.period(in: now) != item.installmentCount {
                    PlanAutoSwitch(item: item)
                }
            }
            Button("移除计划", role: .destructive) { removing = item }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent {
                    Text(money(item.amountCents)).monospacedDigit().foregroundStyle(.primary)
                } label: {
                    Label(item.name,systemImage:item.isTransfer ? "arrow.left.arrow.right" : category.symbol)
                }.font(.body.weight(.medium))
                if item.isTransfer {
                    PlanRoute(item:item).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(schedule(item, due: due)).font(.footnote).foregroundStyle(.secondary)
                if due != nil {
                    switch state {
                    case .recorded: Text("本期已入账").font(.footnote).foregroundStyle(LedgerPalette.pine)
                    case .linked: Text("本期已关联已有账单").font(.footnote).foregroundStyle(LedgerPalette.pine)
                    case .outdated: Text("关联账单已变更，暂停本期补记").font(.footnote).foregroundStyle(.secondary)
                    case .removed: Text("原账单已移除，不再补记").font(.footnote).foregroundStyle(.secondary)
                    case .similar: Text("有同额账单待核对 · 已暂停本期补记").font(.footnote).foregroundStyle(LedgerPalette.apricot)
                    case .pending:
                        if !broken { Text(status(item)).font(.footnote).foregroundStyle(LedgerPalette.apricot) }
                    case nil: EmptyView()
                    }
                }
            }.padding(.vertical, 4)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("移除", role: .destructive) { removing = item }
            if due != nil && state == .pending && !broken {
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
        } else if let first = item.firstMonth.flatMap({ ScheduleMath.startOfMonth($0) }),
                  let date = item.due(in:first) {
            parts.append(date.formatted(date:.abbreviated,time:.omitted) + " 首期")
        } else { parts.append("每月 \(item.billingDay) 日") }
        if let count = item.installmentCount {
            if let index = item.period(in: now) {
                let booked = payments[item.id]?.booked == true
                let remaining = count - index + (booked ? 0 : 1)
                if remaining == 0 { parts.append("末期已记，计划结束") }
                else if booked { parts.append("剩余 \(remaining) 期") }
                else { parts.append("剩余 \(remaining) 期（含本期）") }
            } else { parts.append("共 \(count) 期") }
            if !item.ended(on:now), let first = item.firstMonth.flatMap({ ScheduleMath.startOfMonth($0) }),
               let end = ScheduleMath.lastDue(first:first,count:count,day:item.billingDay) {
                parts.append(end.formatted(date:.abbreviated,time:.omitted) + " 末期")
            }
        }
        return parts.joined(separator: " · ")
    }
}

enum PlanPreset: String, Identifiable, CaseIterable {
    case transfer = "固定转账"
    case car = "车贷", mortgage = "房贷", rent = "房租", subscription = "会员订阅", custom = "自定义"
    var id: String { rawValue }
    var category: String {
        switch self {
        case .transfer: return "transfer"
        case .car: return "car.loan"
        case .mortgage: return "housing.mortgage"
        case .rent: return "housing.rent"
        case .subscription: return "telecom.subscription"
        case .custom: return "utilities"
        }
    }
    var symbol: String { self == .custom ? "plus" : BillCategory.find(category).symbol }
}

struct PlanRevision: Identifiable {
    let item: RecurringItem
    let first: Date
    let count: Int?
    var id:String { item.id }

    init?(item:RecurringItem,month:Date,state:PlanPaymentState?) {
        let current = ScheduleMath.monthIndex(month)
        var start = max(current,item.firstMonth ?? current)
        if item.due(in:month) != nil {
            guard let state, state != .similar, state != .outdated else { return nil }
            if state != .pending { start += 1 }
        }
        if let annual = item.annualMonth {
            start += (annual - (start % 12 + 1) + 12) % 12
        }
        guard let date = ScheduleMath.startOfMonth(start), !item.ended(on:date) else { return nil }
        self.item = item
        first = date
        if let total = item.installmentCount, let origin = item.firstMonth {
            count = total - (start - origin)
        } else { count = nil }
    }
}

struct AddRecurringSheet: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var personal: Bool
    @State private var automatic = false
    @State private var accountID = ""
    @State private var targetID = ""
    @State private var name: String
    @State private var category: String
    @State private var amount = ""
    @State private var installments = ""
    @State private var firstMonth:Date
    @State private var advanced = false
    @State private var seeded: Bool
    let scanned: CaptureParser.Loan?
    let revision:PlanRevision?
    @State private var periodEdited = false
    @State private var singlePayment = false
    let saved: (() -> Void)?
    @State private var cycle: RecurringCycle = .monthly
    @State private var day = 10
    @State private var month = Calendar.current.component(.month, from: Date())

    init(scope: ViewScope, preset: PlanPreset = .custom, scanned:CaptureParser.Loan? = nil,
         periods:String = "", revision:PlanRevision? = nil, saved:(() -> Void)? = nil) {
        self.revision = revision
        self.scanned = scanned
        self.saved = saved
        _personal = State(initialValue: scope != .family)
        _name = State(initialValue: scanned?.name ?? (preset == .custom ? "" : preset.rawValue))
        _seeded = State(initialValue: scanned != nil || preset != .custom)
        let template = scanned.flatMap { PlanPreset(rawValue:$0.name) }
        let loanCategory = template == .car || template == .mortgage ? template?.category : nil
        _category = State(initialValue:scanned == nil ? preset.category : (loanCategory ?? "other_expense"))
        _firstMonth = State(initialValue: scanned?.due ?? Date())
        if let scanned {
            _amount = State(initialValue:String(format:"%.2f",Double(scanned.cents)/100))
            _day = State(initialValue:Calendar.current.component(.day,from:scanned.due))
            let suggested = scanned.periods(monthly:scanned.cents)
            _installments = State(initialValue:periods.isEmpty ? suggested.map { String($0) } ?? "" : periods)
            _periodEdited = State(initialValue:!periods.isEmpty)
            _singlePayment = State(initialValue:periods.isEmpty && suggested == nil)
        } else if let revision {
            let old = revision.item
            _personal = State(initialValue:old.personal)
            _automatic = State(initialValue:old.automaticFrom != nil)
            _accountID = State(initialValue:old.paymentAccountID)
            _targetID = State(initialValue:old.transferToID ?? "")
            _name = State(initialValue:old.name)
            _seeded = State(initialValue:true)
            _category = State(initialValue:old.categoryId)
            _firstMonth = State(initialValue:revision.first)
            _cycle = State(initialValue:old.cycle)
            _day = State(initialValue:old.billingDay)
            _month = State(initialValue:old.annualMonth ?? Calendar.current.component(.month,from:revision.first))
            _amount = State(initialValue:String(format:"%.2f",Double(old.amountCents)/100))
            _installments = State(initialValue:revision.count.map { String($0) } ?? "")
        }
    }

    private var cents: Int? { MoneyFormat.parse(amount.replacingOccurrences(of: ",", with: ".")) }
    private var count: Int? { cycle == .monthly ? (singlePayment ? 1 : Int(installments)) : nil }
    private var estimating: Bool {
        scanned != nil && scanned?.statedPeriods == nil && !periodEdited && !singlePayment && count != nil
    }
    private var validCount: Bool {
        cycle != .monthly || (!loan && installments.isEmpty) || (1...600).contains(count ?? 0)
    }
    private var first: Date {
        let c = Calendar.current
        if cycle == .monthly { return c.dateInterval(of:.month,for:firstMonth)?.start ?? firstMonth }
        if let revision { return revision.first }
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
        let options = Array(Set(choices + [extra,first].compactMap{$0})).sorted()
        if let revision { return options.filter { $0 >= revision.first } }
        return options
    }
    private var transfer:Bool { category == "transfer" }
    private var canSave:Bool {
        guard validCount, (cents ?? 0) > 0, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        return !transfer || PlanTransferFields.valid(model.planAccounts(personal:personal),from:accountID,to:targetID)
    }
    private var title:String {
        if revision != nil { return "调整后续计划" }
        if transfer { return "固定转账" }
        return seeded && !name.isEmpty ? name + "计划" : "新建定期计划"
    }
    @ViewBuilder private var details: some View {
                    LabeledContent("名称") {
                        TextField(transfer ? "例如每月储蓄" : "车贷、房贷或订阅", text: $name).multilineTextAlignment(.trailing)
                            .onChange(of: name) { _, title in
                                guard category == "utilities", let option = PlanPreset(rawValue: title),
                                      option != .custom && option != .transfer else { return }
                                category = option.category
                                if loan && revision == nil { cycle = .monthly }
                            }
                    }
                    if !transfer {
                        CategoryButton(kind: .expense, value: category) { id in
                            category = id
                            if loan && revision == nil { cycle = .monthly }
                        }
                    }
    }
    private var scheduleText: String {
        guard let due = ScheduleMath.due(in:first,day:day,annualMonth:nil) else { return "" }
        let start = due.formatted(date:.abbreviated,time:.omitted)
        if singlePayment { return "仅安排 " + start + " 这一期" }
        guard let count, validCount, let end = ScheduleMath.lastDue(first:first,count:count,day:day) else { return "首期 " + start }
        let label = estimating ? "预计至" : "至"
        return start + " " + label + " " + end.formatted(date:.abbreviated,time:.omitted)
    }
    var body: some View {
        NavigationStack {
            Form {
                if model.scope == .all && revision == nil {
                    Section {
                        Picker("所属账本", selection: $personal) {
                            Text("我的").tag(true)
                            Text("家庭").tag(false)
                        }
                    }
                }
                if transfer {
                    PlanTransferFields(personal:personal,source:$accountID,target:$targetID)
                }
                Section {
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
                        } label: { Label("选择转账、车贷等模板", systemImage: "square.grid.2x2") }
                        details
                    }
                    if scanned != nil {
                        Picker("还款安排", selection:$singlePayment) {
                            Text("每月同额").tag(false)
                            Text("仅本期").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    LabeledContent(loan && !singlePayment ? "月供（元）" : "金额（元）") {
                        TextField("0.00", text: $amount).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).monospacedDigit()
                            .onChange(of:cents) { _, value in
                                guard let scanned, !periodEdited else { return }
                                installments = scanned.periods(monthly:value ?? 0).map { String($0) } ?? ""
                            }
                    }
                    if !loan && revision == nil {
                        Picker("周期", selection: $cycle) {
                            ForEach(RecurringCycle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    }
                    if cycle == .yearly && revision != nil {
                        LabeledContent("生效月份",value:first.formatted(.dateTime.year().month()))
                    } else if cycle == .yearly {
                        Picker("月份", selection: $month) {
                            ForEach(1...12, id: \.self) { Text("\($0) 月").tag($0) }
                        }
                    } else {
                        Picker(revision == nil ? "首期" : "生效月份",selection:Binding(get:{ first },set:{ firstMonth = $0 })) {
                            ForEach(monthOptions,id:\.self) { option in
                                Text(Calendar.current.isDate(option,equalTo:Date(),toGranularity:.month) ? "本月" :
                                        option.formatted(.dateTime.year().month())).tag(option)
                            }
                        }
                    }
                    Picker(transfer ? "转账日" : (loan ? "还款日" : "记账日"), selection: $day) {
                        ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                    }
                    if cycle == .monthly && !singlePayment {
                        LabeledContent(estimating ? "预计剩余期数" : "剩余期数（含首期）") {
                            TextField(loan ? "含首期" : "留空则长期重复", text:Binding(get:{ installments },set:{ value in
                                periodEdited = true
                                installments = value
                            }))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit()
                        }
                        if !validCount && installments.isEmpty {
                            Text("请填剩余期数，含首期。").font(.footnote).foregroundStyle(.secondary)
                        } else if !validCount {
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
                        if estimating {
                            Text("按未还本金和月供估算，含首期。利息或尾款可能影响期数，可直接改。")
                        }
                        if let revision {
                            let distance = ScheduleMath.monthIndex(first) - ScheduleMath.monthIndex(revision.first)
                            let skipped = min(distance,revision.count ?? distance)
                            if skipped > 0 {
                                Text("将跳过旧计划的 \(skipped) 期，从所选月份按新安排记账。").foregroundStyle(LedgerPalette.apricot)
                            } else { Text("从生效月份起调整，历史账单保留。") }
                        }
                    }
                }
                if seeded {
                    Section {
                        DisclosureGroup("更多设置",isExpanded:$advanced) { details }
                    }
                }
                Section {
                    if !transfer { PlanAccountPicker(personal:personal,selection:$accountID) }
                    Toggle("到期自动入账",isOn:$automatic)
                } footer: {
                    Text((personal ? "仅本机可见。" : "家人可见。") + (automatic ? planNote(personal) : "关闭时需手动入账。"))
                }
            }
            .onChange(of:personal) { _, _ in
                accountID = ""
                targetID = ""
                automatic = false
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let cents, canSave else { return }
                        if model.addRecurringItem(name: name, cents: cents, cycle: cycle, billingDay: day,
                            billingMonth: month, categoryId: category, personal: personal, first: first, installments: count,
                            accountID:accountID,automatic:automatic,transferTo:transfer ? targetID : nil,replacing:revision?.item) {
                            dismiss()
                            saved?()
                        }
                    }.disabled(!canSave)
                }
            }
            .ledgerAlert(model)
        }
    }
}

private func planNote(_ personal:Bool) -> String {
    "从今天起按到期日记账，后台未运行时打开 App 补记。只更新账面余额，不发起支付。" +
        (personal ? "" : "家庭计划请只在一台设备开启。")
}

private struct PlanAccountPicker:View {
    let personal:Bool
    @Binding var selection:String
    @EnvironmentObject private var model:AppViewModel
    var body:some View {
        let accounts = model.planAccounts(personal:personal)
        let missing = !selection.isEmpty && !accounts.contains(where:{ $0.id == selection })
        Picker(missing ? "重选扣款账户" : "扣款账户",selection:$selection) {
            Text("不关联账户").tag("")
            if missing { Text("原账户已停用").tag(selection).disabled(true) }
            ForEach(accounts) { account in Text(account.name).tag(account.id) }
        }
    }
}

private struct PlanAutoSwitch: View {
    let item: RecurringItem
    @EnvironmentObject private var model: AppViewModel
    @State private var choosing = false
    private var enabled:Bool { item.automaticFrom != nil }
    private func apply(_ id:String, _ on:Bool) {
        model.configurePlan(item,accountID:id,automatic:on)
    }
    var body: some View {
        if !item.isTransfer {
            PlanAccountPicker(personal:item.personal,selection:Binding(get:{ item.paymentAccountID },
                set:{ apply($0,enabled) }))
        }
        if model.deferredMonths[item.id]?.isEmpty == false {
            Text("待核对的期次需手动补记或关联账单。更换账户后，后续期次按新账户入账。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Toggle("到期自动入账",isOn:Binding(get:{ enabled },set:{ value in
            if value && !item.isTransfer && item.paymentAccountID.isEmpty { choosing = true }
            else { apply(item.paymentAccountID,value) }
        }))
        .disabled(item.isTransfer && !enabled && model.planPair(item) == nil)
        .confirmationDialog("选择扣款账户",isPresented:$choosing,titleVisibility:.visible) {
            ForEach(model.planAccounts(personal:item.personal)) { account in
                Button(account.name) { apply(account.id,true) }
            }
            Button("不关联账户") { apply("",true) }
            Button("取消",role:.cancel) {}
        }
        if enabled { Text(planNote(item.personal)).font(.footnote).foregroundStyle(.secondary) }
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
    @State private var separate = false
    @State private var canRecord = false
    @State private var outdated = false
    private var prior:Bool { ScheduleMath.monthIndex(month) < ScheduleMath.monthIndex(Date()) }

    var body: some View {
        NavigationStack {
            List {
                if prior {
                    LabeledContent(item.name,value:month.formatted(.dateTime.year().month()))
                }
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
                if outdated {
                    Button("解除失效关联，重新核对") {
                        do {
                            let db = DatabaseManager.shared
                            guard model.visiblePlans.contains(item),
                                  try db.paymentStates([item],in:month)[item.id] == .outdated else {
                                error = "计划或账单已变化，请重新打开。"
                                return
                            }
                            try db.matchPlan(item,month:month,billID:nil)
                            choices = try db.planCandidates(item,month:month)
                            outdated = false
                            canRecord = true
                        } catch let issue { error = issue.localizedDescription }
                    }
                }
                if canRecord {
                    Button(choices.isEmpty ? "单独记本期" : "都不是，单独记本期") { separate = true }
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
                              Calendar.current.isDate(month,equalTo:Date(),toGranularity:.month) ||
                                model.deferredMonths[item.id]?.contains(ScheduleMath.monthIndex(month)) == true
                        else { error = "计划或月份已变更，请重新打开。"; return }
                        do {
                            try DatabaseManager.shared.matchPlan(item, month: month, billID: selection)
                            updated()
                            dismiss()
                        } catch let issue { error = issue.localizedDescription }
                    }.disabled(selection.isEmpty)
                }
            }
            .sheet(isPresented:$separate) {
                PlanEntrySheet(item:item,month:month,approved:choices) {
                    updated()
                    dismiss()
                }
            }
            .task {
                do {
                    let db = DatabaseManager.shared
                    let state = try db.paymentStates([item],in:month)[item.id]
                    if state?.booked == true || state == .removed {
                        updated()
                        dismiss()
                        return
                    }
                    outdated = state == .outdated
                    if !outdated { choices = try db.planCandidates(item, month: month) }
                    canRecord = state == .pending || state == .similar
                } catch let issue { error = issue.localizedDescription }
            }
        }
    }
}

private struct PlanEntrySheet: View {
    let item: RecurringItem
    let month: Date
    var approved:[TransactionRecord] = []
    var completed:(() -> Void)? = nil
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var accountID:String
    init(item:RecurringItem,month:Date,approved:[TransactionRecord] = [],completed:(() -> Void)? = nil) {
        self.item = item
        self.month = month
        self.approved = approved
        self.completed = completed
        _accountID = State(initialValue:item.paymentAccountID)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(item.name, value: MoneyFormat.display(item.amountCents, hidden: hidden))
                    LabeledContent("记入账本", value: item.personal ? "我的" : "家庭")
                    if item.isTransfer {
                        if let pair = model.planPair(item) {
                            LabeledContent("转出账户",value:pair.from.name)
                            LabeledContent("转入账户",value:pair.to.name)
                        } else { Text("请先在定期计划中重选转账账户。") }
                    } else { PlanAccountPicker(personal:item.personal,selection:$accountID) }
                } footer: {
                    if !Calendar.current.isDate(month,equalTo:Date(),toGranularity:.month), let due = item.due(in:month) {
                        Text("按原计划日期 " + due.formatted(date:.abbreviated,time:.omitted) + " 补记。")
                    } else if item.isTransfer {
                        Text("按今天的日期记一笔转账，不会发起银行转账。")
                    } else { Text("按今天的日期记录本期支出。只记账，不会发起付款。") }
                }
            }
            .navigationTitle("确认入账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("入账") {
                        let prior = !Calendar.current.isDate(month, equalTo:Date(),toGranularity:.month)
                        guard !prior || completed != nil else {
                            model.problem = "月份已切换，请重新打开本期计划"
                            return
                        }
                        let selected = model.planAccounts(personal:item.personal).first { $0.id == accountID }
                        guard accountID.isEmpty || selected != nil else {
                            model.problem = "账户已变更，请重新选择"
                            return
                        }
                        if model.recordRecurringItemNow(item,account:selected,separateFrom:approved,priorMonth:prior ? month : nil) {
                            dismiss()
                            completed?()
                        }
                    }.disabled(item.isTransfer && model.planPair(item) == nil)
                }
            }
            .ledgerAlert(model)
        }
        .presentationDetents([.medium, .large])
    }
}
