import SwiftUI

struct PocketFilter:Equatable {
    var pocket = ""
    var member = ""
    var direction = ""

    var label:String { [pocket,member,direction].filter { !$0.isEmpty }.joined(separator:" · ") }
    func includes(_ notice:PocketNotice) -> Bool {
        (pocket.isEmpty || pocket == notice.pocket) &&
        (member.isEmpty || member == notice.member) &&
        (direction.isEmpty || direction == notice.direction)
    }
}

struct PocketFilters:View {
    let notices:[PocketNotice]
    @Binding var filter:PocketFilter

    private func options(_ title:String,_ choices:[String],_ value:Binding<String>) -> some View {
        Picker(title,selection:value) {
            Text("全部").tag("")
            ForEach(Set(choices + [value.wrappedValue]).subtracting([""]).sorted(),id:\.self) {
                Text($0).tag($0)
            }
        }
    }

    var body:some View {
        Section("筛选待核对通知") {
            options("小荷包",notices.map(\.pocket),$filter.pocket)
            options("成员",notices.map(\.member),$filter.member)
            options("方向",["转入","转出"],$filter.direction)
            if filter != PocketFilter() {
                Button("清除筛选") { filter = PocketFilter() }
            }
        }
    }
}

private struct PocketSelection:Identifiable {
    let id = UUID()
    let rows:[PocketNotice]
}

struct PocketInboxList:View {
    @EnvironmentObject private var model:AppViewModel
    let notices:[PocketNotice]
    let accounts:[Account]
    let preferred:String
    @Binding var filter:PocketFilter
    @Binding var settingsOpen:Bool
    let refresh:()->Void
    @State private var selected = Set<String>()
    @State private var inspecting:PocketGroup?
    @State private var split = Set<String>()
    @State private var ignoring:PocketNotice?
    @State private var stagedIgnore:PocketSelection?
    @State private var batch:PocketSelection?
    @State private var confirmed:[TransactionRecord] = []
    @State private var receipt = false
    @State private var issue:String?
    @ScaledMetric private var mark:CGFloat = 22

    private var visible:[PocketNotice] {
        let excluded = Set((stagedIgnore?.rows ?? []).map(\.id))
        return notices.filter { !excluded.contains($0.id) && filter.includes($0) }
    }
    private func isSplit(_ group:PocketGroup) -> Bool {
        group.combined && group.all.contains { split.contains($0.id) }
    }

    // Delay the irreversible shared close, so Undo never resurrects a notice
    // that another family member already posted while the banner was visible.
    private func stageIgnore(_ rows:[PocketNotice]) {
        var pending = stagedIgnore?.rows ?? []
        let staged = Set(pending.map(\.id))
        pending.append(contentsOf:rows.filter { !staged.contains($0.id) })
        selected.subtract(rows.map(\.id))
        stagedIgnore = PocketSelection(rows:pending)
    }
    private func finishIgnore(_ pending:PocketSelection) {
        guard pending.id == stagedIgnore?.id else { return }
        stagedIgnore = nil
        do {
            try DatabaseManager.shared.ignorePocketNotices(pending.rows)
            NotificationCenter.default.post(name:.pocketInboxChanged,object:nil)
            model.triggerRemoteSync(reason:"小荷包通知已忽略")
        } catch { issue = error.localizedDescription }
        refresh()
    }
    private func undoIgnore(_ pending:PocketSelection) {
        guard pending.id == stagedIgnore?.id else { return }
        stagedIgnore = nil
        refresh()
    }
    private var posted:Int { confirmed.filter(\.includedInReceipt).count }
    private func refreshReceipt() {
        guard !confirmed.isEmpty else { return }
        do { confirmed = try DatabaseManager.shared.currentReceipt(confirmed) }
        catch { issue = "未能更新入账结果，请下拉刷新后重试。" }
    }

