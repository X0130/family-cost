import SwiftUI
import UserNotifications

enum WalletPrefs {
    static var archived: Set<String> { Set(UserDefaults.standard.stringArray(forKey: "fc_archived") ?? []) }
    static func setArchived(_ value: Bool, id: String) {
        var ids = archived
        if value { ids.insert(id); CardReminder.clear(id) } else { ids.remove(id) }
        UserDefaults.standard.set(Array(ids), forKey: "fc_archived")
    }

    static func sorted(_ rows: [AccountBalanceSummary]) -> [AccountBalanceSummary] {
        let keys = UserDefaults.standard.stringArray(forKey: "fc_account_order") ?? []
        return rows.sorted { (keys.firstIndex(of: $0.id) ?? Int.max) < (keys.firstIndex(of: $1.id) ?? Int.max) }
    }
    static func order(_ rows: [AccountBalanceSummary], source: IndexSet, destination: Int) {
        var keys = rows.map(\.id)
        keys.move(fromOffsets: source, toOffset: destination)
        let old = UserDefaults.standard.stringArray(forKey: "fc_account_order") ?? []
        UserDefaults.standard.set(keys + old.filter { !keys.contains($0) }, forKey: "fc_account_order")
    }
}

extension Account {
    var walletSymbol: String {
        if isAlipayPocket { return "bag.fill" }
        if name.contains("微信") { return "message.fill" }
        if name.contains("支付宝") { return "wallet.bifold.fill" }
        let banks = ["招行","招商","工商","工行","中国银行","中行","中信","建行","建设","交行","交通银行","浦发","农业","农行","邮储","邮政","平安"]
        if banks.contains(where: { name.contains($0) }) { return "building.columns.fill" }
        if type == .credit { return "creditcard.fill" }
        return scope == .shared ? "person.2.fill" : "lock.fill"
    }
}

struct BalanceSummary: View {
    let accounts: [AccountBalanceSummary]
    let hidden: Bool
    let title: String
    let investments: Int
    let quoteNote: String
    private func amount(_ value: Int) -> String { MoneyFormat.display(value, hidden: hidden) }

    var body: some View {
        let assets = accounts.reduce(investments) { $0 + max(0,$1.currentBalanceCents) }
        let debt = accounts.reduce(0) { $0 + max(0,-$1.currentBalanceCents) }
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            PeekMoney(cents:assets - debt,hidden:hidden)
                .foregroundStyle(hidden || assets == debt ? Color.primary : assets > debt ? LedgerPalette.pine : LedgerPalette.outflow)
                .font(.system(.largeTitle,design:.rounded,weight:.bold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.55)
                .contentTransition(.numericText()).animation(.snappy,value:assets - debt)
            if !hidden && debt > 0 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { Text("资产 " + amount(assets)); Text("负债 " + amount(debt)) }
                    VStack(alignment: .leading) { Text("资产 " + amount(assets)); Text("负债 " + amount(debt)) }
                }.font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            if !hidden && !quoteNote.isEmpty {
                Label(quoteNote,systemImage:"exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 6)
    }
}

// Keep the field name and units visible after a value is entered.
struct WalletField: View {
    let title: String
    @Binding var text: String
    var prompt = "0.00"
    var numeric = true

    var body: some View {
        LabeledContent(title) {
            TextField(title,text:$text,prompt:Text(prompt))
                .keyboardType(numeric ? .decimalPad : .default)
                .font(numeric ? .body.monospacedDigit() : .body)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.primary)
                .frame(minWidth:78)
        }
    }
}

struct CalibrateBalance: View {
    let summary: AccountBalanceSummary
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var negative = false
    @State private var confirm = false

    private var target: Int? {
        guard let cents = MoneyFormat.parse(input.replacingOccurrences(of: ",", with: ".")) else { return nil }
        return negative ? -cents : cents
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("账面余额", value: MoneyFormat.yuan(fromCents: summary.currentBalanceCents)).monospacedDigit()
                WalletField(title:"实际余额（元）",text:$input)
                Toggle("负余额或欠款", isOn: $negative)
                if let target {
                    LabeledContent("校准差额") {
                        Text(MoneyFormat.yuan(fromCents:target-summary.currentBalanceCents,signed:true))
                            .font(.body.weight(.medium).monospacedDigit()).foregroundStyle(.primary)
                    }
                }
            } header: {
                Text(summary.account.name)
            } footer: {
                Text("校准会调整期初余额和历史余额，不计入收支。" + (summary.account.scope == .shared ? "更改会同步给家人。" : ""))
            }
        }
        .navigationTitle("校准余额")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("校准") { confirm = true }.disabled(target == nil || target == summary.currentBalanceCents)
            }
        }
        .confirmationDialog("确认调整「\(summary.account.name)」的期初余额？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认校准") {
                guard let target else { return }
                do {
                    try DatabaseManager.shared.calibrate(summary, to: target)
                    if summary.account.scope == .shared { model.triggerRemoteSync(reason: "校准余额") }
                    model.reload()
                    dismiss()
                } catch { model.problem = error.localizedDescription }
            }
        }
    }
}

