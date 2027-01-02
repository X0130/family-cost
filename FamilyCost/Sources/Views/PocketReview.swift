import SwiftUI
#if targetEnvironment(simulator) && FAMILY_TESTFLIGHT
import AppIntents
import UserNotifications
#endif
import PhotosUI
import Vision
import UniformTypeIdentifiers
import UIKit

struct PocketDraft: Identifiable {
    let id = UUID().uuidString
    var line: PocketLine
    var memberID: String
    var useBatchMember: Bool
    var rememberPayer = false
    var rememberedMemberID: String?
    var category: String
    var otherID = ""
    var manualCategory = false
    var match = PocketMatch()
    var picked: Bool?
    var selected = false
    var needsCheck: Bool
    var billID: String { PaymentOrder.sharedID(line.order) ?? id }
    var key: PocketKey {
        PocketKey(id:billID,order:line.order,cents:line.cents,type:line.type,date:line.date,
                  merchant:line.merchant,pocket:true,missingTime:line.missingClock,priorTransfer:line.priorTransfer)
    }
    var title: String { line.type == .transfer ? (line.incoming ? "转入" : "转出") : BillCategory.find(category).name }
    var effect: Int {
        line.type == .expense || (line.type == .transfer && !line.incoming) ? -line.cents : line.cents
    }
    static func category(_ kind:TransactionType,merchant:String) -> String {
        switch kind {
        case .transfer: return "transfer"
        case .income: return "other_income"
        case .expense,.refund: return BillResolver.classifyCategoryNLP(merchant:merchant,note:"")
        }
    }
    init(line:PocketLine,members:[String:String],me:String,multiple:Bool) {
        self.line = line
        useBatchMember = line.member.isEmpty
        if line.member.isEmpty { memberID = me }
        else {
            let payer = DatabaseManager.shared.receiptPayerMatch(line.member,members:members)
            memberID = payer.id ?? ""
            rememberedMemberID = payer.remembered ? payer.id : nil
        }
        category = Self.category(line.type,merchant:line.merchant)
        needsCheck = multiple || line.uncertain || !members.keys.contains(memberID)
    }
    init(notice:PocketNotice, members:[String:String], me:String) {
        let line = PocketLine(merchant:notice.receiptPurpose ?? ("小荷包" + notice.direction),
                              cents:notice.cents,type:notice.suggestedType,
                              date:notice.date,incoming:notice.incoming,member:notice.member,
                              order:notice.receiptOrder ?? "",priorTransfer:notice.receiptPrior ?? "",uncertain:true)
        self.init(line:line,members:members,me:me,multiple:true)
        // Keep the user's category while switching between expense and transfer.
        if notice.receiptOrder == nil {
            category = PocketBatchPurpose.suggested(notice.kind).category
        } else if rememberedMemberID == nil {
            // An unmatched or obscured screenshot always needs a deliberate choice.
            memberID = ""
        }
    }
    func write(to account:Account,others:[Account],members:[String:String]) throws -> PocketWrite {
        guard selected, !match.exact, let name = members[memberID] else { throw LedgerError("请核对付款成员") }
        let other = others.first { $0.id == otherID }
        let transfer = line.type == .transfer
        if transfer && other == nil { throw LedgerError("请核对转账账户") }
        let stamp = Int64(line.date.timeIntervalSince1970)
        let tag = line.missingClock ? "pocket-day:" : "pocket:"
        let fingerprint = line.order.isEmpty ? tag + PocketStatement.digest("\(stamp)|\(line.cents)|\(line.type.rawValue)|\(line.merchant)") : line.order
        let incoming = transfer && line.incoming
        let source = incoming ? other ?? account : account
        let bill = TransactionRecord(id:billID,ledgerId:DatabaseManager.familyLedgerID,accountId:source.id,
            targetAccountId:transfer ? (incoming ? account.id : other?.id) : nil,type:line.type,
            amountCents:line.cents,categoryId:transfer ? "transfer" : category,merchant:line.merchant,note:"",occurredAt:stamp,
            paidByMemberId:memberID,paidByName:name,paymentLabel:source.name,
            fingerprint:fingerprint,isDeleted:false,updatedAt:Int64(Date().timeIntervalSince1970))
        return PocketWrite(bill:bill,approved:match,priorTransfer:line.priorTransfer)
    }
}

private enum PocketReader {
    static func file(_ url:URL) throws -> PocketStatement {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 12_000_000 else {
            throw LedgerError("文件过大，请按月份分批导出")
        }
        let data = try Data(contentsOf:url)
        guard let text = BillCSVImporter.decodeCSVText(from:data), let result = PocketStatement.csv(text) else {
            throw LedgerError("请选择解压后的支付宝 CSV 原文件，需包含付款方式和交易状态。")
        }
        return result
    }

    static func image(_ raw: Data) throws -> PocketStatement {
        let bytes = try LocalMedia.shrink(raw,size:3200)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans","en-US"]
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(data:bytes,options:[:]).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> OCRLine? in
            guard let top = observation.topCandidates(1).first else { return nil }
            return OCRLine(text:top.string,box:observation.boundingBox)
        }
        return PocketStatement.screenshot(lines)
    }
}

// The editor and its parent sheet dismiss separately. Consume the receipt
// once, after the parent disappears, even if SwiftUI repeats a lifecycle event.
private struct PocketReviewCompletion {
    private var ids = [String]()

    mutating func editorClosed(_ posted:[String]) -> Bool {
        guard !posted.isEmpty, ids.isEmpty else { return false }
        ids = posted
        return true
    }

    mutating func finish(select:(AppTab)->Void, announce:([String])->Void) {
        guard !ids.isEmpty else { return }
        let receipt = ids
        ids = []
        select(.bills)
        announce(receipt)
    }
}

private struct PocketVisibilityKey:EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var pocketSessionVisible:Bool {
        get { self[PocketVisibilityKey.self] }
        set { self[PocketVisibilityKey.self] = newValue }
    }
}

