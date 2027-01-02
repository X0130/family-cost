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
            options("类型",PocketNotice.Kind.allCases.map(\.rawValue),$filter.direction)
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

struct PocketUndoBanner:View {
    @EnvironmentObject private var model:AppViewModel
    var body:some View {
        HStack {
            Text("已忽略 \(model.stagedIgnores.count) 条通知")
                .accessibilityAddTraits(.updatesFrequently)
            Spacer(minLength:8)
            Button("撤销") { model.undoPocketIgnore() }
                .fontWeight(.semibold).frame(minWidth:52,minHeight:44)
                .accessibilityLabel("撤销忽略小荷包通知")
        }.font(.subheadline).padding(.horizontal)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
    }
}

struct FamilyReviewRetry:View {
    @EnvironmentObject private var model:AppViewModel
    @State private var retrying = false
    let refresh:()->Void

    @AppStorage("fc_last_nas_success") private var lastSuccess = 0.0

    private var explanation: String {
        if model.pendingUploads > 0 { return "本机有 \(model.pendingUploads) 项待上传" }
        if lastSuccess > 0 {
            let last = Date(timeIntervalSince1970: lastSuccess)
            return "上次同步 " + last.formatted(.dateTime.month().day().hour().minute())
        }
        return "家人的新账单和通知可能还没收到"
    }

    var body: some View {
        Button {
            guard !retrying else { return }
            retrying = true
            Task {
                await model.refreshFromCloud()
                refresh()
                retrying = false
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "icloud.slash").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.familySyncIssue?.title ?? "家庭账单同步未完成").foregroundStyle(.primary)
                    Text(explanation).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(retrying ? "同步中…" : "重试").foregroundStyle(LedgerPalette.pine).fixedSize()
            }
            .font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(retrying)
        .accessibilityHint("重新同步家庭账单和小荷包待核对通知")
    }
}

struct PocketInboxList:View {
    @EnvironmentObject private var model:AppViewModel
    let notices:[PocketNotice]
    let accounts:[Account]
    let preferred:String
    @Binding var filter:PocketFilter
    @Binding var settingsOpen:Bool
    let refresh:()->Void
    let onEditorClosed:([String])->Void
    @State private var selected = Set<String>()
    @AppStorage(PocketNotice.missedKey) private var missedAt = 0.0
    @State private var inspecting:PocketGroup?
    @State private var split = Set<String>()
    @State private var ignoring:PocketNotice?

    @State private var batch:PocketSelection?
    @State private var postedIDs = [String]()
    @ScaledMetric private var mark:CGFloat = 22

    private var visible:[PocketNotice] {
        let excluded = Set(model.stagedIgnores.map(\.id))
        return notices.filter { !excluded.contains($0.id) && filter.includes($0) }
    }
    private func selectionTitle(_ rows:[PocketNotice]) -> String {
        let cents = rows.reduce(0) { $0 + $1.cents }
        return "核对 \(rows.count) 笔 · " + MoneyFormat.yuan(fromCents:cents)
    }
    private func select(_ note:PocketNotice) {
        if !selected.insert(note.id).inserted { selected.remove(note.id) }
    }
    private func isSplit(_ group:PocketGroup) -> Bool {
        group.combined && group.all.contains { split.contains($0.id) }
    }

    private func stageIgnore(_ rows:[PocketNotice]) {
        selected.subtract(rows.map(\.id))
        model.stagePocketIgnore(rows)
    }
    private func editorClosed() {
        let ids = postedIDs
        postedIDs = []
        onEditorClosed(ids)
    }

