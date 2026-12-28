import SwiftUI
import UserNotifications

struct FamilyActivity: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc_alert_amount") private var threshold = 1000
    @AppStorage("fc15_learn") private var learn = true
    @AppStorage("fc15_localOnly") private var personal = false
    @AppStorage("fc15_comments") private var comments = false
    @AppStorage("fc15_mask_names") private var mask = false
    @AppStorage("fc15_week") private var weekly = false
    @State private var recent = [TransactionRecord]()
    @State private var lastWeek = [TransactionRecord]()
    @State private var weekBefore = [TransactionRecord]()
    @State private var title = ""
    @State private var message = ""
    @State private var detail: TransactionRecord?
    private var pending: [TransactionRecord] {
        recent.filter { $0.type == .expense && $0.amountCents >= threshold*100 && $0.partnerAckBy.isEmpty && $0.paidByMemberId != DatabaseManager.shared.currentMemberId }
    }
    private func sum(_ list:[TransactionRecord]) -> Int { list.reduce(0) { $0 + $1.netCost } }
    private func money(_ value:Int) -> String { MoneyFormat.display(value,hidden:hidden) }
    var body: some View {
        List {
            Section("需要确认 · 近 90 天") {
                if pending.isEmpty { Label("没有待确认的家庭大额支出",systemImage:"checkmark.circle") }
                ForEach(pending) { row in
                    Button { detail = row } label: { TransactionRow(tx:row) }.buttonStyle(.plain)
                }
                Text("打开账单标为已阅或留言。待确认账单已计入支出。").font(.caption)
            }
            Section("上周家庭周报 · " + title) {
                LabeledContent("净支出",value:money(sum(lastWeek)))
                LabeledContent("比前一周变化",value:MoneyFormat.display(sum(lastWeek)-sum(weekBefore),hidden:hidden,signed:true))
                if !lastWeek.isEmpty {
                    let members = Dictionary(grouping:lastWeek,by:\.paidByMemberId)
                    ForEach(members.keys.sorted(),id:\.self) { id in
                        let list = members[id] ?? []
                        LabeledContent(list.first?.paidByName ?? "家人",value:money(sum(list)))
                    }
                    NavigationLink("周报明细") { BillList(title:"上周家庭账单",records:lastWeek) }
                }
                Toggle("每周一早上 9 点提醒查看",isOn:$weekly).onChange(of:weekly) { updateReminder() }
            }
            NavigationLink { Wishes() } label: { Label("共同心愿清单",systemImage:"heart.fill") }
            Section("成员动态") {
                ForEach(Array(recent.prefix(25))) { row in
                    Button { detail = row } label: {
                        VStack(alignment:.leading) {
                            TransactionRow(tx:row)
                            if !row.partnerComment.isEmpty && !hidden { Text(row.partnerAckBy + " · " + row.partnerComment).font(.caption).foregroundStyle(.secondary) }
                        }
                    }.buttonStyle(.plain)
                }
            }
            Section("本机偏好 · 不影响其他成员") {
                Toggle("默认打开我的账本",isOn:$personal)
                Toggle("列表隐藏商户和备注",isOn:$mask)
                Toggle("记住本人在详情中修改的商户分类",isOn:$learn)
                Toggle("家人留言提醒",isOn:$comments).onChange(of:comments) {
                    if comments { Task { if !(await permission()) { comments = false } } }
                }
                Text("已共享账单仍然对家庭可见。私人开销请使用我的账本。").font(.caption)
                if !message.isEmpty { Text(message).font(.footnote) }
            }
        }.navigationTitle("家庭动态与周报")
        .task(id:model.dataRevision) { await load() }
        .sheet(item:$detail) { TransactionDetail(tx:$0) }
    }
    private func load() async {
        var c = Calendar.current
        c.firstWeekday = 2
        let now = Date()
        guard let start = c.dateInterval(of:.weekOfYear,for:now)?.start,
              let last = c.date(byAdding:.day,value:-7,to:start), let previous = c.date(byAdding:.day,value:-14,to:start),
              let from = c.date(byAdding:.day,value:-90,to:now) else { return }
        do {
            let all = try await Task.detached { try DatabaseManager.shared.fetchTransactions(scope:.family,interval:DateInterval(start:from,end:now.addingTimeInterval(1))) }.value
            guard !Task.isCancelled else { return }
            recent = all
            lastWeek = all.filter { $0.occurredDate >= last && $0.occurredDate < start }
            weekBefore = all.filter { $0.occurredDate >= previous && $0.occurredDate < last }
            title = last.formatted(.dateTime.month().day()) + " – " + start.addingTimeInterval(-1).formatted(.dateTime.month().day())
        } catch { message = error.localizedDescription }
    }
    private func permission() async -> Bool {
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
        if !allowed { message = "请先在系统设置中允许 FamilyCost 通知" }
        return allowed
    }
    private func updateReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:["family-week"])
        guard weekly else { return }
        Task {
            guard await permission(), weekly else { weekly = false; return }
            let content = UNMutableNotificationContent()
            content.title = "FamilyCost · 家庭周报"
            content.body = "打开家庭动态，查看上周收支与待确认账单。"
            var match = DateComponents()
            match.weekday = 2; match.hour = 9
            do { try await center.add(UNNotificationRequest(identifier:"family-week",content:content,trigger:UNCalendarNotificationTrigger(dateMatching:match,repeats:true))) }
            catch { weekly = false; message = error.localizedDescription }
        }
    }
}