struct PocketReview: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTabSelection) private var tab
    private let onPosted: () -> Void
    @State private var completion = PocketReviewCompletion()
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc15_mask_names") private var maskNames = false
    @AppStorage("fc15_localOnly") private var localOnly = false
    @State private var chosen: String
    @State private var filePicker = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var create = false
    @State private var busy = false
    @State private var issue: String?
    @State private var importIssue: String?
    @State private var notice = ""
    @State private var drafts: [PocketDraft] = []
    @State private var saved: [TransactionRecord] = []
    @State private var editing: PocketDraft?
    @State private var members: [String:String] = [:]
    @State private var defaultMember = ""
    @State private var previous: [String:TransactionRecord] = [:]
    @State private var history = PocketIndex()
    @State private var ignored = 0
    @State private var failed = 0
    @State private var assumedDay = Date()
    @State private var confirm = false
    @State private var discard = false
    @State private var reviewSaved = false
    @State private var useAI = false
    @State private var settingsOpen = false
    @State private var filter = PocketFilter()
    @State private var checkedAt = Date()
    @State private var notices: [PocketNotice] = []

    @ObservedObject private var dailyReminder = PocketReminder.shared
    private var allKnown:Bool { !drafts.isEmpty && drafts.allSatisfy { $0.match.exact } }
    private var canLeave:Bool { drafts.isEmpty || allKnown }
    init(accountID:String? = nil, onPosted:@escaping () -> Void = {}) {
        _chosen = State(initialValue:accountID ?? "")
        self.onPosted = onPosted
    }

    private var accounts: [Account] { model.sharedAccounts.map(\.account).filter { $0.isAlipayPocket } }
    private var account: Account? {
        if chosen.isEmpty && accounts.count == 1 { return accounts.first }
        return accounts.first { $0.id == chosen }
    }
    private var others: [Account] { model.sharedAccounts.map(\.account).filter { $0.id != account?.id } }
    private var selection: [PocketDraft] { drafts.filter(\.selected) }
    private var effect: Int { selection.reduce(0) { $0 + $1.effect } }
    @State private var showingForSession = false
    private var canReview: Bool { (!hidden || showingForSession) && !localOnly && model.scope != .personal }
    private var me: String { DatabaseManager.shared.currentMemberId }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("小荷包智能对账").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button(canLeave ? "完成" : "取消") {
                            if canLeave { finish() } else { discard = true }
                        }.disabled(busy)
                        .confirmationDialog("放弃这次对账？",isPresented:$discard,titleVisibility:.visible) {
                            Button("放弃并退出",role:.destructive) { dismiss() }
                        } message: { Text("尚未补录的内容不会保存。") }
                    }
                    if saved.isEmpty && canReview {
                        ToolbarItem(placement:.topBarTrailing) {
                            Button { settingsOpen = true } label: { Image(systemName:"gearshape") }
                                .accessibilityLabel("对账设置")
                                .disabled(busy)
                        }
                    }
                }
                .sheet(isPresented:$settingsOpen) { if canReview { settings } }
                .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in checkedAt = Date() }
                .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in checkedAt = Date() }
                .task(id:checkedAt) { reloadNotices() }
                .onChange(of:model.dataRevision) { _,_ in reloadNotices() }
                .onReceive(NotificationCenter.default.publisher(for:.pocketInboxChanged)) { _ in reloadNotices() }
                .sheet(isPresented:$reviewSaved,onDismiss:{ dismiss() }) { ImportedBills(rows:saved) }
                .sheet(item:$editing) { item in
                    if canReview, let account {
                        PocketEdit(draft:item,account:account,others:others,members:members) { updated in
                            guard let i = drafts.firstIndex(where:{ $0.id == updated.id }) else { return }
                            drafts[i] = updated
                            recheck()
                        }
                    }
                }
                .alert("小荷包对账",isPresented:Binding(get:{issue != nil},set:{ if !$0 { issue = nil } })) {
                    Button("好") { issue = nil }
                } message: { Text(issue ?? "") }
        }
        .environment(\.pocketSessionVisible,showingForSession)
        .interactiveDismissDisabled(busy || !canLeave)
        .onAppear { model.reviewingPocket = true }
        .onDisappear {
            model.reviewingPocket = false
            completion.finish(select:{ tab?.wrappedValue = $0 },announce:model.announceEntries)
        }
    }

    @ViewBuilder private var content: some View {
        if localOnly {
            ContentUnavailableView("请到「我的」→「记账与外观」开启家庭自动记账",systemImage:"lock")
        } else if hidden && !showingForSession && model.scope != .personal {
            ContentUnavailableView {
                Label("金额已隐藏",systemImage:"eye.slash")
            } description: {
                Text("仅在这次小荷包对账中显示金额，退出后自动隐藏。")
            } actions: {
                Button("仅本次显示") { showingForSession = true }.buttonStyle(.borderedProminent)
            }
        } else if model.scope == .personal {
            ContentUnavailableView {
                Label("家庭账本专用",systemImage:"person.2")
            } description: { Text("小荷包对账只读取家庭记录。") } actions: { Button("切换到家庭账本") { model.scope = .family } }
        } else if !saved.isEmpty {
            ContentUnavailableView {
                Label("已补录 \(saved.count) 笔",systemImage:"checkmark.circle")
            } description: {
                Text("已记入家庭账本 · " + (account?.name ?? "小荷包"))
            } actions: {
                Button("查看或撤销本次补录") { reviewSaved = true }
                if let account { checkButton(account) }
            }
        } else {
            reviewList
        }
    }

    private func reloadNotices() {
        guard !localOnly else { notices = []; return }
        do { notices = try DatabaseManager.shared.pendingPocketNotices() }
        catch { issue = "未能读取待核对通知，请重新打开小荷包对账。" }
    }

    private var settings:some View {
        NavigationStack {
            Form {
                if drafts.isEmpty && !notices.isEmpty {
                    PocketFilters(notices:notices,filter:$filter)
                }
                Section("导入账单") {
                    if accounts.isEmpty {
                        Button { create = true } label: { Label("新建家庭小荷包",systemImage:"plus.circle") }
                    } else if accounts.count == 1 && account != nil {
                        LabeledContent("小荷包",value:account?.name ?? "")
                    } else {
                        Picker("导入到",selection:$chosen) {
                            Text("请选择小荷包").tag("")
                            ForEach(accounts) { Text($0.name).tag($0.id) }
                        }.disabled(!drafts.isEmpty)
                    }
                    if let account { sources(account) }
                    if busy { ProgressView("正在识别…") }
                    if let importIssue {
                        Text(importIssue).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("提醒") {
                    if let account {
                        checkButton(account)
                        if let last = PocketCheck.last(account.id) {
                            LabeledContent("上次核对",value:last.formatted(date:.abbreviated,time:.shortened))
                        }
                    }
                    ReminderControls(reminder:.shared,title:"每日对账提醒")
                }
                Section {
                    DisclosureGroup("对账说明") { PocketHelp() }
                }
            }
            .navigationTitle("对账设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { settingsOpen = false }.disabled(busy)
                }
            }
            .disabled(busy)
            .sheet(isPresented:$create) { AddAccountSheet(scope:.shared,pocket:true) }
            .interactiveDismissDisabled(busy)
        }
    }

    @ViewBuilder private var reviewList:some View {
        if drafts.isEmpty {
            PocketInboxList(notices:notices,accounts:accounts,preferred:chosen,filter:$filter,
                            settingsOpen:$settingsOpen,refresh:reloadNotices) { ids in
                guard completion.editorClosed(ids) else { reloadNotices(); return }
                onPosted()
                dismiss()
            }
        } else {
            imports
        }
    }

    private var imports: some View {
        List {
            if busy { ProgressView("正在处理…") }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            if account != nil { results }
            else { Text("原账户已变更，请退出后重新对账。").foregroundStyle(.secondary) }
        }
        .modifier(LedgerWidth())
        .disabled(busy)
        .safeAreaInset(edge:.bottom) {
            if allKnown {
                Button("完成本次核对") { finish() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .frame(maxWidth:.infinity).padding().background(.bar)
            } else if !drafts.isEmpty, let account { saveBar(account) }
        }
    }

    private func finish() {
        if canReview, allKnown, failed == 0, let account { PocketCheck.recordBatch(account.id) }
        dismiss()
    }

    private func checkButton(_ account:Account) -> some View {
        let done = PocketCheck.complete([account.id],now:checkedAt)
        return Button {
            checkedAt = Date()
            PocketCheck.setDone(!done,id:account.id,accounts:accounts.map(\.id),now:checkedAt)
            PlanRefresh.schedule(model.recurringItems)
            Task { await dailyReminder.reconcileToday() }
        } label: {
            VStack(alignment:.leading,spacing:4) {
                Label(done ? "今天已核对" : "标记今天已核对",systemImage:done ? "checkmark.circle.fill" : "circle")
                if done && dailyReminder.enabled && !dailyReminder.denied && dailyReminder.issue == nil {
                    Text(PocketCheck.complete(accounts.map(\.id),now:checkedAt) ? "明天照常提醒" : "还有小荷包未核对，今天照常提醒")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityHint(done ? "取消今天的标记" : "所有小荷包核对后，跳过今天的提醒")
    }

    private func sources(_ account:Account) -> some View {
        Group {
            PhotosPicker(selection:$photos,maxSelectionCount:6,matching:.images) {
                Label(drafts.isEmpty ? "识别截图" : "继续添加截图",systemImage:"photo.on.rectangle")
            }
            .onChange(of:photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                read(account) {
                    var combined = PocketStatement()
                    for item in items {
                        do {
                            guard let data = try await item.loadTransferable(type:Data.self) else { combined.failed += 1; continue }
                            let one = try await Task.detached(priority:.userInitiated) { try PocketReader.image(data) }.value
                            combined.rows += one.rows
                            combined.ignored += one.ignored
                            combined.failed += one.failed + (one.rows.isEmpty && one.ignored == 0 ? 1 : 0)
                        } catch { combined.failed += 1 }
                    }
                    return combined
                }
            }
            Button { filePicker = true } label: { Label("导入支付宝账单",systemImage:"doc.badge.plus") }
                .fileImporter(isPresented:$filePicker,allowedContentTypes:[.commaSeparatedText,.plainText]) { result in
                    switch result {
                    case .success(let url):
                        read(account) { try await Task.detached(priority:.userInitiated) { try PocketReader.file(url) }.value }
                    case .failure: importIssue = "未能打开文件，请重新选择 CSV。"
                    }
                }
        }
    }

    @ViewBuilder private var results: some View {
        let exact = drafts.filter { $0.match.exact }
        let possible = drafts.filter { !$0.match.exact && !$0.match.clear }
        let pending = drafts.filter { $0.match.clear && ($0.needsCheck || $0.line.type == .transfer) }
        let fresh = drafts.filter { $0.match.clear && !$0.needsCheck && $0.line.type != .transfer }
        if allKnown {
            Section {
                Label(failed == 0 ? "全部已记，无需补录" : "已识别的订单都已记",systemImage:"checkmark.circle.fill")
                    .foregroundStyle(LedgerPalette.pine)
                if failed > 0 { Text("另有 \(failed) 处未读清，请检查原图或账单。").font(.footnote) }
            }
        }
        Section {
            if drafts.contains(where:{ $0.useBatchMember && !$0.match.exact }) {
                Picker("未标明付款人",selection:Binding(get:{ defaultMember.isEmpty ? me : defaultMember },set:{ id in
                    defaultMember = id
                    for i in drafts.indices where drafts[i].useBatchMember { drafts[i].memberID = id }
                    recheck()
                })) {
                    ForEach(members.keys.sorted(),id:\.self) { id in Text(members[id] ?? "").tag(id) }
                }
            }
            if drafts.contains(where:{ $0.line.inferredDay }) {
                DatePicker("无日期截图按",selection:$assumedDay,in:...Date(),displayedComponents:.date)
                    .environment(\.timeZone,PocketStatement.calendar.timeZone)
                    .onChange(of:assumedDay) { _, day in applyDay(day) }
            }
            if !fresh.isEmpty {
                let all = fresh.allSatisfy(\.selected)
                Button(all ? "取消全选待补录" : "全选待补录") {
                    for i in drafts.indices where drafts[i].match.clear && !drafts[i].needsCheck && drafts[i].line.type != .transfer {
                        drafts[i].picked = !all
                    }
                    recheck()
                }
            }
            if RemoteAIClassifier.isEnabled && selection.contains(where:{ $0.line.type == .expense && !$0.manualCategory }) {
                Button("千问建议分类") { useAI = true }
                    .confirmationDialog("用千问辅助分类？",isPresented:$useAI,titleVisibility:.visible) {
                        Button("发送商户名称") { classify() }
                    } message: { Text("仅发送已选支出的商户名称（去除数字和符号），每次最多 30 笔。") }
            }
        } header: {
            Text("识别 \(drafts.count) 笔 · 已跳过 \(exact.count) 笔重复")
        } footer: {
            VStack(alignment:.leading,spacing:3) {
                let count = selection.filter(\.useBatchMember).count
                if count > 0 {
                    let payer = members[defaultMember.isEmpty ? me : defaultMember] ?? model.memberName
                    Text("有 \(count) 笔未标明付款人，将记在「\(payer)」名下。请核对，也可逐笔修改。")
                }
                if ignored > 0 { Text("已过滤其他交易或未完成记录 \(ignored) 条") }
                if failed > 0 && !allKnown { Text("有 \(failed) 处未读清，请核对原图或账单。") }
            }
        }
        if !fresh.isEmpty {
            Section("待补录 · \(fresh.count)") { ForEach(fresh) { row($0) } }
        }
        if !pending.isEmpty {
            Section("请核对 · \(pending.count)") {
                ForEach(pending) { row($0) }
            }
        }
        if !possible.isEmpty {
            Section {
                ForEach(possible) { row($0) }
            } header: {
                Text("疑似重复 · \(possible.count)")
            } footer: {
                Text("金额与时间相近，默认不选。确认是不同交易后可单独补录。")
            }
        }
        if !exact.isEmpty {
            let membersToCheck = exact.filter { !$0.line.member.isEmpty && $0.line.type == .expense && previous[$0.match.existingID ?? ""] != nil }
            if !membersToCheck.isEmpty {
                Section("家庭账本已有此订单") {
                    ForEach(membersToCheck) { item in
                        if let old = previous[item.match.existingID ?? ""] {
                            LabeledContent(displayTitle(item),value:MoneyFormat.yuan(fromCents:item.line.cents))
                            OrderCorrection(existing:old,order:item.line.order,priorTransfer:item.line.priorTransfer,
                                label:item.line.member,members:members,proposed:item.memberID,purpose:item.line.merchant,
                                category:item.category,account:account)
                        }
                    }
                }
            }
            let shown = Set(membersToCheck.map(\.id))
            if shown.count < exact.count {
                DisclosureGroup("其他重复订单 · 已跳过 \(exact.count - shown.count) 笔") {
                    ForEach(exact.filter { !shown.contains($0.id) }) { item in
                        LabeledContent(displayTitle(item),value:MoneyFormat.yuan(fromCents:item.line.cents))
                    }
                }
            }
        }
    }

    private func displayTitle(_ item:PocketDraft) -> String {
        maskNames ? item.title : item.line.merchant
    }

    private func row(_ item:PocketDraft) -> some View {
        HStack(spacing:8) {
            Button {
                if !item.selected && (!item.match.clear || item.needsCheck || item.line.type == .transfer) {
                    editing = item
                } else if let i = drafts.firstIndex(where:{ $0.id == item.id }) {
                    drafts[i].picked = !item.selected
                    recheck()
                }
            } label: {
                Image(systemName:item.selected ? "checkmark.circle.fill" : "circle").font(.title3)
                    .frame(width:44,height:44).contentShape(Rectangle())
            }.buttonStyle(.borderless)
                .accessibilityLabel((item.selected ? "取消选择" : "选择") + displayTitle(item))
            Button { editing = item } label: {
                VStack(alignment:.leading,spacing:5) {
                    ViewThatFits(in:.horizontal) {
                        HStack {
                            Text(displayTitle(item)).fixedSize()
                            Spacer(minLength:8)
                            amount(item).fixedSize()
                        }
                        VStack(alignment:.leading) { Text(displayTitle(item)).lineLimit(2); amount(item) }
                    }
                    Text(detail(item)).font(.caption).foregroundStyle(.secondary)
                    if !item.match.clear {
                        Text(comparison(item)).font(.caption).foregroundStyle(.secondary)
                    } else if item.line.type == .transfer {
                        Text(others.first(where:{ $0.id == item.otherID })?.name ?? "选择另一家庭账户")
                            .font(.caption).foregroundStyle(.tint)
                    } else if item.needsCheck {
                        Text(maskNames ? "点开核对" : item.line.method + " · 点开核对").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
    private func amount(_ item:PocketDraft) -> some View {
        Text(MoneyFormat.yuan(fromCents:item.effect,signed:true)).fontWeight(.semibold).monospacedDigit()
    }
    private func detail(_ item:PocketDraft) -> String {
        let line = item.line
        let stamp = Self.formatter.string(from:line.date)
        return stamp + (line.missingClock ? "（时间待核）" : "") + (maskNames ? "" : " · " + item.title) + " · " + (members[item.memberID] ?? "待选成员")
    }
    private func comparison(_ item:PocketDraft) -> String {
        if let old = item.match.possible.compactMap({ previous[$0] }).first {
            return "账本已有 " + (maskNames ? BillCategory.find(old.categoryId).name : old.merchant) + " · " + old.paidByName + " · " + Self.formatter.string(from:old.occurredDate)
        }
        return "本次导入中有相近交易"
    }
    private func saveBar(_ account:Account) -> some View {
        VStack(spacing:8) {
            if !selection.isEmpty {
                Text("小荷包余额变化 " + MoneyFormat.yuan(fromCents:effect,signed:true))
                    .monospacedDigit().font(.footnote).foregroundStyle(.secondary)
            }
            Button { confirm = true } label: {
                Text(selection.isEmpty ? "未选择补录记录" : "补录 \(selection.count) 笔到家庭账本")
                    .fontWeight(.semibold).frame(maxWidth:.infinity,minHeight:36)
            }.buttonStyle(.borderedProminent).disabled(selection.isEmpty || busy)
            .confirmationDialog("确认补录到家庭账本？",isPresented:$confirm,titleVisibility:.visible) {
                Button("确认补录 \(selection.count) 笔") { save(account) }
            } message: {
                let count = selection.filter { !$0.match.clear }.count
                Text("「\(account.name)」余额变化 " + MoneyFormat.yuan(fromCents:effect,signed:true) +
                     (count > 0 ? "。含 \(count) 笔疑似重复。" : "。") + "已开启家庭同步时，家人也能看到这些交易。")
            }
        }.frame(maxWidth:600).padding().frame(maxWidth:.infinity).background(.bar)
    }

    private static let formatter:DateFormatter = {
        let f = DateFormatter()
        f.calendar = PocketStatement.calendar
        f.timeZone = f.calendar.timeZone
        f.dateFormat = "yyyy/M/d HH:mm"
        return f
    }()

    private func read(_ account:Account, parse:@escaping () async throws -> PocketStatement) {
        guard !busy, canReview else { return }
        importIssue = nil
        chosen = account.id
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await parse()
                guard canReview, self.account == account else { throw LedgerError("账户已变更，请重新选择") }
                guard !result.rows.isEmpty else {
                    throw LedgerError("没有读到可补录的小荷包交易。请保留小荷包标题、时间和金额，或检查 CSV 的付款方式。")
                }
                guard drafts.count + result.rows.count <= 1500 else { throw LedgerError("请分批导入，每次最多核对 1500 笔。") }
                let rows = try await Task.detached(priority:.userInitiated) {
                    try DatabaseManager.shared.pocketHistory()
                }.value
                guard canReview, self.account == account else { return }
                loadHistory(rows,account)
                ignored += result.ignored
                failed += result.failed
                let multiple = accounts.count > 1 || Set(result.rows.map(\.method)).count > 1
                let memberMap = members, user = defaultMember.isEmpty ? me : defaultMember
                drafts += result.rows.map { PocketDraft(line:$0,members:memberMap,me:user,multiple:multiple) }
                notice = ""
                applyDay(assumedDay)
                settingsOpen = false
            } catch { importIssue = error.localizedDescription }
        }
    }
    private func loadHistory(_ rows:[TransactionRecord],_ account:Account) {
        var index = PocketIndex(), names = [me:model.memberName]
        for row in rows {
            index.add(row.pocketKey(account.id))
            if !row.paidByMemberId.isEmpty && !row.paidByName.isEmpty && names[row.paidByMemberId] == nil {
                names[row.paidByMemberId] = row.paidByName
            }
        }
        history = index
        previous = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
        members = names
    }

    private func applyDay(_ day:Date) {
        let c = PocketStatement.calendar
        var changes = drafts
        for i in changes.indices where changes[i].line.inferredDay {
            let old = changes[i].line.date
            let time = c.dateComponents([.hour,.minute,.second],from:old)
            if !c.isDate(day,inSameDayAs:old),
               let updated = c.date(bySettingHour:time.hour ?? 0,minute:time.minute ?? 0,second:time.second ?? 0,of:day) {
                changes[i].line.date = updated
            }
        }
        drafts = changes
        recheck()
    }
    private func recheck() {
        var index = history, rows = drafts
        let valid = Set(others.map(\.id))
        for i in rows.indices {
            var item = rows[i]
            let next = index.match(item.key)
            item.picked = next.retainedChoice(item.picked,previous:item.match)
            item.match = next
            let ready = item.line.date <= Date() && members[item.memberID] != nil &&
                (item.line.type != .transfer || valid.contains(item.otherID))
            if !ready { item.needsCheck = true }
            item.selected = ready && !next.exact && (item.picked ?? (next.clear && !item.needsCheck && item.line.type != .transfer))
            rows[i] = item
            if !next.exact { index.add(item.key) }
        }
        drafts = rows
    }
    private func save(_ account:Account) {
        guard !busy, canReview, !selection.isEmpty, self.account == account else { return }
        busy = true
        defer { busy = false }
        do {
            let counter = others, names = members
            let batch = try selection.map { try $0.write(to:account,others:counter,members:names) }
            let included = selection
            saved = try model.recordPocket(batch,account:account,sessionVisible:showingForSession)
            if !saved.isEmpty && failed == 0 && drafts.allSatisfy({ $0.selected || $0.match.exact }) {
                PocketCheck.recordBatch(account.id)
            }
            for row in included where !row.line.member.isEmpty && row.rememberPayer {
                DatabaseManager.shared.rememberReceiptPayer(row.memberID,label:row.line.member)
            }
            drafts = []
            previous = [:]
            history = PocketIndex()
        } catch {
            if let current = try? DatabaseManager.shared.pocketHistory() {
                loadHistory(current,account)
                recheck()
            }
            issue = error.localizedDescription
        }
    }

    private func classify() {
        guard RemoteAIClassifier.isEnabled, !busy, canReview else { return }
        busy = true
        Task {
            defer { busy = false }
            var count = 0
            let items = selection.filter { $0.line.type == .expense && !$0.manualCategory }.prefix(30)
            for row in items {
                guard canReview, !Task.isCancelled, RemoteAIClassifier.isEnabled else { return }
                let safe = row.line.merchant.filter { $0.isLetter }
                guard safe.count >= 2 else { continue }
                let suggested = await RemoteAIClassifier.shared.classifyMerchant(merchant:String(safe),channel:"支付宝")
                if let id = suggested.category, BillCategory.all.contains(where:{ $0.id == id && $0.type == .expense }),
                   let i = drafts.firstIndex(where:{ $0.id == row.id }) {
                    drafts[i].category = id
                    count += 1
                }
            }
            notice = count > 0 ? "已为 \(count) 笔建议分类，可点开修改。" : "未获得新分类，已保留本机结果。"
        }
    }
}

struct PocketNoticeSheet:View {
    @Environment(\.pocketSessionVisible) private var sessionVisible
    let notice:PocketNotice
    let similar:[PocketNotice]
    let accounts:[Account]
    let preferred:String
    let ignore:([PocketNotice])->Void
    @AppStorage("fc15_mask_names") private var maskNames = false
    let saved:([TransactionRecord])->Void
    @EnvironmentObject private var model:AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var pocketID = ""
    @State private var members:[String:String] = [:]
    @State private var draft:PocketDraft?
    @State private var rows:[TransactionRecord] = []
    @State private var issue:String?
    @State private var duplicate:PocketMatch?

    private var account:Account? { accounts.first { $0.id == pocketID } }
    private var others:[Account] { model.sharedAccounts.map(\.account).filter { $0.id != pocketID } }
    private var payerLabel:String {
        guard !maskNames else { return "小荷包" }
        guard let draft, draft.rememberedMemberID != nil else { return notice.member }
        return members[draft.memberID] ?? notice.member
    }

    var body:some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        Text(MoneyFormat.yuan(fromCents:notice.cents)).monospacedDigit()
                    } label: {
                        HStack(spacing:6) {
                            if draft?.rememberedMemberID != nil {
                                Menu {
                                    ForEach(members.keys.sorted(),id:\.self) { id in
                                        Button {
                                            draft?.memberID = id
                                            draft?.rememberPayer = false
                                        } label: {
                                            if draft?.memberID == id {
                                                Label(members[id] ?? "",systemImage:"checkmark")
                                            } else { Text(members[id] ?? "") }
                                        }
                                    }
                                } label: {
                                    HStack(spacing:4) {
                                        Text(payerLabel)
                                        Image(systemName:"chevron.up.chevron.down").font(.caption)
                                    }.frame(minHeight:44)
                                }
                                .accessibilityLabel("更改成员")
                                .accessibilityValue(payerLabel)
                            } else {
                                Text(payerLabel)
                            }
                            Text("· " + notice.direction)
                        }
                    }.font(.headline)
                    Picker("家庭小荷包",selection:$pocketID) {
                        Text("请选择").tag("")
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }
                } footer: {
                    if !similar.isEmpty {
                        Text("按一笔处理 " + String(similar.count + 1) + " 条相似通知。若是多笔交易，请返回列表分开核对。")
                    }
                    if notice.receiptOrder != nil {
                        Text("账单截图 · " + notice.date.formatted(date:.abbreviated,time:.standard))
                    } else if missingField == .pocket && !accounts.isEmpty {
                        Text("通知来自「\(notice.pocket)」，请选择家庭小荷包。")
                    } else if account?.name != notice.pocket {
                        Text("通知来自「\(notice.pocket)」")
                    }
                }
                if accounts.isEmpty {
                    Text("请返回对账列表，在右上角的设置中新建家庭小荷包。").foregroundStyle(.secondary)
                } else if let draft {
                    editor(Binding(get:{ self.draft ?? draft },set:{ self.draft = $0 }))
                }
            }
            .navigationTitle(notice.receiptOrder == nil ? "核对小荷包通知" : "核对截图").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    confirmButton
                }
            }
            .onChange(of:pocketID) { _, _ in draft?.otherID = "" }
            .task { if draft == nil { await load() } }
            .alert("未入账",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
                Button("好") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }

    private enum MissingField { case pocket, otherAccount, member, description }

    private var missingField:MissingField? {
        guard let draft else { return nil }
        guard account != nil else { return .pocket }
        if draft.line.type == .transfer && !others.contains(where:{ $0.id == draft.otherID }) {
            return .otherAccount
        }
        guard members[draft.memberID] != nil else { return .member }
        if draft.line.merchant.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return .description }
        return nil
    }

    private var canConfirm:Bool { draft != nil && missingField == nil }

    private var confirmButton:some View {
        Button(similar.isEmpty ? "确认记入" : "合并记入") { commit() }
            .fontWeight(.semibold)
            .accessibilityLabel(similar.isEmpty ? "确认记入家庭账本" : "合并通知，记入一笔")
            .disabled(!canConfirm)
            .confirmationDialog(duplicate?.exact == true ? "该订单已有账单" : "已有相近账单，确定是另一笔？",isPresented:Binding(
                get:{ duplicate != nil },set:{ if !$0 { duplicate = nil } }),
                titleVisibility:.visible,presenting:duplicate) { approved in
                    Button(similar.isEmpty ? "已记过，忽略通知" : "已记过，忽略本组通知") {
                        ignore([notice] + similar)
                        dismiss()
                    }
                    if !approved.exact {
                        Button("确认是另一笔，仍然入账") { commit(approved:approved) }
                    }
                } message: { approved in
                    if let old = rows.first(where:{ $0.id == approved.existingID || approved.possible.contains($0.id) }) {
                        Text((maskNames ? BillCategory.find(old.categoryId).name : old.merchant) + " · " + MoneyFormat.yuan(fromCents:old.amountCents) + "\n"
                             + old.paidByName + " · " + old.occurredDate.formatted(date:.abbreviated,time:.shortened))
                    }
                }
    }

    @ViewBuilder private func editor(_ entry:Binding<PocketDraft>) -> some View {
        let current = entry.wrappedValue
        let transfer = current.line.type == .transfer
        Section {
            Picker("用途",selection:entry.line.type) {
                if notice.incoming { Text("收入").tag(TransactionType.income) }
                else { Text("支出").tag(TransactionType.expense) }
                Text("账户转账").tag(TransactionType.transfer)
            }.pickerStyle(.segmented)
            if transfer {
                Picker(notice.incoming ? "转出账户" : "转入账户",selection:entry.otherID) {
                    Text("请选择").tag("")
                    ForEach(others) { Text($0.name).tag($0.id) }
                }
                if missingField == .otherAccount {
                    Text(others.isEmpty ? "转账需要另一个家庭账户。" :
                        (notice.incoming ? "请选择转出账户。" : "请选择转入账户。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                CategoryButton(kind:current.line.type,value:current.category) { entry.wrappedValue.category = $0 }
            }
            if current.rememberedMemberID == nil {
                Picker("成员",selection:entry.memberID) {
                    Text("请选择").tag("")
                    ForEach(members.keys.sorted(),id:\.self) { id in Text(members[id] ?? "").tag(id) }
                }
            }
            if missingField == .member {
                Text(members.isEmpty ? "未找到家庭成员，请返回列表刷新后重试。" : "请选择成员。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if current.memberID != current.rememberedMemberID && !PaymentOrder.aliases(notice.member).isEmpty {
                Toggle("在本机记住这个称呼",isOn:entry.rememberPayer)
            }
            LabeledContent("说明") {
                TextField("用途",text:entry.line.merchant).multilineTextAlignment(.trailing)
            }
            if missingField == .description {
                Text("请填写说明。").font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            Text("只调整账面余额，不会发起支付。")
        }
    }

    private func load() async {
        let matches = accounts.filter { $0.name == notice.pocket }
        if matches.count == 1 { pocketID = matches[0].id }
        else if matches.contains(where:{ $0.id == preferred }) { pocketID = preferred }
        do {
            let result = try await Task.detached(priority:.userInitiated) {
                let db = DatabaseManager.shared
                return try (db.receiptMembers(),db.pocketHistory())
            }.value
            members = result.0
            rows = result.1
            draft = PocketDraft(notice:notice,members:members,me:DatabaseManager.shared.currentMemberId)
        } catch { issue = error.localizedDescription }
    }

    private func commit(approved:PocketMatch? = nil) {
        guard canConfirm, let account, var entry = draft else { return }
        var index = PocketIndex()
        for row in rows { index.add(row.pocketKey(account.id)) }
        entry.match = index.match(entry.key)
        entry.match.possible.formUnion(PocketSignal(notice).candidates(in:rows))
        guard entry.match.clear || entry.match == approved else { duplicate = entry.match; return }
        entry.selected = true
        do {
            var edit = try entry.write(to:account,others:others,members:members)
            edit.noticeID = notice.id
            edit.similar = similar
            let bills = try model.recordPocket([edit],account:account,sessionVisible:sessionVisible)
            if entry.rememberPayer { DatabaseManager.shared.rememberReceiptPayer(entry.memberID,label:notice.member) }
            saved(bills)
            dismiss()
        } catch {
            if let latest = try? DatabaseManager.shared.pocketHistory() { rows = latest }
            issue = error.localizedDescription
        }
    }
}

#if targetEnvironment(simulator) && FAMILY_TESTFLIGHT
// Keep a non-sensitive stage marker outside the disposable databases.
// A release build can trap without leaving a source location in the host log.
func pocketFixtureStage(_ stage:String) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fc-pocket-check")
    try? Data(stage.utf8).write(to:url,options:.atomic)
}

func pocketFixtureCheck(_ valid:Bool, file:String = #fileID, line:Int = #line) {
    guard valid else {
        pocketFixtureStage("failed \(file) \(line)")
        preconditionFailure("Pocket check failed")
    }
}

@MainActor
private func verifyPocketReturn(_ bills:[TransactionRecord]) {
    let ids = bills.map(\.id)
    for origin in [AppTab.bills, .accounts] {
        var current = origin
        var receipts = [[String]]()
        var completion = PocketReviewCompletion()
        pocketFixtureCheck(!completion.editorClosed([]))
        completion.finish(select:{ current = $0 },announce:{ receipts.append($0) })
        pocketFixtureCheck(current == origin && receipts.isEmpty)
        pocketFixtureCheck(completion.editorClosed(ids))
        pocketFixtureCheck(!completion.editorClosed(ids))
        for _ in 0..<2 {
            completion.finish(select:{ current = $0 },announce:{ receipts.append($0) })
        }
        pocketFixtureCheck(current == .bills && receipts == [ids])
    }
}

// Disposable CI fixture only. Check the action through the same commit path as the UI.
@MainActor
func verifyPocketNoticeOnSimulator() async throws {
    pocketFixtureStage("shortcut")
    let db = DatabaseManager.shared
    let title = "小荷包「日常消费」资金变动"
    let body = "Alex 支付了 0.01 元，点击查看详情>"
    let account = Account(id:"ci-notice",ledgerId:DatabaseManager.familyLedgerID,name:"日常消费",
        scope:.shared,type:.wallet,matchKeywordsJSON:"[\"小荷包\"]",initialBalanceCents:100,anchorAt:0,isDeleted:false,updatedAt:1)
    try db.saveAccount(account)
    func balance() throws -> Int? {
        try db.fetchAccountBalanceSummaries().first(where:{ $0.id == account.id })?.currentBalanceCents
    }
    let opening = try balance()
    let before = try db.pocketHistory().count
    let intent = CollectPocketNoticeIntent()
    // A second notification for a merchant collection is not a family payment.
    intent.noticeTitle = "你已成功收款0.01元（老顾客消费）"
    intent.noticeBody = "已转入余额 免费点单工具>>"
    _ = try await intent.perform()
    intent.noticeTitle = title
    UserDefaults.standard.removeObject(forKey: PocketNotice.missedKey)
    intent.noticeBody = "Alex支付了0.01元，支付失败"
    _ = try await intent.perform()
    pocketFixtureCheck(UserDefaults.standard.double(forKey: PocketNotice.missedKey) == 0)
    intent.noticeBody = "Alex支付了0.01元，通知格式有变化"
    _ = try await intent.perform()
    let noPayments = try db.pendingPocketCount()
    pocketFixtureCheck(noPayments == 0)
    let missed = UserDefaults.standard.double(forKey: PocketNotice.missedKey)
    pocketFixtureCheck(missed > 0)
    pocketFixtureCheck(UserDefaults.standard.string(forKey:"fc_last_pocket_result") == "未识别到交易，可用账单截图补录")
    intent.noticeBody = title
    do {
        _ = try await intent.perform()
        preconditionFailure("Missing body accepted")
    } catch is LedgerError {}
    pocketFixtureCheck(UserDefaults.standard.string(forKey:"fc_last_pocket_result") == "请检查通知标题和正文的绑定")
    intent.noticeBody = body
    _ = try await intent.perform()
    let pending = try db.pendingPocketNotices()
    let after = try db.pocketHistory().count
    let unconfirmed = try balance()
    pocketFixtureCheck(pending.count == 1 && after == before && opening == 100 && unconfirmed == opening)
    pocketFixtureCheck(UserDefaults.standard.double(forKey:"fc_last_pocket_saved") >= missed)
    pocketFixtureCheck(PocketNotice.saveResult(syncFailed:true) == "已加入待核对，当时未能同步到家庭")
    pocketFixtureCheck(UserDefaults.standard.string(forKey:"fc_last_pocket_result") == PocketNotice.saveResult(syncFailed:false))
    let notice = pending[0]
    pocketFixtureCheck(notice.cents == 1 && notice.member == "Alex" && notice.pocket == "日常消费" && !notice.incoming)
    pocketFixtureCheck(notice.kind == .payment && notice.suggestedType == .expense)
    pocketFixtureCheck(!UserDefaults.standard.bool(forKey:"fc_automation_error"))
    pocketFixtureCheck(UserDefaults.standard.double(forKey: PocketNotice.missedKey) == missed)
    UserDefaults.standard.removeObject(forKey: PocketNotice.missedKey)
    guard let peer = PocketNotice.parse(title:title,body:"Alex支付了0.01元，点击查看详情>",now:notice.date),
          let move = PocketNotice.parse(title:title,body:"Alex转出了0.01元，点击查看详情>",now:notice.date) else {
        preconditionFailure("Failed to parse payment or transfer")
    }
    let groups = PocketGroup.make([notice,peer,move])
    pocketFixtureCheck(groups.count == 2 && groups.first(where:{ $0.combined })?.first.kind == .payment)
    pocketFixtureCheck(move.kind == .outgoing && move.suggestedType == .transfer)
    pocketFixtureCheck([move,peer].filter(PocketFilter(direction:"支付").includes) == [peer])
    let paymentWire = PocketWire.message(notice.id,notice:notice)
    let oldTransfer = PocketWire.message(move.id,notice:move)
    let closed = PocketWire.message(notice.id)
    pocketFixtureCheck(paymentWire.ledgerId != "familycost.pocket.inbox.v1" && oldTransfer.ledgerId == "familycost.pocket.inbox.v1")
    pocketFixtureCheck(closed.ledgerId == oldTransfer.ledgerId && closed.id == paymentWire.id && closed.updatedAt == 2)
    pocketFixtureCheck(PocketWire.pending(paymentWire) == notice && PocketWire.pending(closed) == nil)
    pocketFixtureCheck(PocketWire.acknowledged([paymentWire], by: [paymentWire]))
    pocketFixtureCheck(!PocketWire.acknowledged([paymentWire, oldTransfer], by: [paymentWire]))
    pocketFixtureCheck(PocketWire.acknowledged([paymentWire], by: [closed]))
    pocketFixtureCheck(!PocketWire.acknowledged([closed], by: [paymentWire]))
    var invalidPayment = paymentWire
    invalidPayment.amountCents = 0
    pocketFixtureCheck(!PocketWire.acknowledged([paymentWire], by: [invalidPayment]))
    pocketFixtureCheck(!PocketBatchPurpose.suggested(.payment).transfer)
    pocketFixtureCheck(PocketBatchPurpose.suggested(.outgoing).transfer && PocketBatchPurpose.suggested(.incoming).transfer)
    do {
        _ = try PocketBatchPurpose.suggested(.outgoing).write(move,account:account,others:[],payer:"me",members:["me":"成员"])
        preconditionFailure("Transfer without a destination accepted")
    } catch is LedgerError {}
    pocketFixtureCheck(PocketWire.pending(PocketWire.message(move.id,notice:move)) == move)
    pocketFixtureCheck(PocketNotice.parse(title:title,body:"Alex 转入 1.00元")?.kind == .incoming)
    pocketFixtureCheck(PocketNotice.parse(title:title,body:"小明转入了1,002.50元")?.cents == 100250)
    for text in ["Alex付款了12.80元，点击查看详情>>", "Alex消费了１２.８０元。\n点击查看详情",
                 "Alex\u{200B}支付了 ¥12.80元，\n点击查看详情>"] {
        let entry = PocketNotice.parse(title:"小荷包【日常消费】资金变动",body:text)
        pocketFixtureCheck(entry?.cents == 1280 && entry?.member == "Alex" && entry?.kind == .payment)
    }
    for invalid in ["Alex未付款了2元","Alex消费了1元，已退款","Alex支付了1元\nAlex支付了1元",
                    "小明转出了0元","小明转出了1.234元","小明转出了3元，交易失败","验证码123转出2元","领取红包2元",
                    "Alex支付了0.00元","Alex支付了1.001元","Alex支付了1元，退款中","Alex支付了1元，已撤销",
                    "请立即支付0.01元","Alex待支付1元","Alex支付失败了1元","Alex支付了1元，另支付了2元"] {
        pocketFixtureCheck(PocketNotice.parse(title:title,body:invalid) == nil)
    }
    pocketFixtureCheck(PocketNotice.parse(title:"交易提醒",body:body) == nil)

    let remote = try DatabaseManager(testFile:FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".sqlite"))
    let wire = try JSONEncoder().encode(db.makeSanitizedFamilySyncPacket())
    pocketFixtureCheck(!String(decoding:wire,as:UTF8.self).contains("点击查看详情"))
    let snapshot = try JSONDecoder().decode(FamilySyncPacket.self,from:wire)
    _ = try remote.applyFamilySyncPacket(snapshot)
    _ = try remote.applyFamilySyncPacket(snapshot)
    let shared = try remote.pendingPocketNotices()
    let isolated = try remote.transaction(id:PocketWire.prefix + notice.id)
    pocketFixtureCheck(shared == [notice] && isolated == nil)

    let members = try db.receiptMembers()
    pocketFixtureStage("notification defaults")
    pocketFixtureCheck(FamilySyncIssue.classify(URLError(.timedOut)) == .timeout)
    pocketFixtureCheck(FamilySyncIssue.classify(URLError(.notConnectedToInternet)) == .connection)
    pocketFixtureCheck(FamilySyncIssue.classify(NSError(domain:"FamilyCost.RemoteSync",code:403)) == .access)
    pocketFixtureCheck(FamilySyncIssue.classify(NSError(domain:"FamilyCost.RemoteSync",code:503)) == .busy)
    pocketFixtureCheck(FamilySyncIssue.classify(FamilySyncIssue.incomplete) == .incomplete)
    pocketFixtureCheck(ForegroundSyncPace.paused.seconds(after:0) == nil)
    pocketFixtureCheck(ForegroundSyncPace.standard.seconds(after:0) == 15)
    pocketFixtureCheck(ForegroundSyncPace.ledger.seconds(after:0) == 3 && ForegroundSyncPace.inbox.seconds(after:10) == 6)
    var config = RemoteSyncConfig(syncMode:.hybrid,provider:.customHTTP,endpointURL:"https://example.invalid",apiKey:"",familyCode:"CI")
    pocketFixtureCheck(config.needsReviewRetry(nasFailed:true,lanConnected:false))
    pocketFixtureCheck(!config.needsReviewRetry(nasFailed:true,lanConnected:true))
    pocketFixtureCheck(!config.needsReviewRetry(nasFailed:false,lanConnected:false))
    config.syncMode = .offline
    pocketFixtureCheck(!config.needsReviewRetry(nasFailed:true,lanConnected:false))
    let me = db.currentMemberId
    let alias = "CI" + String(UUID().uuidString.prefix(8))
    let inferred = db.receiptPayerMatch(alias,members:[me:alias])
    pocketFixtureCheck(inferred.id == me && !inferred.remembered)
    db.rememberReceiptPayer(me,label:alias)
    let remembered = db.receiptPayerMatch(alias,members:members)
    pocketFixtureCheck(remembered.id == me && remembered.remembered)
    pocketFixtureCheck(db.receiptPayerMatch(alias + "(示例)",members:members).id == me)
    pocketFixtureCheck(db.receiptPayerMatch(alias + "(示例)",members:["peer":"示例",me:"我"]).id == nil)
    pocketFixtureCheck(db.receiptPayerMatch(PaymentOrder.unknownPayer,members:members).id == nil)
    pocketFixtureCheck(!db.receiptPayerMatch(alias,members:[:]).remembered)
    let conflict = db.receiptPayerMatch(alias,members:[me:"甲","other":alias])
    pocketFixtureCheck(conflict.id == nil && !conflict.remembered)
    db.rememberReceiptPayer(me,label:notice.member)
    var draft = PocketDraft(notice:notice,members:members,me:me)
    pocketFixtureCheck(draft.rememberedMemberID == me && draft.memberID == me)
    pocketFixtureCheck(draft.title == "生活支出" && draft.line.date == notice.date)
    let batch = try PocketBatchPurpose.suggested(.payment).write(notice,account:account,others:[],payer:me,members:members)
    pocketFixtureCheck(batch.bill.categoryId == draft.category && batch.bill.occurredAt == notice.received)
    draft.selected = true
    // A stale editor cannot move a notification into the wrong billing month.
    var stale = draft
    stale.line.date = notice.date.addingTimeInterval(-32 * 86400)
    var edit = try stale.write(to:account,others:[],members:members)
    edit.noticeID = notice.id
    let invalid = PocketWrite(bill:edit.bill,approved:PocketMatch(exact:true),noticeID:notice.id)
    do {
        _ = try db.insertPocket([invalid],account:account)
        preconditionFailure("Invalid notice should roll back")
    } catch is LedgerError {}
    let retained = try db.pendingPocketCount()
    pocketFixtureCheck(retained == 1)
    let bills = try db.insertPocket([edit],account:account)
    pocketFixtureCheck(bills.count == 1 && bills[0].amountCents == 1)
    verifyPocketReturn(bills)
    pocketFixtureCheck(bills[0].occurredAt == notice.received && bills[0].categoryId == BillCategory.livingExpense.id)
    do {
        _ = try db.insertPocket([edit],account:account)
        preconditionFailure("Same notice committed twice")
    } catch is LedgerError {}
    let confirmedBalance = try balance()
    pocketFixtureCheck(confirmedBalance == 99)
    let posted = try JSONEncoder().encode(db.makeSanitizedFamilySyncPacket())
    _ = try remote.applyFamilySyncPacket(JSONDecoder().decode(FamilySyncPacket.self,from:posted))
    _ = try remote.applyFamilySyncPacket(snapshot)
    let mirrored = try remote.transaction(id:bills[0].id)
    let outstanding = try remote.pendingPocketCount()
    pocketFixtureCheck(mirrored?.occurredAt == notice.received && mirrored?.categoryId == draft.category)
    pocketFixtureCheck(outstanding == 0 && mirrored?.pocketCheckerID == db.currentMemberId &&
        mirrored?.pocketCheckedAt != nil && mirrored?.pocketCheckedBy == db.currentMemberName)
    do {
        _ = try remote.insertPocket([edit],account:account)
        preconditionFailure("Stale confirmation on remote")
    } catch is LedgerError {}
    guard let ignored = PocketNotice.parse(title:title,body:body) else { preconditionFailure() }
    try db.enqueuePocketNotice(ignored)
    let beforeIgnore = try db.makeSanitizedFamilySyncPacket()
    _ = try remote.applyFamilySyncPacket(beforeIgnore)
    var index = PocketIndex()
    index.add(bills[0].pocketKey(account.id))
    pocketFixtureCheck(index.match(draft.key).possible.contains(bills[0].id))
    try db.ignorePocketNotice(ignored.id)
    _ = try remote.applyFamilySyncPacket(db.makeSanitizedFamilySyncPacket())
    _ = try remote.applyFamilySyncPacket(beforeIgnore)
    let afterIgnore = try remote.pendingPocketCount()
    pocketFixtureCheck(afterIgnore == 0)
    let remaining = try db.pendingPocketCount()
    let finalBalance = try balance()
    let original = try db.transaction(id:bills[0].id)
    pocketFixtureCheck(remaining == 0 && original == bills[0] && finalBalance == confirmedBalance)
    pocketFixtureStage("batch")
    try await verifyPocketBatch(remote,account:account,time:notice.received)
    pocketFixtureStage("transfer intent")
    intent.noticeBody = "小明转出了0.01元，点击查看详情>"
    _ = try await intent.perform()
    let transfers = try db.pendingPocketNotices()
    pocketFixtureCheck(transfers.count == 1 && transfers.first?.kind == .outgoing)
    try db.ignorePocketNotice(transfers[0].id)
    pocketFixtureStage("receipt awaiting payer")
    try await verifyUnmatchedReceipt(db, account: account)
    pocketFixtureStage("second intent")
    intent.noticeBody = body
    _ = try await intent.perform()
    pocketFixtureStage("completed")
}

@MainActor
private func verifyUnmatchedReceipt(_ db:DatabaseManager, account:Account) async throws {
    let number = "2024021200000000000000009876"
    let raw = ["昨天23:42","-3.00","交易成功","转账说明转出到余额","账单分类账户存取",
               "创建时间2024-02-1223:42:19","订单号" + number,"账单备注停车"]
    guard let parsed = PaymentOrder.memberExpense(raw) else { preconditionFailure("receipt") }
    let before = try db.pocketHistory().count
    for _ in 0..<2 { _ = try await recordShortcutScreenshot(parsed:parsed) }
    let queued = try db.pendingPocketNotices()
    let after = try db.pocketHistory().count
    pocketFixtureCheck(queued.count == 1 && before == after)
    guard let first = queued.first else { preconditionFailure() }
    pocketFixtureCheck(first.receiptOrder == parsed.orderKey && first.receiptPurpose == "停车")
    let data = try JSONEncoder().encode(db.makeSanitizedFamilySyncPacket())
    pocketFixtureCheck(!String(decoding:data,as:UTF8.self).contains(number))
    let peer = try DatabaseManager(testFile:FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".sqlite"))
    let packet = try JSONDecoder().decode(FamilySyncPacket.self,from:data)
    _ = try peer.applyFamilySyncPacket(packet)
    _ = try peer.applyFamilySyncPacket(packet)
    let shared = try peer.pendingPocketNotices()
    pocketFixtureCheck(shared == [first])
    let me = peer.currentMemberId
    let members = try peer.receiptMembers()
    var review = PocketDraft(notice:first,members:members,me:me)
    pocketFixtureCheck(review.memberID.isEmpty && review.line.merchant == "停车" && review.category == "transport")
    review.memberID = me
    review.selected = true
    var edit = try review.write(to:account,others:[],members:members)
    edit.noticeID = first.id
    let opening = try peer.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
    let saved = try peer.insertPocket([edit],account:account)
    pocketFixtureCheck(saved.count == 1 && saved[0].amountCents == 300 && saved[0].occurredAt == first.received)
    pocketFixtureCheck(saved[0].id == PaymentOrder.sharedID(parsed.orderKey) && saved[0].fingerprint == parsed.orderKey)
    _ = try peer.applyFamilySyncPacket(packet)
    let pending = try peer.pendingPocketNotices()
    let repeated = try peer.enqueuePocketReceipt(first)
    pocketFixtureCheck(pending.isEmpty && !repeated)
    try db.ignorePocketNotice(first.id)

    pocketFixtureStage("offline receipt and payment notice")
    let other = try DatabaseManager(testFile:FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".sqlite"))
    try other.saveAccount(account)
    let signal = PocketNotice(id:UUID().uuidString,pocket:account.name,member:"Alex",cents:300,
                              incoming:false,received:first.received + 4,payment:true)
    try other.enqueuePocketNotice(signal)
    let write = try PocketBatchPurpose.suggested(.payment).write(signal,account:account,others:[],payer:me,members:members)
    let posted = try other.insertPocket([write],account:account)
    guard let notice = posted.first, let opening else { preconditionFailure("missing fixture") }
    var different = notice
    different.accountId = "other-pocket"
    pocketFixtureCheck(!different.matchesPocketReceipt(saved[0]))
    different = notice
    different.paidByMemberId = "someone-else"
    pocketFixtureCheck(!different.matchesPocketReceipt(saved[0]))
    different = notice
    different.occurredAt = first.received + 91
    pocketFixtureCheck(!different.matchesPocketReceipt(saved[0]))
    let screenshotPacket = try peer.makeSanitizedFamilySyncPacket()
    let noticePacket = try other.makeSanitizedFamilySyncPacket()
    for _ in 0..<2 {
        _ = try other.applyFamilySyncPacket(screenshotPacket)
        _ = try peer.applyFamilySyncPacket(noticePacket)
        for store in [peer,other] {
            let held = try store.transaction(id:notice.id)
            let balance = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
            pocketFixtureCheck(held?.duplicateOf == saved[0].id && held?.needsReview == true && balance == opening - 300)
        }
    }
    _ = try peer.confirmTransactionReview(id:notice.id)
    _ = try other.applyFamilySyncPacket(peer.makeSanitizedFamilySyncPacket())
    _ = try other.applyFamilySyncPacket(noticePacket)
    let kept = try other.transaction(id:notice.id)
    let both = try other.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
    pocketFixtureCheck(kept?.separateFrom == saved[0].id && kept?.needsReview == false && both == opening - 600)
}

@MainActor
private func verifyPocketBatch(_ db:DatabaseManager,account:Account,time:Int64) async throws {
    let one = PocketNotice(id:UUID().uuidString,pocket:account.name,member:"甲",cents:200,incoming:false,received:time)
    let two = PocketNotice(id:UUID().uuidString,pocket:account.name,member:"乙",cents:500,incoming:true,received:time)
    try db.enqueuePocketNotice(one)
    try db.enqueuePocketNotice(two)
    let filter = PocketFilter(pocket:account.name,member:"甲",direction:"转出")
    let visible = try db.pendingPocketNotices().filter(filter.includes)
    pocketFixtureCheck(visible == [one])
    let members = ["payer-one":"甲","payer-two":"乙"]
    let out = try PocketBatchPurpose(category:"other_expense").write(one,account:account,others:[],
        payer:"payer-one",members:members)
    let incoming = try PocketBatchPurpose(category:"other_income").write(two,account:account,others:[],
        payer:"payer-two",members:members)
    let bad = PocketWrite(bill:incoming.bill,approved:PocketMatch(exact:true),noticeID:two.id)
    do {
        _ = try db.insertPocket([out,bad],account:account)
        preconditionFailure("Invalid batch succeeded")
    } catch is LedgerError {}
    let pending = try db.pendingPocketCount()
    let early = try db.transaction(id:PocketWire.billPrefix + one.id)
    pocketFixtureCheck(pending == 2 && early == nil)
    let rows = try db.insertPocket([out,incoming],account:account)
    let remaining = try db.pendingPocketCount()
    pocketFixtureCheck(remaining == 0 && rows.count == 2 && rows[0].type == .expense && rows[1].type == .income)
    verifyPocketReturn(rows)
    pocketFixtureCheck(rows[0].paidByMemberId == "payer-one" && rows[1].paidByMemberId == "payer-two")
    pocketFixtureCheck(rows.allSatisfy { $0.pocketCheckerID == db.currentMemberId && $0.pocketCheckedAt != nil })
    _ = try db.softDeleteTransaction(id:rows[0].id)
    let undone = try db.currentReceipt(rows)
    pocketFixtureCheck(undone.count == 2 && undone[0].isDeleted && undone.filter(\.includedInReceipt).count == 1)
    _ = try db.restoreTransaction(id:rows[0].id)
    let restored = try db.currentReceipt(rows)
    pocketFixtureCheck(restored.filter(\.includedInReceipt).count == 2)

    // Independent captures, different IDs, same original notification fields.
    let second = try DatabaseManager(testFile:FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".sqlite"))
    try second.saveAccount(account)
    let push = PocketNotice(id:UUID().uuidString,pocket:one.pocket,member:one.member,
        cents:one.cents,incoming:false,received:time - 12)
    try second.enqueuePocketNotice(push)
    let independent = try PocketBatchPurpose(category:"other_expense").write(push,account:account,others:[],
        payer:"payer-one",members:members)
    let independentBills = try second.insertPocket([independent],account:account)
    let fromFirst = try db.makeSanitizedFamilySyncPacket()
    let fromSecond = try second.makeSanitizedFamilySyncPacket()
    _ = try db.applyFamilySyncPacket(fromSecond)
    _ = try second.applyFamilySyncPacket(fromFirst)
    for store in [db,second] {
        let receipt = try store.currentReceipt([rows[0],independentBills[0]])
        pocketFixtureCheck(receipt.count == 2 && receipt[0].duplicateOf == receipt[1].id)
        pocketFixtureCheck(receipt[0].needsReview && receipt.filter(\.includedInReceipt).count == 1)
    }
    // Two genuine expenses with the same value must stay separate after review.
    _ = try db.confirmTransactionReview(id:rows[0].id)
    _ = try second.applyFamilySyncPacket(db.makeSanitizedFamilySyncPacket())
    _ = try second.applyFamilySyncPacket(fromFirst)
    var modified = independentBills[0]
    modified.merchant = "核对后修改"
    modified.updatedAt += 10
    try second.upsertRemoteRecord(modified)
    _ = try db.applyFamilySyncPacket(second.makeSanitizedFamilySyncPacket())
    let final = try db.currentReceipt([rows[0],independentBills[0]])
    pocketFixtureCheck(final.filter(\.includedInReceipt).count == 2 && final[1].merchant == modified.merchant)
    pocketFixtureStage("household")
    try await verifyHouseholdReview(account:account,time:time)
}

@MainActor
private func verifyExpenseReview(left:DatabaseManager,right:DatabaseManager,account:Account,
                                 original:TransactionRecord,first:PocketNotice,next:PocketNotice) async throws {
    pocketFixtureStage("family-expense-alerts")
    let stamp = (original.pocketCheckedAt ?? 0) / 1000
    pocketFixtureCheck(FamilyExpenseAlerts.recent(original,since:stamp,now:stamp))
    pocketFixtureCheck(!FamilyExpenseAlerts.recent(original,since:stamp+1,now:stamp+1))
    pocketFixtureCheck(FamilyExpenseAlerts.permission(.notDetermined) == .request)
    pocketFixtureCheck(FamilyExpenseAlerts.permission(.denied) == .settings)
    pocketFixtureCheck(FamilyExpenseAlerts.permission(.authorized) == .allowed)
    let local = try left.pendingExpenseAlerts()
    let remote = try right.pendingExpenseAlerts()
    pocketFixtureCheck(local == [original.id] && remote == local)
    do {
        try await FamilyExpenseAlerts.sendPending(left,known:[]) { _,_ in throw LedgerError("模拟失败") }
        preconditionFailure("Failed delivery acknowledged")
    } catch is LedgerError {}
    let retry = try left.pendingExpenseAlerts()
    pocketFixtureCheck(retry == local)
    var sent = [String]()
    try await FamilyExpenseAlerts.sendPending(left,known:[]) { id,_ in sent.append(id) }
    try await FamilyExpenseAlerts.sendPending(left,known:[]) { id,_ in sent.append(id) }
    try await FamilyExpenseAlerts.sendPending(right,known:[FamilyExpenseAlerts.prefix + original.id]) { id,_ in sent.append(id) }
    _ = try right.applyFamilySyncPacket(left.makeSanitizedFamilySyncPacket())
    let replay = try right.pendingExpenseAlerts()
    pocketFixtureCheck(replay.isEmpty && sent == local)
    var row = original
    for kind in [TransactionType.income,.refund,.transfer] {
        row.type = kind
        pocketFixtureCheck(!FamilyExpenseAlerts.qualifies(row))
    }
    let transfers = ReceiptSummary.lines([row,row],hidden:false)
    pocketFixtureCheck(transfers.count == 1 && transfers[0].hasPrefix("转账 ") && !transfers[0].contains("支出"))
    let mixed = ReceiptSummary.lines([row,original],hidden:true)
    pocketFixtureCheck(mixed.count == 2 && !mixed.joined().contains("18.00"))
    row = original
    row.ledgerId = DatabaseManager.personalLedgerID
    pocketFixtureCheck(!FamilyExpenseAlerts.qualifies(row))
    row = original
    row.id = UUID().uuidString
    pocketFixtureCheck(!FamilyExpenseAlerts.qualifies(row))
    row.fingerprint = "sms-event:" + row.id
    pocketFixtureCheck(FamilyExpenseAlerts.qualifies(row))
    row.needsReview = true
    pocketFixtureCheck(!FamilyExpenseAlerts.qualifies(row))
    row = original
    row.duplicateOf = "other"
    pocketFixtureCheck(!FamilyExpenseAlerts.qualifies(row))
    row = original
    row.isDeleted = true
    pocketFixtureCheck(!FamilyExpenseAlerts.qualifies(row))
    pocketFixtureCheck(PocketBatchChanges.removed(from:[first,next],live:[next]) == [first.id])
    pocketFixtureCheck(PocketBatchChanges.removed(from:[first],live:[first,next]) == [first.id])

    pocketFixtureStage("pocket-recheck")
    var other = account
    other.id = "ci-counter"
    other.name = "共享账户"
    try left.saveAccount(other)
    let moved = try left.recheckPocket(original,payer:left.currentMemberId,pocket:account.id,counter:other.id,category:"transport")
    pocketFixtureCheck(moved.id == original.id && moved.type == .transfer && moved.targetAccountId == other.id)
    var renamed = moved
    renamed.merchant = "小荷包转入"
    pocketFixtureCheck(renamed.pocketDirection([account]) == false)
    do {
        _ = try left.recheckPocket(original,payer:left.currentMemberId,pocket:account.id,counter:nil,category:"transport")
        preconditionFailure("Stale pocket correction")
    } catch is LedgerError {}
    let corrected = try left.recheckPocket(moved,payer:left.currentMemberId,pocket:account.id,counter:nil,category:BillCategory.livingExpense.id)
    _ = try right.applyFamilySyncPacket(left.makeSanitizedFamilySyncPacket())
    let fresh = try right.fetchTransactions(scope:.family)
    let pending = try right.pendingPocketCount()
    let repeated = try right.pendingExpenseAlerts()
    pocketFixtureCheck(fresh.count == 1 && fresh[0].id == original.id && fresh[0].type == .expense &&
        fresh[0].categoryId == corrected.categoryId && fresh[0].targetAccountId == nil &&
        fresh[0].occurredAt == original.occurredAt && pending == 0 && repeated.isEmpty)

    let deposit = PocketNotice(id:UUID().uuidString,pocket:account.name,member:"甲",cents:500,incoming:true,received:first.received)
    try left.enqueuePocketNotice(deposit)
    let incoming = try PocketBatchPurpose(transfer:true,otherID:other.id,category:"other_income")
        .write(deposit,account:account,others:[other],payer:"payer",members:["payer":"甲"])
    let deposits = try left.insertPocket([incoming],account:account)
    guard let changed = try left.updateTransactionDetails(id:deposits[0].id,merchant:"转出差旅费",note:"") else {
        preconditionFailure("Incoming transfer edit failed")
    }
    let income = try left.recheckPocket(changed,payer:left.currentMemberId,pocket:account.id,counter:nil,category:"other_income")
    pocketFixtureCheck(income.type == .income && income.accountId == account.id && income.pocketIncoming == true)
    let after = try left.pendingExpenseAlerts()
    pocketFixtureCheck(after.isEmpty)
}

@MainActor
private func verifyHouseholdReview(account:Account,time:Int64) async throws {
    func makeStore() throws -> DatabaseManager {
        let db = try DatabaseManager(testFile:FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".sqlite"))
        try db.saveAccount(account)
        return db
    }
    let left = try makeStore(), right = try makeStore()
    func push(_ offset:Int64) -> PocketNotice {
        PocketNotice(id:UUID().uuidString,pocket:account.name,member:"甲",cents:1800,incoming:false,received:time-100+offset)
    }
    let first = push(0), next = push(90)
    pocketFixtureCheck(PocketGroup.make([push(91),next,first]).count == 2)
    try left.enqueuePocketNotice(first)
    try right.enqueuePocketNotice(next)
    let stale = try right.makeSanitizedFamilySyncPacket()
    _ = try left.applyFamilySyncPacket(stale)
    let groups = PocketGroup.make(try left.pendingPocketNotices())
    pocketFixtureCheck(groups.count == 1 && groups[0].all == [first,next])
    var write = try PocketBatchPurpose(category:"transport").write(first,account:account,others:[],
        payer:"payer",members:["payer":"甲"])
    write.similar = groups[0].others
    let posted = try left.insertPocket([write],account:account)
    pocketFixtureCheck(posted.count == 1 && posted[0].pocketCheckerID != nil)
    pocketFixtureCheck(posted[0].occurredAt == first.received && posted[0].categoryId == "transport")
    _ = try right.applyFamilySyncPacket(left.makeSanitizedFamilySyncPacket())
    _ = try right.applyFamilySyncPacket(stale)
    let pending = try right.pendingPocketCount()
    let shared = try right.fetchTransactions(scope:.family)
    pocketFixtureCheck(pending == 0 && shared.map(\.id) == posted.map(\.id))

    try await verifyExpenseReview(left:left,right:right,account:account,original:posted[0],first:first,next:next)

    let db = try makeStore()
    func bill(_ fingerprint:String, _ when:Int64) -> TransactionRecord {
        TransactionRecord(id:UUID().uuidString,ledgerId:DatabaseManager.familyLedgerID,accountId:account.id,
            targetAccountId:nil,type:.expense,amountCents:1800,categoryId:"transport",merchant:"测试出行",
            note:"",occurredAt:when,paidByMemberId:"payer",paidByName:"甲",paymentLabel:account.name,
            fingerprint:fingerprint,isDeleted:false,updatedAt:time)
    }
    let midnight:Int64 = 1735660800 // 2025-01-01 00:00 at UTC+8
    let key = PaymentOrder.key("2024123111111111111100",type:.expense)
    let receipt = try db.insertScreenshot(bill(key,midnight-10)).record
    let replay = try db.insertScreenshot(bill(key,midnight+200))
    pocketFixtureCheck(replay.isDuplicate && replay.record.id == receipt.id)
    var bank = bill("sms-local:localOnly",midnight+20)
    bank.merchant = "银行快捷支付"
    let deferred = try db.insertAutomated(bank).record
    let originals = try db.reviewOriginals(db.fetchPendingReviewTransactions())
    pocketFixtureCheck(deferred.duplicateOf == receipt.id && originals[deferred.id] == receipt)
    let total = try db.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
    pocketFixtureCheck(total == account.initialBalanceCents - 1800)
    let packet = try db.makeSanitizedFamilySyncPacket()
    pocketFixtureCheck(packet.familyTransactions.first(where:{ $0.id == deferred.id })?.fingerprint == "sms-event:" + deferred.id)
    _ = try db.softDeleteTransaction(id:deferred.id,keeping:receipt,expected:deferred)
    let distinct = try db.insertScreenshot(bill(PaymentOrder.key("2024123111111111111101",type:.expense),midnight-5)).record
    pocketFixtureCheck(distinct.includedInReceipt)
    var absent = bill("capture:absent",midnight+3600)
    absent.accountId = "missing"
    let held = try db.insertScreenshot(absent).record
    let before = try db.fetchTransactions(scope:.family)
    pocketFixtureCheck(held.requiresAccount && held.needsReview && before.count == 2)
    do {
        _ = try db.confirmTransactionReview(id:held.id,source:"missing",expected:held)
        preconditionFailure("Invalid account released a bill")
    } catch is LedgerError {}
    _ = try db.confirmTransactionReview(id:held.id,source:account.id,expected:held)
    let after = try db.fetchTransactions(scope:.family)
    pocketFixtureCheck(after.count == 3 && after.allSatisfy(\.includedInReceipt))
    var legacy = bill("order:sms_4213_1800_6557",midnight+7200)
    legacy.accountId = "private"
    legacy.paymentLabel = "卡 4213"
    let wire = DatabaseManager.outbound(legacy,shared:[account.id])
    pocketFixtureCheck(wire.fingerprint == "sms-event:" + legacy.id && wire.accountId == nil && wire.paymentLabel == "个人支付")
    try db.upsertRemoteRecord(legacy)
    let cleaned = try db.transaction(id:legacy.id)
    pocketFixtureCheck(cleaned?.fingerprint == wire.fingerprint)
    let csv = """
    交易时间,交易分类,交易对方,商品说明,收/支,金额(元),收/付款方式,交易状态
    2025-02-02 10:00:00,购物,甲店,测试,支出,100.00,小荷包,已部分退款
    2025-02-02 13:00:00,退款,甲店,退款,收入,18.00,小荷包,退款成功
    2025-02-02 14:00:00,退款,甲店,退款,收入,18.00,小荷包,退款处理中
    """
    let bills = BillCSVImporter.parseRows(from:csv).rows
    pocketFixtureCheck(bills.map(\.type) == [.expense,.refund] && bills[0].amountCents - bills[1].amountCents == 8200)
    // Two stores each post while offline. On reconnect both must keep the same
    // receipt, including if the bank gets the family packet first.
    pocketFixtureStage("paired snapshots")
    let phone = try makeStore(), tablet = try makeStore()
    let slip = try phone.insertScreenshot(bill("capture:offline",midnight-20)).record
    var alert = bill("sms-local:test",midnight+20)
    alert.merchant = "银行交易"
    let debit = try tablet.insertAutomated(alert).record
    let slipPacket = try phone.makeSanitizedFamilySyncPacket()
    let debitPacket = try tablet.makeSanitizedFamilySyncPacket()
    _ = try tablet.applyFamilySyncPacket(slipPacket)
    _ = try phone.applyFamilySyncPacket(debitPacket)
    for store in [phone,tablet] {
        let pending = try store.fetchPendingReviewTransactions().first { $0.id == debit.id }
        let balance = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
        pocketFixtureCheck(pending?.duplicateOf == slip.id && balance == account.initialBalanceCents - 1800)
    }
    _ = try phone.confirmTransactionReview(id:debit.id)
    let approved = try phone.makeSanitizedFamilySyncPacket()
    let transmitted = try JSONDecoder().decode(FamilySyncPacket.self,from:JSONEncoder().encode(approved))
    _ = try tablet.applyFamilySyncPacket(transmitted)
    _ = try tablet.applyFamilySyncPacket(debitPacket)
    let restored = try makeStore()
    _ = try restored.applyFamilySyncPacket(transmitted)
    for store in [phone,tablet,restored] {
        let separate = try store.transaction(id:debit.id)
        let balance = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
        pocketFixtureCheck(separate?.separateFrom == slip.id && balance == account.initialBalanceCents - 3600)
    }
    pocketFixtureStage("three channels")
    let channels = [bill("wallet:example",midnight),alert,slip]
    var variants = [FamilySyncPacket]()
    for order in [[0,1,2],[0,2,1],[1,0,2],[1,2,0],[2,0,1],[2,1,0]] {
        let store = try makeStore()
        for i in order {
            try store.upsertRemoteRecord(DatabaseManager.outbound(channels[i],shared:[account.id]))
            let posted = try store.fetchTransactions(scope:.family)
            let value = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
            pocketFixtureCheck(posted.count == 1 && value == account.initialBalanceCents - 1800)
        }
        let pending = try store.fetchPendingReviewTransactions()
        let original = try store.fetchTransactions(scope:.family).first
        pocketFixtureCheck(pending.count == 2 && pending.allSatisfy { $0.duplicateOf == original?.id })
        pocketFixtureCheck(original?.id == slip.id)
        variants.append(try store.makeSanitizedFamilySyncPacket())
    }
    func checkStore(_ store:DatabaseManager) throws {
        let posted = try store.fetchTransactions(scope:.family)
        let held = try store.fetchPendingReviewTransactions()
        let total = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }
        let queue = ReviewQueue(held,originals:try store.reviewOriginals(held))
        pocketFixtureCheck(posted.map(\.id) == [slip.id] && total?.currentBalanceCents == account.initialBalanceCents-1800)
        pocketFixtureCheck(held.count == 2 && queue.count == 1 && queue.clusters.first?.copies.count == 2)
    }
    pocketFixtureStage("replay")
    for a in variants {
        for b in variants {
            // Let the simulator service its run loop between independent fresh installs.
            try await Task.sleep(nanoseconds:1_000_000)
            let store = try makeStore()
            for packet in [a,b,debitPacket,slipPacket,a] { _ = try store.applyFamilySyncPacket(packet) }
            try checkStore(store)
        }
    }
    // A pre-upgrade packet with no active original must heal even on a clean install.
    pocketFixtureStage("repair")
    var circular = channels.map { DatabaseManager.outbound($0,shared:[account.id]) }
    for i in circular.indices {
        circular[i].duplicateOf = i == 2 ? channels[0].id : slip.id
        circular[i].needsReview = true
        circular[i].updatedAt += 1
    }
    let oldCycle = FamilySyncPacket(senderMemberId:"test",senderName:"甲",sharedAccounts:[account],
                                    familyTransactions:circular,familyBudgetCents:0)
    let rescued = try makeStore()
    _ = try rescued.applyFamilySyncPacket(oldCycle)
    _ = try rescued.applyFamilySyncPacket(oldCycle)
    try checkStore(rescued)
    pocketFixtureStage("keep original")
    let repaired = try rescued.fetchTransactions(scope:.family)[0]
    let siblings = try rescued.fetchPendingReviewTransactions()
    var staleGroup = siblings
    staleGroup[0].amountCents += 1
    do {
        _ = try rescued.keepOriginal(repaired,copies:staleGroup,source:nil)
        preconditionFailure("Changed comparison was committed")
    } catch is LedgerError {}
    try checkStore(rescued)
    let deleted = try rescued.keepOriginal(repaired,copies:siblings,source:nil)
    let leftPending = try rescued.fetchPendingReviewTransactions()
    pocketFixtureCheck(leftPending.isEmpty && deleted.count == 2 && deleted.allSatisfy(\.isDeleted))
    pocketFixtureStage("restore")
    _ = try rescued.restoreTransactions(ids:deleted.map(\.id))
    try checkStore(rescued)
    // Restoring advances the revision. A sheet opened before the deletion
    // must not approve a stale copy, even when the visible amounts are equal.
    let prior = siblings[0]
    do {
        _ = try rescued.confirmTransactionReview(id:prior.id,expected:prior)
        preconditionFailure("Pre-undo version accepted")
    } catch is LedgerError {}
    try checkStore(rescued)
    pocketFixtureStage("reconfirm")
    guard let latest = try rescued.transaction(id:prior.id) else {
        preconditionFailure("Restored copy missing")
    }
    pocketFixtureCheck(latest.updatedAt > prior.updatedAt && latest.duplicateOf == repaired.id)
    let approvedSibling = try rescued.confirmTransactionReview(id:latest.id,expected:latest)
    _ = try rescued.applyFamilySyncPacket(oldCycle)
    let keptPair = try rescued.fetchTransactions(scope:.family)
    pocketFixtureCheck(keptPair.count == 2 && approvedSibling?.separateFrom == repaired.id)
    pocketFixtureStage("linked refund")
    let refunded = try makeStore()
    var refund = bill("refund:1",midnight+60)
    refund.type = .refund
    refund.refundOf = channels[0].id
    refund.amountCents = 200
    try refunded.upsertRemoteRecord(refund)
    _ = try refunded.applyFamilySyncPacket(oldCycle)
    let protected = try refunded.transaction(id:channels[0].id)
    pocketFixtureCheck(protected?.includedInReceipt == true)
    print("CROSS_DEVICE_REPLAY_36_AND_REPAIR_PASSED")

    pocketFixtureStage("delivery")
    let outbox = try makeStore()
    let only = push(100)
    try outbox.enqueuePocketNotice(only)
    let pendingPacket = try outbox.makeSanitizedFamilySyncPacket()
    let beforeDelivery = try outbox.pendingNASCount()
    try outbox.markDelivered(pendingPacket)
    let delivered = try outbox.pendingNASCount()
    try outbox.ignorePocketNotices([only])
    let closing = try outbox.pendingNASCount()
    try outbox.markDelivered(outbox.makeSanitizedFamilySyncPacket())
    try outbox.markDelivered(pendingPacket)
    let afterDelivery = try outbox.pendingNASCount()
    pocketFixtureCheck(beforeDelivery == 1 && delivered == 0 && closing == 1 && afterDelivery == 0)

    pocketFixtureStage("preference")
    let domain = "capture-fixture-" + UUID().uuidString
    let prefs = UserDefaults(suiteName:domain)!
    defer { prefs.removePersistentDomain(forName:domain) }
    var alternate = account
    alternate.id = "other"
    alternate.name = "备用"
    let keyName = TransactionRecord.accountPreference(ledger:account.ledgerId,source:"capture",type:.expense)
    prefs.set(alternate.id,forKey:keyName)
    func matched(_ accounts:[Account]) -> String? {
        BillResolver.screenshotAccount(type:.refund,method:"支付宝",family:true,member:false,
                                       accounts:accounts,defaults:prefs)?.id
    }
    pocketFixtureCheck(matched([alternate,account]) == alternate.id)
    alternate.isDeleted = true
    pocketFixtureCheck(matched([alternate,account]) == account.id)
    alternate.isDeleted = false
    alternate.name = account.name
    prefs.removeObject(forKey:keyName)
    pocketFixtureCheck(matched([account,alternate]) == nil)
    pocketFixtureStage("screenshot")
    try verifyScreenshotAssignment(makeStore(),account:account)
    print("POCKET_DELIVERY_AND_ACCOUNT_RULES_PASSED")
    pocketFixtureStage("ignore")
    let ignoreStore = try makeStore()
    let queued = [push(0),push(120)], arriving = push(130)
    for row in queued + [arriving] { try ignoreStore.enqueuePocketNotice(row) }
    try ignoreStore.ignorePocketNotices(queued)
    let stillPending = try ignoreStore.pendingPocketNotices()
    pocketFixtureCheck(stillPending == [arriving])
    let third = try makeStore()
    var familyMember = bill("wallet:family",midnight)
    familyMember.paidByMemberId = "another"
    _ = try third.insertAutomated(familyMember)
    _ = try third.applyFamilySyncPacket(slipPacket)
    let unrelated = try third.fetchTransactions(scope:.family)
    pocketFixtureCheck(unrelated.count == 2)

    pocketFixtureStage("unassigned original")
    let incomplete = try makeStore()
    let unassigned = try incomplete.insertScreenshot(absent).record
    let second = try incomplete.insertAutomated(bill("sms-local:paid",midnight+3610)).record
    pocketFixtureCheck(second.duplicateOf == unassigned.id && unassigned.requiresAccount)
    do {
        _ = try incomplete.completeOriginal(unassigned,discarding:second,source:"missing")
        preconditionFailure("Inactive account accepted")
    } catch is LedgerError {}
    let kept = try incomplete.completeOriginal(unassigned,discarding:second,source:account.id)
    let amount = try incomplete.fetchAccountBalanceSummaries().first { $0.id == account.id }?.currentBalanceCents
    pocketFixtureCheck(kept[0].includedInReceipt && kept[1].isDeleted && amount == account.initialBalanceCents - 1800)
    do {
        _ = try incomplete.completeOriginal(unassigned,discarding:second,source:account.id)
        preconditionFailure("Stale confirmation applied twice")
    } catch is LedgerError {}
    print("AUTOMATION_HOUSEHOLD_CHECKS_PASSED")
}
#endif