    var body:some View {
        let rows = PocketGroup.make(visible)
        let count = rows.reduce(0) { $0 + (isSplit($1) ? $1.all.count : 1) }
        let singles = rows.filter { !$0.combined && $0.first.receiptOrder == nil }.map(\.first)
        let ids = Set(singles.map(\.id))
        let chosen = singles.filter { selected.contains($0.id) }
        List {
            if model.familySyncFailed { FamilyReviewRetry(refresh: refresh) }
            if missedAt > 0 {
                let last = Date(timeIntervalSince1970: missedAt)
                VStack(alignment: .leading, spacing: 4) {
                    Text("有小荷包通知未加入待核对").font(.subheadline.weight(.medium))
                    Text("最近一次 \(last.formatted(.dateTime.month().day().hour().minute()))。请先核对家庭账单，缺少时可用截图或账单补录。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("核对账单") { settingsOpen = true }
                        Spacer()
                        Button("知道了") { missedAt = 0 }
                    }.buttonStyle(.borderless).frame(minHeight: 44)
                }
            }
            if rows.isEmpty {
                if model.showsPocketUndo {
                    EmptyView()
                } else if notices.isEmpty && (model.familySyncFailed || missedAt > 0) {
                    if accounts.isEmpty { Button("设置家庭小荷包") { settingsOpen = true } }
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
                if model.showsPocketUndo { PocketUndoBanner().padding(.horizontal) }
                if !chosen.isEmpty {
                    Button {
                        if accounts.isEmpty { settingsOpen = true }
                        else { batch = PocketSelection(rows:chosen) }
                    } label: {
                        Text(accounts.isEmpty ? "设置家庭小荷包" : selectionTitle(chosen))
                            .font(.headline).frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .frame(maxWidth:580).padding().background(.bar)
                }
            }
        }

        .onChange(of:filter) { _,_ in selected.removeAll() }
        .onChange(of:ids) { _,latest in selected.formIntersection(latest) }
        .sheet(item:$inspecting,onDismiss:editorClosed) { group in
            PocketNoticeSheet(notice:group.first,similar:group.others,accounts:accounts,preferred:preferred,ignore:stageIgnore) { bills in
                postedIDs = bills.map(\.id)
            }
        }
        .sheet(item:$batch,onDismiss:editorClosed) { snapshot in
            PocketBatchReview(original:snapshot.rows,accounts:accounts) { bills in
                postedIDs = bills.map(\.id)
            }
        }
        .confirmationDialog("从家庭待核对中忽略？",isPresented:Binding(
            get:{ ignoring != nil },set:{ if !$0 { ignoring = nil } }),
            titleVisibility:.visible,presenting:ignoring) { note in
            Button("忽略，不入账",role:.destructive) {
                stageIgnore([note])
            }
        } message: { _ in Text("同步后家人也将移除这条通知，原账单不受影响。") }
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
            if note.receiptOrder != nil {
                Image(systemName:"doc.text.viewfinder").foregroundStyle(LedgerPalette.pine)
                    .frame(minWidth:44).accessibilityLabel("截图待核对")
            } else if separate {
                Image(systemName:"arrow.triangle.branch").foregroundStyle(.secondary)
                    .frame(minWidth:44).accessibilityLabel("单独核对")
            } else {
                Button {
                    select(note)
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
                if !selected.isEmpty && !separate && note.receiptOrder == nil { select(note) }
                else if accounts.isEmpty { settingsOpen = true } else { inspecting = PocketGroup(first:note) }
            } label: {
                VStack(alignment:.leading,spacing:5) {
                    let heading = note.receiptOrder == nil ? note.member + " · " + note.direction : "截图 · 核对付款人"
                    ViewThatFits(in:.horizontal) {
                        HStack {
                            Text(heading).fixedSize()
                            Spacer(minLength:10)
                            Text(MoneyFormat.yuan(fromCents:note.cents)).monospacedDigit().fixedSize()
                        }
                        VStack(alignment:.leading) {
                            Text(heading)
                            Text(MoneyFormat.yuan(fromCents:note.cents)).monospacedDigit()
                        }
                    }.font(.body.weight(.medium))
                    Text(note.pocket + " · " + note.date.formatted(.dateTime.month().day().hour().minute().second()))
                        .font(.footnote).foregroundStyle(.secondary)

                }.frame(maxWidth:.infinity,minHeight:48,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(selected.isEmpty || separate || note.receiptOrder != nil ? "单独核对这笔通知" : (picked ? "取消选择" : "加入所选通知"))
                .accessibilityAddTraits(picked ? .isSelected : [])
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

    static func suggested(_ kind:PocketNotice.Kind) -> Self {
        Self(transfer:kind != .payment,category:kind == .incoming ? "other_income" : BillCategory.livingExpense.id)
    }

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
    @Environment(\.pocketSessionVisible) private var sessionVisible
    let original:[PocketNotice]
    @State private var removed = Set<String>()
    private var notes:[PocketNotice] { original.filter { !removed.contains($0.id) } }
    let accounts:[Account]
    let saved:([TransactionRecord])->Void
    @State private var outgoing = PocketBatchPurpose.suggested(.outgoing)
    @State private var payments = PocketBatchPurpose.suggested(.payment)
    @State private var incoming = PocketBatchPurpose.suggested(.incoming)
    @State private var members = [String:String]()
    @State private var payers = [String:String]()
    @State private var remembered = [String:String]()
    @State private var editingPayers = false
    @State private var destinations = [String:String]()
    @State private var remember = false
    @State private var issue:String?
    @State private var submitting = false

    private var pockets:[String] { Set(notes.map(\.pocket)).sorted() }
    private var names:[String] { Set(notes.map(\.member)).sorted() }
    private var visibleNames:[String] { editingPayers ? names : names.filter { remembered[$0] == nil } }
    private var canRemember:Bool {
        visibleNames.contains { name in
            !PaymentOrder.aliases(name).isEmpty && (remembered[name] == nil || payers[name] != remembered[name])
        }
    }
    private var counters:[Account] {
        model.sharedAccounts.map(\.account).filter { !destinations.values.contains($0.id) }
    }
    private func choice(for note:PocketNotice) -> PocketBatchPurpose {
        switch note.kind {
        case .payment: return payments
        case .outgoing: return outgoing
        case .incoming: return incoming
        }
    }
    private var ready:Bool {
        if submitting || notes.isEmpty { return false }
        for row in notes {
            let purpose = choice(for:row)
            if !accounts.contains(where:{ $0.id == destinations[row.pocket] }) ||
                members[payers[row.member] ?? ""] == nil { return false }
            if purpose.transfer && !counters.contains(where:{ $0.id == purpose.otherID }) { return false }
        }
        return true
    }

    var body:some View {
        NavigationStack {
            Form {
                if !removed.isEmpty {
                    Section {
                        Label("\(removed.count) 笔已处理或有变化，已从本次核对中移除",systemImage:"person.2")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                purpose($payments,kind:.payment)
                purpose($outgoing,kind:.outgoing)
                purpose($incoming,kind:.incoming)
                if !notes.isEmpty { Section("家庭小荷包") {
                    ForEach(pockets,id:\.self) { name in
                        Picker(name,selection:Binding(get:{ destinations[name] ?? "" },set:{ destinations[name] = $0 })) {
                            Text("请选择").tag("")
                            ForEach(accounts) { Text($0.name).tag($0.id) }
                        }
                    }
                } }
                if !visibleNames.isEmpty {
                    Section("对应成员") {
                        ForEach(visibleNames,id:\.self) { name in
                            Picker(name,selection:Binding(get:{ payers[name] ?? "" },set:{ payers[name] = $0 })) {
                                Text("请选择").tag("")
                                ForEach(members.keys.sorted(),id:\.self) { id in Text(members[id] ?? "").tag(id) }
                            }
                        }
                        if canRemember { Toggle("在本机记住这些称呼",isOn:$remember) }
                    }
                }
            }
            .navigationTitle("核对 \(notes.count) 笔").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                if !remembered.isEmpty && !editingPayers {
                    ToolbarItem(placement:.topBarTrailing) {
                        Button("更改成员") { editingPayers = true }
                    }
                }
            }
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:6) {
                    Text("核对人 · " + model.memberName).font(.footnote).foregroundStyle(.secondary)
                    Button {
                        if notes.isEmpty { dismiss() } else { commit() }
                    } label: {
                        Text(notes.isEmpty ? "返回列表" : (removed.isEmpty ? "确认 \(notes.count) 笔并入账" : "确认剩余 \(notes.count) 笔并入账"))
                            .font(.headline).frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!notes.isEmpty && !ready)
                }.frame(maxWidth:580).padding().background(.bar)
            }
            .task { if members.isEmpty { load() } }
            .alert("本次未入账",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
                Button("返回列表") { dismiss() }
                Button("继续核对",role:.cancel) {}
            } message: { Text(issue ?? "") }
        }
    }

    @ViewBuilder private func purpose(_ value:Binding<PocketBatchPurpose>,kind:PocketNotice.Kind) -> some View {
        let receiving = kind == .incoming
        let group = notes.filter { $0.kind == kind }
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
                Text(kind.rawValue + " \(group.count) 笔 · " +
                     MoneyFormat.yuan(fromCents:group.reduce(0) { $0 + $1.cents }))
            }
        }
    }

    private func load() {
        do {
            let db = DatabaseManager.shared
            members = try db.receiptMembers()
            for name in names {
                let match = db.receiptPayerMatch(name,members:members)
                payers[name] = match.id
                if match.remembered { remembered[name] = match.id }
            }
            for name in pockets {
                let matches = accounts.filter { $0.name == name }
                if matches.count == 1 { destinations[name] = matches[0].id }
            }
        } catch { issue = error.localizedDescription }
    }

    // Keep the form values, but never silently commit a smaller selection.
    private func selectionChanged() throws -> Bool {
        let live = try DatabaseManager.shared.pendingPocketNotices()
        let dropped = PocketBatchChanges.removed(from:notes,live:live)
        guard !dropped.isEmpty else { return false }
        removed.formUnion(dropped)
        return true
    }

    private func commit() {
        guard ready else { return }
        submitting = true
        defer { submitting = false }
        do {
            guard try !selectionChanged() else { return }
            let targets = accounts.filter { destinations.values.contains($0.id) }
            guard let first = targets.first else { throw LedgerError("请选择小荷包") }
            let edits = try notes.map { note -> PocketWrite in
                guard let account = targets.first(where:{ $0.id == destinations[note.pocket] }),
                      let payer = payers[note.member] else { throw LedgerError("请核对账户和成员") }
                let type = choice(for:note)
                return try type.write(note,account:account,others:counters,payer:payer,members:members)
            }
            let bills = try model.recordPocket(edits,account:first,additional:Array(targets.dropFirst()),sessionVisible:sessionVisible)
            if remember {
                for (name,id) in payers where names.contains(name) && id != remembered[name] {
                    DatabaseManager.shared.rememberReceiptPayer(id,label:name)
                }
            }
            saved(bills)
            dismiss()
        } catch {
            if (try? selectionChanged()) != true { issue = error.localizedDescription }
        }
    }
}

enum PocketBatchChanges {
    static func removed(from selection:[PocketNotice],live:[PocketNotice]) -> Set<String> {
        let singles = PocketGroup.make(live).filter { !$0.combined }.map(\.first)
        let available = Dictionary(uniqueKeysWithValues:singles.map { ($0.id,$0) })
        return Set(selection.filter { available[$0.id] != $0 }.map(\.id))
    }
}