enum CardReminder {
    static func clear(_ id: String) {
        let keys = ["bill","due"].flatMap { key in (0..<12).map { "card-\(id)-\(key)-\($0)" } }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: keys)
    }

    static func time(_ id:String, key:String) -> PocketReminderTime {
        PocketReminderTime(minutes:(UserDefaults.standard.object(forKey:key + "-minutes-" + id) as? Int) ?? 540)
    }

    static func schedule(_ id:String, bill:Int, due:Int, billTime:PocketReminderTime, dueTime:PocketReminderTime) async throws {
        let center = UNUserNotificationCenter.current()
        if bill + due > 0 {
            guard try await center.requestAuthorization(options: [.alert,.sound]) else {
                throw LedgerError("未获得通知权限，请在系统设置中开启。")
            }
        }
        let ids = Set(["bill","due"].flatMap { key in (0..<12).map { "card-\(id)-\(key)-\($0)" } })
        let current = await center.pendingNotificationRequests().filter { ids.contains($0.identifier) }
        var requests = [UNNotificationRequest]()
        let now = Date()
        for (key, day, time) in [("bill",bill,billTime), ("due",due,dueTime)] where day > 0 {
            for (offset,date) in time.cardDates(day:day,now:now).enumerated() {
                let content = UNMutableNotificationContent()
                content.title = key == "bill" ? "信用卡账单日" : "信用卡还款日"
                content.body = key == "bill" ? "记得核对本期账单。" : "请确认本期是否已还款。"
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: day <= 28)
                let identifier = "card-\(id)-\(key)-\(offset)"
                requests.append(UNNotificationRequest(identifier:identifier,content:content,trigger:trigger))
            }
        }
        do { try await ReminderBatch.replace(current,with:requests) }
        catch { throw LedgerError("提醒未更新，请检查通知权限或减少已设提醒后重试。") }
    }
}

struct CardDates: View {
    let account: Account
    @State private var bill = 0
    @State private var due = 0
    @State private var billTime = PocketReminderTime(minutes:540)
    @State private var dueTime = PocketReminderTime(minutes:540)
    @State private var saving = false
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss

    private func picker(_ title: String, day: Binding<Int>) -> some View {
        Picker(title, selection: day) {
            Text("关闭").tag(0)
            ForEach(1...31, id: \.self) { Text("每月\($0)日").tag($0) }
        }
    }

    var body: some View {
        Form {
            Section {
                picker("账单日",day:$bill)
                if bill > 0 { ReminderClock(title:"账单提醒时间",time:$billTime) }
                picker("还款日",day:$due)
                if due > 0 { ReminderClock(title:"还款提醒时间",time:$dueTime) }
            } header: {
                Text(account.name)
            } footer: {
                if bill > 28 || due > 28 {
                    Text("短月按月末提醒，已选的 29 至 31 日安排未来 12 次。")
                }
            }
        }
        .disabled(saving)
        .navigationTitle("信用卡提醒")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                if saving { ProgressView().accessibilityLabel("正在保存提醒") }
                else { Button("保存",action:save) }
            }
        }
        .onAppear {
            bill = UserDefaults.standard.integer(forKey: "bill-" + account.id)
            due = UserDefaults.standard.integer(forKey: "due-" + account.id)
            billTime = CardReminder.time(account.id,key:"bill")
            dueTime = CardReminder.time(account.id,key:"due")
        }
    }
    private func save() {
        saving = true
        Task {
            do {
                try await CardReminder.schedule(account.id,bill:bill,due:due,billTime:billTime,dueTime:dueTime)
                UserDefaults.standard.set(billTime.minutes,forKey:"bill-minutes-" + account.id)
                UserDefaults.standard.set(dueTime.minutes,forKey:"due-minutes-" + account.id)
                UserDefaults.standard.set(bill, forKey: "bill-" + account.id)
                UserDefaults.standard.set(due, forKey: "due-" + account.id)
                dismiss()
            } catch { model.problem = error.localizedDescription }
            saving = false
        }
    }
}

struct DepositShares: View {
    let goal: SavingsGoal
    let hidden: Bool
    private var estimate: String? {
        guard goal.targetCents > goal.currentCents else { return nil }
        let dated = goal.deposits.filter { $0.recordedAt != nil }.sorted { ($0.recordedAt ?? 0) < ($1.recordedAt ?? 0) }
        guard let start = dated.first?.recordedAt, dated.count > 1 else { return nil }
        let elapsed = Date().timeIntervalSince1970 - start
        let amount = dated.dropFirst().reduce(0) { $0 + $1.cents }
        guard elapsed >= 604800, amount > 0 else { return nil }
        let remaining = elapsed * Double(goal.targetCents-goal.currentCents) / Double(amount)
        guard remaining < 3155760000 else { return nil }
        return "按当前进度，预计 " + Date().addingTimeInterval(remaining).formatted(.dateTime.year().month().day()) + " 达成"
    }
    var body: some View {
        let entries = goal.deposits
        let groups = Dictionary(grouping: entries, by: \.member)
        let previous = goal.currentCents - entries.reduce(0) { $0 + $1.cents }
        if goal.currentCents > 0 {
            DisclosureGroup("成员贡献") {
                ForEach(groups.keys.sorted(), id: \.self) { id in
                    let name = groups[id]?.first?.name ?? "家人"
                    let sum = groups[id]?.reduce(0) { $0 + $1.cents } ?? 0
                    HStack {
                        MemberAvatar(member: id, name: name, size: 24)
                        Text(name)
                        Spacer()
                        if !hidden {
                            Text((Double(sum) / Double(goal.currentCents)).formatted(.percent.precision(.fractionLength(0))))
                                .foregroundStyle(.secondary)
                        }
                        Text(MoneyFormat.display(sum, hidden: hidden)).fontWeight(.medium)
                    }.monospacedDigit()
                }
                if previous > 0 { LabeledContent("此前已存", value: MoneyFormat.display(previous, hidden: hidden)).monospacedDigit() }
                if !hidden, let estimate = estimate { Text(estimate).foregroundStyle(.secondary) }
            }.font(.footnote)
        }
    }
}