private struct PocketHelp:View {
    var body:some View {
        Group {
            Text("开启家庭同步后，家人都可以确认通知。忽略会从家庭待核对列表移除通知，已记账单不受影响。")
            Text("截图每次最多 6 张，请保留小荷包标题、交易时间和金额。支付宝账单请先解压并选择 CSV。")
            Text("只同步通知中的小荷包、成员、金额、方向和时间。截图和文件留在本机。")
            Text("各小荷包都标记为今天已核对后，今天不再提醒。")
        }.font(.subheadline).foregroundStyle(.secondary)
    }
}

struct ReminderClock:View {
    let title:String
    @Binding var time:PocketReminderTime
    var body:some View {
        DatePicker(title,selection:Binding(get:{ time.pickerDate },set:{ time = PocketReminderTime(pickerDate:$0) }),
                   displayedComponents:.hourAndMinute)
            .datePickerStyle(.compact)
            .environment(\.timeZone,PocketReminderTime.pickerZone)
    }
}

struct ReminderControls:View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @ObservedObject var reminder:PocketReminder
    let title:String
    var body:some View {
        Toggle(title,isOn:Binding(
            get:{ reminder.enabled },
            set:{ reminder.change(enabled:$0,time:reminder.time) }
        ))
        .disabled(!reminder.ready || (reminder.denied && !reminder.enabled))
        .task(id:phase) {
            if phase == .active { await reminder.refresh() }
        }
        if reminder.enabled {
            ReminderClock(title:"提醒时间",time:Binding(get:{ reminder.time },
                set:{ reminder.change(enabled:true,time:$0) }))
                .disabled(reminder.denied)
        }
        if reminder.denied, let settings = URL(string:UIApplication.openNotificationSettingsURLString) {
            Button("通知已关闭，前往设置") { openURL(settings) }
        } else if let issue = reminder.issue {
            Button(issue) { reminder.change(enabled:reminder.enabled,time:reminder.time,force:true) }
                .font(.footnote).accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct PocketEdit: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: PocketDraft
    let account: Account
    let others: [Account]
    let members: [String:String]
    let apply: (PocketDraft) -> Void
    @State private var amount = ""
    @State private var original: PocketDraft?
    private var cents: Int { MoneyFormat.parse(amount) ?? 0 }
    private var valid: Bool {
        (1..<1_000_000_000_000).contains(cents) && draft.line.date <= Date() &&
        !draft.line.merchant.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        members[draft.memberID] != nil && (draft.line.type != .transfer || others.contains { $0.id == draft.otherID })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型",selection:$draft.line.type) {
                        ForEach(TransactionType.allCases,id:\.self) { Text($0.displayName).tag($0) }
                    }.pickerStyle(.segmented)
                    .onChange(of:draft.line.type) { _, value in
                        draft.category = PocketDraft.category(value,merchant:draft.line.merchant)
                        draft.manualCategory = false
                    }
                    LabeledContent("金额（元）") {
                        TextField("金额",text:$amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("交易对方") {
                        TextField("商户或说明",text:$draft.line.merchant).multilineTextAlignment(.trailing)
                    }
                    DatePicker("交易时间",selection:$draft.line.date,in:...Date())
                        .environment(\.timeZone,PocketStatement.calendar.timeZone)
                    Picker("成员",selection:$draft.memberID) {
                        if draft.memberID.isEmpty { Text("请选择").tag("") }
                        ForEach(members.keys.sorted(),id:\.self) { id in Text(members[id] ?? "").tag(id) }
                    }
                    if !draft.line.member.isEmpty {
                        Text("原付款人 · " + draft.line.member).foregroundStyle(.secondary)
                        Toggle("在本机记住这个称呼",isOn:$draft.rememberPayer)
                    }
                    if draft.line.type == .transfer {
                        Picker(account.name,selection:$draft.line.incoming) {
                            Text("转入小荷包").tag(true)
                            Text("从小荷包转出").tag(false)
                        }
                        Picker(draft.line.incoming ? "转出账户" : "转入账户",selection:$draft.otherID) {
                            Text("请选择").tag("")
                            ForEach(others) { Text($0.name).tag($0.id) }
                        }
                        if others.isEmpty { Text("需要另一个家庭账户才能记录转账。可先跳过这笔。") }
                    } else {
                        CategoryButton(kind:draft.line.type == .income ? .income : .expense,value:draft.category) {
                            draft.category = $0
                            draft.manualCategory = true
                        }
                    }
                } footer: {
                    Text("家庭账本 · \(account.name)\n原记录 · " + draft.line.method + (draft.line.member.isEmpty ? "" : " · " + draft.line.member))
                }
                if !draft.match.clear { Text("疑似重复，请确认这是另一笔交易。").foregroundStyle(.secondary) }
                Button(draft.match.clear ? "选中这笔" : "确认是不同交易，仍选中") {
                    draft.line.cents = cents
                    draft.line.merchant = draft.line.merchant.trimmingCharacters(in:.whitespacesAndNewlines)
                    draft.useBatchMember = false
                    draft.line.inferredDay = false
                    if original?.line.date != draft.line.date { draft.line.missingClock = false }
                    draft.needsCheck = false
                    draft.picked = true
                    apply(draft)
                    dismiss()
                }.disabled(!valid)
                Button("跳过这笔") {
                    var old = original ?? draft
                    old.picked = false
                    apply(old)
                    dismiss()
                }
            }
            .onAppear {
                if original == nil { original = draft; amount = String(format:"%.2f",Double(draft.line.cents)/100) }
            }
            .navigationTitle("核对交易").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