    var body:some View {
        let rows = PocketGroup.make(visible)
        let count = rows.reduce(0) { $0 + (isSplit($1) ? $1.all.count : 1) }
        let singles = rows.filter { !$0.combined }.map(\.first)
        let ids = Set(singles.map(\.id))
        let chosen = singles.filter { selected.contains($0.id) }
        List {
            if !confirmed.isEmpty {
                Button {
                    refreshReceipt()
                    if !confirmed.isEmpty && issue == nil { receipt = true }
                } label: {
                    HStack {
                        Label("已入账 \(posted) / \(confirmed.count) 笔",systemImage:posted == confirmed.count ? "checkmark.circle" : "list.bullet")
                        Spacer()
                        Text("查看记录").font(.subheadline)
                    }
                }
            }
            if rows.isEmpty {
                if stagedIgnore != nil {
                    EmptyView()
                } else if notices.isEmpty {
                    ContentUnavailableView {
                        Label("暂无待核对通知",systemImage:"checkmark.circle")
                    } description: {
                        Text("可在右上角设置中识别截图或导入账单。")
                    } actions: {
                        if accounts.isEmpty { Button("设置家庭小荷包") { settingsOpen = true } }
                    }
                } else {
                    ContentUnavailableView {
                        Label("没有符合条件的通知",systemImage:"line.3.horizontal.decrease.circle")
                    } actions: { Button("清除筛选") { filter = PocketFilter() } }
                }
            } else {
                Section {
                    ForEach(rows) { group in groupRows(group) }
                } header: {
                    HStack {
                        if filter.label.isEmpty { Text("待核对 · \(count) 笔") }
                        else {
                            Button { filter = PocketFilter() } label: {
                                Label(filter.label,systemImage:"xmark.circle")
                            }.accessibilityHint("清除筛选")
                        }
                        Spacer(minLength:12)
                        if !ids.isEmpty {
                            Button(selected == ids ? "取消全选" : (ids.count == count ? "全选" : "全选单条")) {
                                selected = selected == ids ? [] : ids
                            }.fixedSize().frame(minHeight:44)
                        }
                    }.textCase(nil)
                }
            }
        }
        .modifier(LedgerWidth())
        .refreshable { await model.refreshFromCloud(); refresh() }
        .safeAreaInset(edge:.bottom) {
            VStack(spacing:0) {
                if let pending = stagedIgnore {
                    HStack {
                        Text("已忽略 \(pending.rows.count) 条通知").font(.subheadline)
                            .accessibilityAddTraits(.updatesFrequently)
                        Spacer()
                        Button("撤销") { undoIgnore(pending) }.frame(minWidth:52,minHeight:44)
                    }.padding(.horizontal).background(.bar)
                }
                if !chosen.isEmpty {
                    Button {
                        if accounts.isEmpty { settingsOpen = true }
                        else { batch = PocketSelection(rows:chosen) }
                    } label: {
                        Text(accounts.isEmpty ? "设置家庭小荷包" : "核对所选 \(chosen.count) 笔")
                            .font(.headline).frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .frame(maxWidth:580).padding().background(.bar)
                }
            }
        }
        .task(id:stagedIgnore?.id) {
            guard let pending = stagedIgnore else { return }
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            finishIgnore(pending)
        }
        .onDisappear { if let pending = stagedIgnore { finishIgnore(pending) } }
        .onChange(of:filter) { _,_ in selected.removeAll() }
        .onChange(of:ids) { _,latest in selected.formIntersection(latest) }
        .sheet(item:$inspecting,onDismiss:refresh) { group in
            PocketNoticeSheet(notice:group.first,similar:group.others,accounts:accounts,preferred:preferred,ignore:stageIgnore) { _,bills in
                selected.subtract(group.all.map(\.id))
                confirmed = bills
            }
        }
        .sheet(item:$batch,onDismiss:refresh) { snapshot in
            PocketBatchReview(notes:snapshot.rows,accounts:accounts) { bills in
                selected.removeAll()
                confirmed = bills
            }
        }
        .onChange(of:model.dataRevision) { _,_ in refreshReceipt() }
        .sheet(isPresented:$receipt,onDismiss:refreshReceipt) { ImportedBills(rows:confirmed) }
        .confirmationDialog("从家庭待核对中忽略？",isPresented:Binding(
            get:{ ignoring != nil },set:{ if !$0 { ignoring = nil } }),
            titleVisibility:.visible,presenting:ignoring) { note in
            Button("忽略，不入账",role:.destructive) {
                stageIgnore([note])
            }
        } message: { _ in Text("同步后家人也将移除这条通知，原账单不受影响。") }
        .alert("未能处理通知",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("好") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    @ViewBuilder private func groupRows(_ group:PocketGroup) -> some View {
        if isSplit(group) {
            HStack {
                Text("分开核对 · \(group.all.count) 条").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("重新合并") { split.subtract(group.all.map(\.id)) }
                    .buttonStyle(.borderless).frame(minHeight:44)
                    .accessibilityHint("恢复相似通知分组，暂不入账")
            }
            ForEach(group.all) { note in row(note,separate:true) }
        } else if group.combined { groupedRow(group) } else { row(group.first,separate:false) }
    }

    private func groupedRow(_ group:PocketGroup) -> some View {
        let note = group.first
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(note.member + " · " + note.direction)
                Spacer()
                Text(MoneyFormat.yuan(fromCents:note.cents)).monospacedDigit().fontWeight(.medium)
            }
            Text("\(note.pocket) · \(group.all.count) 条相似通知").font(.subheadline)
            Text(group.all.map { $0.date.formatted(.dateTime.month().day().hour().minute().second()) }
                .joined(separator:"、")).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button(accounts.isEmpty ? "设置家庭小荷包" : "按一笔核对") {
                    if accounts.isEmpty { settingsOpen = true } else { inspecting = group }
                }
                Spacer()
                Button("分开核对") { split.formUnion(group.all.map(\.id)) }
            }.buttonStyle(.borderless).frame(minHeight:44)
        }.padding(.vertical,4)
    }