struct LocalChecks: View {
    let date: Date
    let scope: ViewScope
    @EnvironmentObject private var model: AppViewModel
    @State private var recurring = [String]()
    @State private var suspects = [TransactionRecord]()
    @State private var errors = [TransactionRecord]()
    var body: some View {
        DisclosureGroup("订阅识别与异常核对") {
            ForEach(recurring,id:\.self) { name in
                Label(name + " · 连续三个月同额",systemImage:"calendar.badge.clock").font(.subheadline)
            }
            if !suspects.isEmpty { NavigationLink("疑似重复 · \(suspects.count) 笔") { BillList(title:"相近时间同额",records:suspects) } }
            if !errors.isEmpty { NavigationLink("分类与历史习惯不同 · \(errors.count) 笔") { BillList(title:"待核对分类",records:errors) } }
            if recurring.isEmpty && suspects.isEmpty && errors.isEmpty { Text("暂未发现需要核对的项目").font(.footnote) }
            Text("按商户、账本、付款人和金额在本机比对。提示不会自动改账。").font(.caption).foregroundStyle(.secondary)
        }.task(id:"\(date)-\(scope.rawValue)-\(model.dataRevision)") {
            let c = Calendar.current
            guard let range = c.dateInterval(of:.month,for:date), let start = c.date(byAdding:.month,value:-2,to:range.start) else { return }
            do {
                let ledger = scope
                let all = try await Task.detached { try DatabaseManager.shared.fetchTransactions(scope:ledger,interval:DateInterval(start:start,end:range.end)) }.value
                guard !Task.isCancelled else { return }
                let expenses = all.filter { $0.type == .expense && !$0.merchant.isEmpty }
                let groups = Dictionary(grouping:expenses) { [$0.ledgerId,$0.paidByMemberId,$0.merchant] }
                var names = Set<String>(), ids = Set<String>(), unusual = Set<String>()
                for bills in groups.values {
                    let history = bills.filter { $0.occurredDate < range.start }
                    let counts = Dictionary(grouping:history,by:\.categoryId)
                    if let best = counts.max(by:{ $0.value.count < $1.value.count }),best.value.count >= 3,best.value.count*5 >= history.count*4 {
                        for row in bills where row.occurredDate >= range.start && row.categoryId != best.key { unusual.insert(row.id) }
                    }
                    for list in Dictionary(grouping:bills,by:\.amountCents).values {
                        if list.count == 3, Set(list.map { c.component(.month,from:$0.occurredDate) }).count == 3, let first = list.first { names.insert(first.merchant) }
                        for (a,b) in zip(list,list.dropFirst()) where a.occurredDate >= range.start && abs(a.occurredAt-b.occurredAt) <= 600 {
                            ids.insert(a.id); ids.insert(b.id)
                        }
                    }
                }
                recurring = names.sorted()
                suspects = expenses.filter { ids.contains($0.id) }
                errors = expenses.filter { unusual.contains($0.id) }
            } catch { model.problem = error.localizedDescription }
        }
    }
}

struct Wishes: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var name = ""
    var body: some View {
        List {
            Section("与家庭共享") {
                TextField("例如 一起去看海",text:$name)
                Button("添加心愿") {
                    let wish = SavingsGoal(id:"wish_" + UUID().uuidString,name:String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(50)),targetCents:0,currentCents:0,deadlineText:"",isDeleted:false,updatedAt:Int64(Date().timeIntervalSince1970))
                    save(wish)
                    if model.problem == nil { name = "" }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            ForEach(model.savingsGoals.filter { $0.id.hasPrefix("wish_") }) { wish in
                Button {
                    var next = wish
                    next.deadlineText = wish.deadlineText.isEmpty ? "已实现" : ""
                    next.updatedAt = max(wish.updatedAt+1,Int64(Date().timeIntervalSince1970))
                    save(next)
                } label: {
                    Label(wish.name,systemImage:wish.deadlineText.isEmpty ? "circle" : "checkmark.circle.fill")
                        .strikethrough(!wish.deadlineText.isEmpty)
                }.swipeActions(allowsFullSwipe:false) { Button("删除",role:.destructive) { model.deleteSavingsGoal(wish) } }
            }
        }.navigationTitle("家庭心愿清单").ledgerAlert(model)
    }
    private func save(_ wish: SavingsGoal) {
        do {
            try DatabaseManager.shared.saveSavingsGoal(wish)
            model.problem = nil
            model.reload()
            model.triggerRemoteSync(reason:"心愿清单")
        } catch { model.problem = error.localizedDescription }
    }
}\n