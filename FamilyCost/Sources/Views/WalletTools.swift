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
    var brand: (color: Color, symbol: String) {
        let standard = automaticBrand
        return (WalletColor.selected(id) ?? standard.color,standard.symbol)
    }
    private var automaticBrand: (color: Color, symbol: String) {
        if isAlipayPocket { return (Color(red:0.03,green:0.43,blue:0.81),"bag.fill") }
        if name.contains("微信") { return (Color(red: 0.02, green: 0.44, blue: 0.24),"message.fill") }
        if name.contains("支付宝") { return (Color(red: 0, green: 0.35, blue: 0.75),"wallet.bifold.fill") }
        if ["招行","招商","工商","工行","中国银行","中行","中信"].contains(where: { name.contains($0) }) {
            return (Color(red: 0.64, green: 0.09, blue: 0.16),"building.columns.fill")
        }
        if ["建行","建设","交行","交通银行","浦发"].contains(where: { name.contains($0) }) {
            return (Color(red: 0.05, green: 0.24, blue: 0.54),"building.columns.fill")
        }
        if ["农业","农行","邮储","邮政"].contains(where: { name.contains($0) }) {
            return (Color(red: 0.02, green: 0.36, blue: 0.29),"building.columns.fill")
        }
        if name.contains("平安") { return (Color(red: 0.7, green: 0.23, blue: 0.03),"building.columns.fill") }
        if type == .credit { return (Color(red: 0.24, green: 0.18, blue: 0.37),"creditcard.fill") }
        return scope == .shared ? (Color(red: 0.04, green: 0.31, blue: 0.29),"person.2.fill")
                                : (Color(red: 0.12, green: 0.17, blue: 0.23),"lock.fill")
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
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            PeekMoney(cents:assets - debt,hidden:hidden).font(.largeTitle.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText()).animation(.snappy,value:assets - debt)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { Text("资产 " + amount(assets)); Text("负债 " + amount(debt)) }
                VStack(alignment: .leading) { Text("资产 " + amount(assets)); Text("负债 " + amount(debt)) }
            }.font(.subheadline.monospacedDigit())
            if !hidden && !quoteNote.isEmpty { Text(quoteNote).font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 6)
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
                LabeledContent("账面余额", value: MoneyFormat.yuan(fromCents: summary.currentBalanceCents))
                TextField("实际余额（元）", text: $input).keyboardType(.decimalPad)
                Toggle("负余额 / 欠款", isOn: $negative)
                if let target {
                    LabeledContent("校准差额", value: MoneyFormat.yuan(fromCents: target - summary.currentBalanceCents, signed: true))
                }
            } footer: {
                Text("调整期初余额和历史余额曲线，不计入收支。共享账户会同步给家人。")
            }
            Button("校准余额") { confirm = true }.disabled(target == nil || target == summary.currentBalanceCents)
        }
        .navigationTitle("校准余额")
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

    static func schedule(_ id: String, bill: Int, due: Int) async throws {
        let center = UNUserNotificationCenter.current()
        if bill + due > 0 {
            guard try await center.requestAuthorization(options: [.alert,.sound]) else {
                throw LedgerError("未获得通知权限，请在系统设置中开启。")
            }
        }
        clear(id)
        let cal = Calendar.current
        let now = Date()
        guard let start = cal.dateInterval(of: .month, for: now)?.start else { return }
        for (key, day) in [("bill", bill), ("due", due)] where day > 0 {
            for offset in 0..<(day <= 28 ? 1 : 12) {
                guard let month = cal.date(byAdding: .month, value: offset, to: start),
                      let days = cal.range(of: .day, in: .month, for: month) else { continue }
                var date = day <= 28 ? DateComponents() : cal.dateComponents([.year,.month], from: month)
                date.hour = 9
                date.day = min(day, days.count)
                if day > 28 && (cal.date(from: date) ?? now) <= now { continue }
                let content = UNMutableNotificationContent()
                content.title = key == "bill" ? "信用卡账单日" : "信用卡还款日"
                content.body = key == "bill" ? "记得核对本期账单。" : "请确认本期是否已还款。"
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: day <= 28)
                try await center.add(UNNotificationRequest(identifier: "card-\(id)-\(key)-\(offset)", content: content, trigger: trigger))
            }
        }
    }
}

struct CardDates: View {
    let account: Account
    @State private var bill = 0
    @State private var due = 0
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
                picker("账单日", day: $bill)
                picker("还款日", day: $due)
            } footer: { Text("本机在当天上午 9 点提醒。29 至 31 日遇短月按月末计算，安排未来 12 个自然月。请以发卡行实际日期为准。") }
            Button("保存提醒") {
                saving = true
                Task {
                    do {
                        try await CardReminder.schedule(account.id, bill: bill, due: due)
                        UserDefaults.standard.set(bill, forKey: "bill-" + account.id)
                        UserDefaults.standard.set(due, forKey: "due-" + account.id)
                        dismiss()
                    } catch { model.problem = error.localizedDescription }
                    saving = false
                }
            }.disabled(saving)
        }
        .navigationTitle("信用卡提醒")
        .onAppear {
            bill = UserDefaults.standard.integer(forKey: "bill-" + account.id)
            due = UserDefaults.standard.integer(forKey: "due-" + account.id)
        }
    }
}

struct DepositShares: View {
    let goal: SavingsGoal
    let hidden: Bool
    private var estimate: String? {
        guard goal.targetCents > goal.currentCents else { return nil }
        let dated = goal.deposits.filter { $0.recordedAt != nil }.sorted { ($0.recordedAt ?? 0) < ($1.recordedAt ?? 0) }
        guard let start = dated.first?.recordedAt, dated.count > 1 else { return "有两次带日期的存入且满一周后估算完成时间" }
        let elapsed = Date().timeIntervalSince1970 - start
        let amount = dated.dropFirst().reduce(0) { $0 + $1.cents }
        guard elapsed >= 604800, amount > 0 else { return "至少观察一周后估算完成时间" }
        let remaining = elapsed * Double(goal.targetCents-goal.currentCents) / Double(amount)
        guard remaining < 3155760000 else { return nil }
        return "按已记录的存入速度，预计 " + Date().addingTimeInterval(remaining).formatted(.dateTime.year().month().day()) + " 达成"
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
                        Text(MoneyFormat.display(sum, hidden: hidden))
                        if !hidden {
                            Text((Double(sum) / Double(goal.currentCents)).formatted(.percent.precision(.fractionLength(0))))
                        }
                    }
                }
                if !hidden, let estimate = estimate { Text(estimate).foregroundStyle(.secondary) }
                if previous > 0 { LabeledContent("此前已存", value: MoneyFormat.display(previous, hidden: hidden)) }
            }.font(.footnote)
        }
    }
}