    private func row(_ note:PocketNotice,separate:Bool) -> some View {
        let picked = selected.contains(note.id)
        return HStack(spacing:4) {
            if separate {
                Image(systemName:"arrow.triangle.branch").foregroundStyle(.secondary)
                    .frame(minWidth:44).accessibilityLabel("单独核对")
            } else {
                Button {
                    if picked { selected.remove(note.id) } else { selected.insert(note.id) }
                } label: {
                    Image(systemName:picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size:mark))
                        .foregroundStyle(picked ? LedgerPalette.pine : Color.secondary)
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .accessibilityLabel((picked ? "取消选择" : "选择") + note.member + note.direction + MoneyFormat.yuan(fromCents:note.cents))
                    .accessibilityAddTraits(picked ? .isSelected : [])
            }
            Button {
                if accounts.isEmpty { settingsOpen = true } else { inspecting = PocketGroup(first:note) }
            } label: {
                VStack(alignment:.leading,spacing:5) {
                    ViewThatFits(in:.horizontal) {
                        HStack {
                            Text(note.member + " · " + note.direction).fixedSize()
                            Spacer(minLength:10)
                            Text(MoneyFormat.yuan(fromCents:note.cents)).monospacedDigit().fixedSize()
                        }
                        VStack(alignment:.leading) {
                            Text(note.member + " · " + note.direction)
                            Text(MoneyFormat.yuan(fromCents:note.cents)).monospacedDigit()
                        }
                    }.font(.body.weight(.medium))
                    Text(note.pocket + " · " + note.date.formatted(.dateTime.month().day().hour().minute().second()))
                        .font(.footnote).foregroundStyle(.secondary)

                }.frame(maxWidth:.infinity,minHeight:48,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("单独核对这笔通知")
        }
        .swipeActions(allowsFullSwipe:false) {
            Button("忽略",role:.destructive) { ignoring = note }
        }
    }
}

struct PocketBatchPurpose {
    var transfer = false
    var otherID = ""
    var category:String

    func write(_ note:PocketNotice,account:Account,others:[Account],
               payer:String,members:[String:String]) throws -> PocketWrite {
        let kind:TransactionType = transfer ? .transfer : (note.incoming ? .income : .expense)
        let line = PocketLine(merchant:"小荷包" + (transfer ? note.direction : " · " + BillCategory.find(category).name),
                              cents:note.cents,type:kind,date:note.date,incoming:note.incoming)
        var entry = PocketDraft(line:line,members:members,me:payer,multiple:true)
        entry.memberID = payer
        entry.category = transfer ? "transfer" : category
        entry.otherID = transfer ? otherID : ""
        entry.selected = true
        var edit = try entry.write(to:account,others:others,members:members)
        edit.noticeID = note.id
        edit.pocketID = account.id
        return edit
    }
}

private struct PocketBatchReview:View {
    @EnvironmentObject private var model:AppViewModel
    @Environment(\.dismiss) private var dismiss
    let notes:[PocketNotice]
    let accounts:[Account]
    let saved:([TransactionRecord])->Void
    @State private var outgoing = PocketBatchPurpose(category:"other_expense")
    @State private var incoming = PocketBatchPurpose(category:"other_income")
    @State private var members = [String:String]()
    @State private var payers = [String:String]()
    @State private var destinations = [String:String]()
    @State private var remember = false
    @State private var issue:String?
    @State private var submitting = false

    private var pockets:[String] { Set(notes.map(\.pocket)).sorted() }
    private var names:[String] { Set(notes.map(\.member)).sorted() }
    private var counters:[Account] {
        model.sharedAccounts.map(\.account).filter { !destinations.values.contains($0.id) }
    }
    private var ready:Bool {
        if submitting || notes.isEmpty { return false }
        for row in notes {
            let purpose = row.incoming ? incoming : outgoing
            if !accounts.contains(where:{ $0.id == destinations[row.pocket] }) ||
                members[payers[row.member] ?? ""] == nil { return false }
            if purpose.transfer && !counters.contains(where:{ $0.id == purpose.otherID }) { return false }
        }
        return true
    }

    var body:some View {
        NavigationStack {
            Form {
                purpose($outgoing,receiving:false)
                purpose($incoming,receiving:true)
                Section("家庭小荷包") {
                    ForEach(pockets,id:\.self) { name in
                        Picker(name,selection:Binding(get:{ destinations[name] ?? "" },set:{ destinations[name] = $0 })) {
                            Text("请选择").tag("")
                            ForEach(accounts) { Text($0.name).tag($0.id) }
                        }
                    }
                }
                Section("对应成员") {
                    ForEach(names,id:\.self) { name in
                        Picker(name,selection:Binding(get:{ payers[name] ?? "" },set:{ payers[name] = $0 })) {
                            Text("请选择").tag("")
                            ForEach(members.keys.sorted(),id:\.self) { id in Text(members[id] ?? "").tag(id) }
                        }
                    }
                    Toggle("在本机记住这些称呼",isOn:$remember)
                }
            }
            .navigationTitle("核对 \(notes.count) 笔").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:6) {
                    Text("核对人 · " + model.memberName).font(.footnote).foregroundStyle(.secondary)
                    Button { commit() } label: {
                        Text("确认 \(notes.count) 笔并入账").font(.headline).frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!ready)
                }.frame(maxWidth:580).padding().background(.bar)
            }
            .task { load() }
            .alert("本次未入账",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
                Button("返回列表") { dismiss() }
                Button("继续核对",role:.cancel) {}
            } message: { Text(issue ?? "") }
        }
    }

    @ViewBuilder private func purpose(_ value:Binding<PocketBatchPurpose>,receiving:Bool) -> some View {
        let group = notes.filter { $0.incoming == receiving }
        if !group.isEmpty {
            Section {
                Picker("入账方式",selection:value.transfer) {
                    Text(receiving ? "收入" : "支出").tag(false)
                    Text("账户转账").tag(true)
                }.pickerStyle(.segmented)
                if value.wrappedValue.transfer {
                    Picker(receiving ? "转出账户" : "转入账户",selection:value.otherID) {
                        Text("请选择").tag("")
                        ForEach(counters) { Text($0.name).tag($0.id) }
                    }
                    if counters.isEmpty { Text("请选择其他家庭账户，或返回列表逐笔确认。").font(.footnote) }
                } else {
                    CategoryButton(kind:receiving ? .income : .expense,value:value.wrappedValue.category) {
                        value.wrappedValue.category = $0
                    }
                }
            } header: {
                Text((receiving ? "转入 " : "转出 ") + "\(group.count) 笔 · " +
                     MoneyFormat.yuan(fromCents:group.reduce(0) { $0 + $1.cents }))
            }
        }
    }

    private func load() {
        do {
            let db = DatabaseManager.shared
            members = try db.receiptMembers()
            for name in names { payers[name] = db.receiptPayer(name,members:members) }
            for name in pockets {
                let matches = accounts.filter { $0.name == name }
                if matches.count == 1 { destinations[name] = matches[0].id }
            }
        } catch { issue = error.localizedDescription }
    }

    private func commit() {
        guard ready else { return }
        submitting = true
        defer { submitting = false }
        do {
            let targets = accounts.filter { destinations.values.contains($0.id) }
            guard let first = targets.first else { throw LedgerError("请选择小荷包") }
            let edits = try notes.map { note -> PocketWrite in
                guard let account = targets.first(where:{ $0.id == destinations[note.pocket] }),
                      let payer = payers[note.member] else { throw LedgerError("请核对账户和成员") }
                let type = note.incoming ? incoming : outgoing
                return try type.write(note,account:account,others:counters,payer:payer,members:members)
            }
            let bills = try model.recordPocket(edits,account:first,additional:Array(targets.dropFirst()))
            if remember {
                for (name,id) in payers { DatabaseManager.shared.rememberReceiptPayer(id,label:name) }
            }
            saved(bills)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
