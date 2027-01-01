import SwiftUI
import Vision
import PhotosUI

private struct ScannedEntry: Identifiable {
    let id = UUID()
    let method: String
    let channel: String
    var merchant: String
    var amount: String
    var kind: TransactionType
    var category: String
    var date: Date
    var inferredDay:Bool
    var source: String
    var target: String
    var selected: Bool
    var verifyDate = false
    var verifyRefund = false
    var needsVerification:Bool { verifyDate || verifyRefund }
    var userSelection: Bool?
    var manualCategory = false
    var duplicate = false
    var existing: TransactionRecord?
    var sameOrder: Bool { existing != nil }
    let priorTransfer: String
    var differentAmount = false
    let orderKey: String
    let payerLabel: String
    var payerID = ""
    var rememberPayer = false
    let pocketTransfer: Bool
    let fromMethod: Bool

    mutating func choose(_ value:Bool) {
        guard !sameOrder, !needsVerification else { return }
        userSelection = value
        selected = value
    }
    var onlyTotals = false
    var waitingForAccount:Bool { kind != .transfer && source.isEmpty && !onlyTotals }

    mutating func rematch(_ accounts:[Account],family:Bool) {
        onlyTotals = false
        if kind == .transfer {
            source = fromMethod ? Self.account(method,accounts) : ""
        } else {
            source = BillResolver.screenshotAccount(type:kind,method:method,family:family,
                member:!payerLabel.isEmpty,accounts:accounts)?.id ?? ""
        }
        target = kind == .transfer && pocketTransfer ? Self.account(merchant,accounts) : ""
    }
    var expanded = false
    var cents: Int { MoneyFormat.parse(amount) ?? 0 }
    var categoryType: TransactionType { kind == .refund ? .expense : kind }
    var needsAccounts: Bool { kind == .transfer && (source.isEmpty || target.isEmpty || source == target) }

    init(_ item:CaptureParser.Payment, accounts:[Account], day:Date, family:Bool) {
        let bill = item.bill
        merchant = bill.merchant
        payerLabel = bill.payerLabel
        orderKey = bill.orderKey
        priorTransfer = bill.priorTransfer
        method = bill.paymentMethod
        channel = bill.channel.rawValue
        inferredDay = bill.created == nil && !bill.ambiguousPaymentTime
        verifyDate = bill.ambiguousPaymentTime
        verifyRefund = bill.ambiguousRefundAmount
        amount = bill.ambiguousRefundAmount ? "" : String(format:"%.2f", Double(bill.amountCents)/100)
        kind = bill.type
        category = bill.type == .expense ? BillResolver.classifyCategoryNLP(merchant:bill.merchant,note:bill.suggestedNote) : Self.suggested(bill.type,bill.merchant)
        let clock = item.clock?.split(separator:":").compactMap { Int($0) } ?? []
        date = bill.created ?? (clock.count == 2 ? Calendar.current.date(bySettingHour:clock[0],minute:clock[1],second:0,of:day) ?? day : day)
        fromMethod = bill.suggestedNote == "转入成功"
        pocketTransfer = bill.type == .transfer && fromMethod && bill.merchant.contains(Account.pocketKeyword)
        source = ""
        target = ""
        // Transfers never count as consumption and must be explicitly selected.
        selected = bill.type != .transfer && !bill.ambiguousPaymentTime && !bill.ambiguousRefundAmount
        expanded = needsVerification
        rematch(accounts,family:family)
    }

    static func account(_ method:String, _ accounts:[Account]) -> String {
        guard !method.isEmpty else { return "" }
        let exact = accounts.filter { $0.name == method }
        if exact.count == 1 { return exact[0].id }
        return BillResolver.matchAccount(paymentMethod:method,accounts:accounts)?.id ?? ""
    }

    static func suggested(_ kind:TransactionType, _ merchant:String) -> String {
        switch kind {
        case .transfer: return "transfer"
        case .income: return "other_income"
        case .refund, .expense: return BillResolver.classifyCategoryNLP(merchant:merchant,note:"")
        }
    }

    func record(family:Bool, accounts:[Account],members:[String:String]) throws -> TransactionRecord {
        let name = merchant.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !needsVerification, !name.isEmpty, cents > 0, date <= Date(), !needsAccounts,
              BillCategory.all.contains(where:{ $0.id == category && $0.type == categoryType }) else {
            throw LedgerError("请检查商户、分类、时间和账户")
        }
        let db = DatabaseManager.shared
        let payer = payerLabel.isEmpty ? db.currentMemberId : payerID
        guard !sameOrder, payerLabel.isEmpty || (family && kind == .expense && members[payer] != nil) else {
            throw LedgerError("请核对这笔家庭支出的付款人")
        }
        let now = Int64(date.timeIntervalSince1970)
        let account = accounts.first { $0.id == source }
        guard source.isEmpty || account != nil else { throw LedgerError("付款账户已变更") }
        var record = TransactionRecord(id:id.uuidString, ledgerId:family ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
            accountId:account?.id,targetAccountId:kind == .transfer ? target : nil,type:kind,amountCents:cents,
            categoryId:category,merchant:name,note:payerLabel.isEmpty ? "" : name,occurredAt:now,paidByMemberId:payer,
            paidByName:members[payer] ?? db.currentMemberName,paymentLabel:account?.name ?? (waitingForAccount ? "未关联账户" : "只记收支"),
            fingerprint:kind == .expense && !orderKey.isEmpty ? orderKey : "capture:" + id.uuidString,
            isDeleted:false,movedOutOfFamilyAt:nil,eventTag:"",partnerAckBy:"",partnerComment:"",
            needsReview:waitingForAccount,updatedAt:Int64(Date().timeIntervalSince1970))
        record.unresolvedTransfer = waitingForAccount
        return record
    }
}

#if targetEnvironment(simulator) && FAMILY_TESTFLIGHT
@MainActor
func verifyScreenshotAssignment(_ store:DatabaseManager, account:Account) throws {
    let input = CaptureParser.Payment(bill:ParsedBill(channel:.alipay,type:.expense,amountCents:1800,
        merchant:"测试打车",paymentMethod:"",confidence:1),clock:nil)
    let day = Date().addingTimeInterval(-3600)
    var waiting = ScannedEntry(input,accounts:[],day:day,family:true)
    var totals = ScannedEntry(input,accounts:[],day:day.addingTimeInterval(-3600),family:true)
    waiting.category = "transport"
    totals.category = "transport"
    totals.onlyTotals = true
    let pending = try waiting.record(family:true,accounts:[],members:[:])
    let stats = try totals.record(family:true,accounts:[],members:[:])
    pocketFixtureCheck(pending.requiresAccount && pending.needsReview && !pending.includedInReceipt)
    pocketFixtureCheck(stats.includedInReceipt && stats.accountId == nil && !stats.needsReview)
    pocketFixtureStage("save screenshot")
    _ = try store.insertReviewedCapture([pending,stats],choices:[:])
    let visible = try store.fetchTransactions(scope:.family)
    let prior = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }
    pocketFixtureCheck(visible.map(\.id) == [stats.id] && prior?.currentBalanceCents == account.initialBalanceCents)
    pocketFixtureStage("assign screenshot")
    _ = try store.confirmTransactionReview(id:pending.id,source:account.id,expected:pending)
    let count = try store.fetchTransactions(scope:.family).count
    let after = try store.fetchAccountBalanceSummaries().first { $0.id == account.id }
    pocketFixtureCheck(count == 2 && after?.currentBalanceCents == account.initialBalanceCents - 1800)
}
#endif

// Used by both screenshot entry and Pocket reconciliation. A matched order
// never goes through the new-entry flow, even if its payer needs correction.
struct OrderCorrection: View {
    @EnvironmentObject private var model: AppViewModel
    let existing: TransactionRecord
    let order: String
    let priorTransfer: String
    let label: String
    let members: [String:String]
    let proposed: String
    let purpose: String
    let category: String
    let account: Account?
    @State private var choice: String?
    @State private var confirm = false
    @State private var done = false
    @State private var issue = ""

    private var payer: String { choice ?? proposed }
    private var transfer: Bool { existing.type == .transfer }
    private var action: String { transfer ? "把原转账改为支出" : "更正付款人" }
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            if done {
                Label("原账单已更正，未新增账单",systemImage:"checkmark.circle")
            } else if !transfer && !proposed.isEmpty && existing.paidByMemberId == proposed {
                Text("已记在「\(existing.paidByName)」名下 · 已跳过")
            } else {
                Text("原单 · \(existing.type.displayName) · \(existing.paidByName)")
                Text("截图显示「\(label)」").foregroundStyle(.secondary)
                Picker("实际付款人",selection:Binding(get:{ payer },set:{ choice = $0 })) {
                    if payer.isEmpty { Text("请选择").tag("") }
                    ForEach(members.keys.sorted(),id:\.self) { id in
                        Text((members[id] ?? "") + (id == DatabaseManager.shared.currentMemberId ? "（本人）" : "")).tag(id)
                    }
                }
                if members.count == 1 && payer.isEmpty { Text("请先同步家人的首笔家庭账单。") }
                if transfer || existing.paidByMemberId != payer {
                    Button(action) { confirm = true }
                        .buttonStyle(.borderless).frame(minHeight:44)
                        .disabled(members[payer] == nil)
                        .confirmationDialog(action + "？",isPresented:$confirm,titleVisibility:.visible) {
                            Button("确认更正") {
                                do {
                                    try model.correctFamilyOrder(existing,order:order,priorTransfer:priorTransfer,
                                        payer:payer,purpose:purpose,category:category,account:account)
                                    done = true
                                } catch { issue = error.localizedDescription }
                            }
                            Button("保留原单",role:.cancel) {}
                        } message: {
                            let name = members[payer] ?? ""
                            let source = account?.name ?? "未关联账户"
                            Text(transfer ? "将移除原转账的收支影响，改为「\(name)」的「\(purpose)」支出 · \(source)。" : "将原单付款人改为「\(name)」，金额与账户保持不变。")
                        }
                }
                if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            }
        }.font(.subheadline)
    }
}

struct ScreenshotReview: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc15_mask_names") private var maskNames = false
    @State private var family: Bool
    init(family:Bool,attachment:Binding<Data?>,fill:@escaping (String,String) -> Void,saved:@escaping () -> Void) {
        _family = State(initialValue:family)
        _attachment = attachment
        self.fill = fill
        self.saved = saved
    }
    @State private var conflict: CaptureConflict?
    @State private var choices: [String:CaptureChoice] = [:]
    @State private var batch: [TransactionRecord] = []
    @State private var linkedOnly = false
    @Binding var attachment: Data?
    let fill: (String,String) -> Void
    let saved: () -> Void
    @State private var image: PhotosPickerItem?
    @State private var busy = false
    @State private var entries = [ScannedEntry]()
    @State private var payers: [String:String] = [:]
    @State private var skipped = 0
    @State private var loan: CaptureParser.Loan?
    @State private var plan = false
    @State private var terms = ""
    @State private var day = Date()
    @State private var question = ""
    @State private var answer = ""
    @State private var error = ""
    @State private var asking = false
    @State private var sendNames = false
    @State private var askLedger = false
    @State private var savedPlan = false
    @State private var written = false
    @FocusState private var focused: Bool

    private var accounts: [Account] {
        (family ? model.sharedAccounts : model.privateAccounts).map(\.account)
    }
    private var selection: [ScannedEntry] { entries.filter(\.selected) }
    private var cost: Int { selection.reduce(0) { $0 + ($1.kind == .expense ? $1.cents : 0) } }
    private var hasDraft: Bool { !entries.isEmpty || loan != nil }
    private var scopeName: String { family ? "家庭" : "我的" }
    private var invalid: Bool {
        selection.isEmpty || selection.contains {
            (!$0.payerLabel.isEmpty && (!family || payers[$0.payerID] == nil)) || $0.sameOrder || $0.needsVerification || $0.cents < 1 || $0.needsAccounts || $0.date > Date() || $0.merchant.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        }
    }
    var body: some View {
        content
            .alert("是同一笔账单吗？",isPresented:Binding(get:{ conflict != nil },set:{ if !$0 { conflict = nil } }),presenting:conflict) { match in
                Button(match.canFillAccount ? "关联并补齐付款账户" : "沿用原账单") { resolve(match,useExisting:true) }
                Button("分别记账") { resolve(match,useExisting:false) }
                Button("返回核对",role:.cancel) { choices = [:] }
            } message: { match in
                let old = match.existing
                let date = old.occurredDate.formatted(date:.abbreviated,time:.shortened)
                let priorTitle = maskNames ? BillCategory.find(old.categoryId).name : old.merchant
                let incomingTitle = maskNames ? BillCategory.find(match.incoming.categoryId).name : match.incoming.merchant
                Text("已有「\(priorTitle)」\(date) · \(MoneyFormat.display(old.amountCents,hidden:hidden))\n截图「\(incomingTitle)」· \(match.incoming.paymentLabel)\n沿用原单不会重复记账。")
            }
    }
    private var content: some View {
        List {
            if hidden {
                Text("金额已隐藏，显示金额后再识别。")
            } else {
                Section {
                    PhotosPicker(selection:$image,matching:.images) {
                        Label(hasDraft ? "换一张截图" : "从相册选取截图",systemImage:"text.viewfinder")
                            .frame(minHeight:44)
                    }
            .disabled(busy || asking)
                    if !hasDraft && !busy {
                        NavigationLink {
                            List { ScanPanel(photo:$attachment,fill:fill) }
                                .navigationTitle("小票与附件")
                        } label: {
                            Label(attachment == nil ? "拍照、扫小票或添加附件" : "查看或移除附件",systemImage:"camera")
                        }
                        Button { askLedger = true } label: { Label("问账本",systemImage:"text.bubble") }
                    }
                    if busy { ProgressView("正在本机识别…") }
                } footer: {
                    if !hasDraft && !busy { Text("支持支付消息、账单和还款计划。原图只在本机识别。") }
                }
                if model.scope == .all && !entries.isEmpty && !entries.contains(where:{ !$0.payerLabel.isEmpty }) {
                    Picker("记入账本",selection:$family) {
                        Text("我的").tag(false)
                        Text("家庭").tag(true)
                    }.pickerStyle(.segmented)
                    .onChange(of:family) { _, _ in
                        let options = accounts
                        for i in entries.indices { entries[i].rematch(options,family:family) }
                        error = ""
                        answer = "已按新账本重新匹配账户。"
                        excludeDuplicates()
                    }.disabled(asking || busy || written)
                }
                if let loan { loanCard(loan).disabled(busy) }
                if !entries.isEmpty { paymentCards.disabled(asking || busy || written) }
            }
        }
        .navigationTitle(hasDraft ? "核对截图" : "截图识别")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .listSectionSpacing(12)
        .safeAreaInset(edge:.bottom,spacing:0) {
            if !hidden && (hasDraft || !error.isEmpty) { footer }
        }
        .onDisappear { recheck?.cancel() }
        .task(id:image) { if let item = image { await read(item) } }
        .sheet(isPresented:$askLedger) { AskLedger(initial:"") }
        .sheet(isPresented:$plan,onDismiss:{
            if savedPlan { saved() }
        }) {
            if let loan {
                AddRecurringSheet(scope:family ? .family : .personal,scanned:loan,periods:terms) {
                    savedPlan = true
                }
            }
        }
        .confirmationDialog("让千问建议支出分类？",isPresented:$sendNames,titleVisibility:.visible) {
            Button("发送待分类商户和渠道") { asking = true }
        } message: {
            Text("仅发送已勾选且未手动分类的支出商户名和支付渠道，经家庭服务器处理，可能消耗百炼额度。请先核对商户名。原图、金额、卡号和对话不会发送。")
        }
        .task(id:asking) { if asking { await classify() } }
    }
    private func loanCard(_ item:CaptureParser.Loan) -> some View {
        Section {
            VStack(alignment:.leading,spacing:6) {
                Text(item.name + " · 最近应还").foregroundStyle(.secondary)
                Text(MoneyFormat.yuan(fromCents:item.cents)).font(.largeTitle.bold().monospacedDigit())
                    .foregroundStyle(LedgerPalette.pine)
            }
            LabeledContent("最近还款日",value:item.due.formatted(date:.abbreviated,time:.omitted))
            if let balance = item.principal {
                LabeledContent("未还本金",value:MoneyFormat.yuan(fromCents:balance)).foregroundStyle(.secondary)
            }
            if !terms.isEmpty { LabeledContent("剩余期数",value:terms + " 期") }
            else if let n = item.periods(monthly:item.cents) {
                LabeledContent("剩余期数",value:(item.statedPeriods == nil ? "约 " : "") + String(n) + " 期")
            }
        } footer: {
            Text("仅预填固定支出计划，不记为已还款。未还本金不计入支出。")
        }
    }
    private func applyDay(_ date:Date) {
        day = date
        let c = Calendar.current
        var changed = 0
        for i in entries.indices where entries[i].inferredDay && !entries[i].sameOrder {
            let old = entries[i].date
            let time = c.dateComponents([.hour,.minute,.second],from:old)
            if let next = c.date(bySettingHour:time.hour ?? 0,minute:time.minute ?? 0,second:time.second ?? 0,of:date) {
                entries[i].date = next
                changed += 1
            }
        }
        answer = changed == 0 ? "日期已确定，可展开单笔修改。" : "已为 \(changed) 笔未标日期的交易补上日期。"
        excludeDuplicates()
        error = ""
    }

    @ViewBuilder private var paymentCards: some View {
        if entries.contains(where:{ $0.inferredDay && !$0.sameOrder }) {
            Section {
                DatePicker("未标日期的交易按",selection:Binding(get:{ day },set:applyDay),
                           in:...Date(),displayedComponents:.date)
            }
        }
        Section {
            ForEach($entries) { $row in
                let index = (entries.firstIndex { $0.id == row.id } ?? 0) + 1
                entryCard($row,index:index)
            }
        } header: {
            Text("识别到 \(entries.count) 笔 · 选中支出 " + MoneyFormat.yuan(fromCents:cost))
        } footer: {
            if skipped > 0 { Text("跳过 \(skipped) 条失败或信息不完整的消息。") }
            if entries.contains(where:{$0.kind == .transfer}) { Text("转账默认不选，选中后需核对转出和转入账户。") }
            if selection.contains(where:\.waitingForAccount) {
                Text("缺少账户的交易会放入「待核对」，暂不计入收支和余额。")
            }
        }
        if RemoteAIClassifier.isEnabled && selection.contains(where:{$0.kind == .expense && !$0.manualCategory}) {
            Button { sendNames = true } label: {
                Label(asking ? "正在分类…" : "请千问建议分类",systemImage:"sparkles")
            }
        }
    }
    private func entryCard(_ binding:Binding<ScannedEntry>,index:Int) -> some View {
        let row = binding.wrappedValue
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Button {
                    if row.needsVerification { binding.wrappedValue.expanded = true; return }
                    binding.wrappedValue.choose(!row.selected)
                    if binding.wrappedValue.selected && row.needsAccounts { binding.wrappedValue.expanded = true }
                } label: {
                    Image(systemName:row.selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(row.selected ? LedgerPalette.pine : Color.secondary)
                        .frame(width:40,height:44)
                }.buttonStyle(.plain).accessibilityLabel(row.needsVerification ? "核对第 \(index) 笔" : row.selected ? "取消选择第 \(index) 笔" : "选择第 \(index) 笔")
                Button { binding.wrappedValue.expanded.toggle() } label: {
                    VStack(alignment:.leading,spacing:5) {
                        HStack(alignment:.firstTextBaseline) {
                            Text("\(index). " + (maskNames ? row.kind.displayName : row.merchant)).lineLimit(2)
                            Spacer(minLength:4)
                            Text(row.verifyRefund && row.cents == 0 ? "金额待核" : MoneyFormat.yuan(fromCents:row.cents)).monospacedDigit().fontWeight(.semibold)
                                .fixedSize(horizontal:true,vertical:false)
                        }
                        let label = row.kind == .expense ? BillCategory.find(row.category).name : row.kind.displayName
                        let account = accounts.first(where:{$0.id == row.source})?.name ?? (row.onlyTotals ? "只记收支" : "待选账户")
                        Text(row.date.formatted(date:row.inferredDay ? .omitted : .abbreviated,time:.shortened) + " · " + label + " · " + account)
                            .font(.footnote).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("展开修改这笔账单")
            }
            .disabled(row.sameOrder)
            if let existing = row.existing {
                if row.differentAmount {
                    Text("订单号相同但金额不同 · 请核对原账单").font(.footnote).foregroundStyle(.secondary)
                } else if !row.payerLabel.isEmpty && existing.duplicateOf == nil {
                    OrderCorrection(existing:existing,order:row.orderKey,priorTransfer:row.priorTransfer,
                        label:row.payerLabel,members:payers,proposed:row.payerID,purpose:row.merchant,
                        category:row.category,account:accounts.first { $0.id == row.source })
                } else {
                    Text("家庭账本已有此订单 · 已跳过").font(.footnote).foregroundStyle(.secondary)
                }
            } else if row.duplicate {
                Text(row.selected ? "疑似重复，保存前将再次核对" : "疑似重复 · 已跳过").font(.footnote).foregroundStyle(.secondary)
            }
            if row.needsVerification && !row.sameOrder {
                Text(row.verifyRefund ? (row.verifyDate ? "请核对退款到账金额和日期" : "请输入实际到账的退款金额") : "交易日期不清晰，请确认日期和时间")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if row.selected && row.date > Date() { Text("时间晚于现在，请调整日期或时间。").font(.footnote).foregroundStyle(.orange) }
            if !row.payerLabel.isEmpty && !row.sameOrder {
                payerPicker(binding)
            }
            if row.expanded && !row.sameOrder {
                Divider()
                TextField("商户",text:binding.merchant)
                LabeledContent(row.verifyRefund ? "实际退款" : "金额") { TextField("0.00",text:binding.amount).multilineTextAlignment(.trailing).keyboardType(.decimalPad) }
                DatePicker("时间",selection:Binding(get:{ binding.wrappedValue.date },set:{ value in
                    binding.wrappedValue.date = value
                    binding.wrappedValue.inferredDay = false
                }),displayedComponents:[.date,.hourAndMinute])
                    .onChange(of:row.date) { _,_ in excludeDuplicates() }
                    .onChange(of:row.amount) { _,_ in queueCheck() }
                    .onChange(of:row.merchant) { _,_ in queueCheck() }
                if row.needsVerification {
                    Button("确认金额和时间") {
                        binding.wrappedValue.inferredDay = false
                        binding.wrappedValue.verifyDate = false
                        binding.wrappedValue.verifyRefund = false
                        excludeDuplicates()
                    }.buttonStyle(.borderless).disabled(row.cents < 1 || row.date > Date())
                }
                if row.payerLabel.isEmpty {
                    Picker("类型",selection:binding.kind) {
                        ForEach(TransactionType.allCases,id:\.self) { Text($0.displayName).tag($0) }
                    }.pickerStyle(.segmented).onChange(of:row.kind) { _, kind in
                        binding.wrappedValue.category = ScannedEntry.suggested(kind,row.merchant)
                        binding.wrappedValue.manualCategory = false
                        binding.wrappedValue.rematch(accounts,family:family)
                        if kind == .transfer { binding.wrappedValue.choose(false) }
                        excludeDuplicates()
                    }
                }
                if row.kind != .transfer {
                    CategoryButton(kind:row.categoryType,value:row.category) {
                        binding.wrappedValue.category = $0
                        binding.wrappedValue.manualCategory = true
                    }
                }
                if !row.method.isEmpty && row.payerLabel.isEmpty { Text("图中付款方式 · " + row.method).font(.footnote).foregroundStyle(.secondary) }
                if row.kind == .transfer {
                    accountPicker("转出",binding.source)
                } else {
                    Picker("入账账户",selection:Binding<String>(
                        get:{ row.onlyTotals ? "totals-only" : row.source },
                        set:{ id in
                            binding.wrappedValue.onlyTotals = id == "totals-only"
                            binding.wrappedValue.source = id == "totals-only" ? "" : id
                        })) {
                        Text("稍后核对").tag("")
                        ForEach(accounts) { account in Text(account.name).tag(account.id) }
                        Text("只记收支，不改余额").tag("totals-only")
                    }
                }
                if row.kind == .transfer {
                    accountPicker("转入",binding.target)
                    if row.needsAccounts { Text("请选择两个不同账户。").font(.footnote).foregroundStyle(.orange) }
                }
            }
        }.padding(.vertical,4)
    }
    private func payerPicker(_ binding:Binding<ScannedEntry>) -> some View {
        let row = binding.wrappedValue
        let me = DatabaseManager.shared.currentMemberId
        return VStack(alignment:.leading,spacing:4) {
            Picker("付款人",selection:binding.payerID) {
                if row.payerID.isEmpty { Text("请选择").tag("") }
                ForEach(payers.keys.sorted(),id:\.self) { id in
                    let name = payers[id] ?? ""
                    Text(id == me ? name + "（本人）" : (name == "我" ? "家人" : name)).tag(id)
                }
            }.onChange(of:row.payerID) { _,_ in excludeDuplicates() }
            if row.payerID.isEmpty || row.expanded || row.rememberPayer {
                Text("截图显示「\(row.payerLabel)」").font(.footnote).foregroundStyle(.secondary)
                if !row.payerID.isEmpty {
                    Toggle("在本机记住这个称呼",isOn:binding.rememberPayer)
                }
                if payers.count == 1 { Text("家人同步首笔家庭账单后，即可选择对方。").font(.footnote) }
            }
            if row.orderKey.isEmpty { Text("未读清订单号，请先核对是否已记。").font(.footnote) }
        }
    }

    private func accountPicker(_ title:String,_ value:Binding<String>) -> some View {
        LabeledContent(title) {
            Picker(title,selection:value) {
                Text("未关联").tag("")
                ForEach(accounts) { account in Text(account.name).tag(account.id) }
            }.labelsHidden().pickerStyle(.menu)
        }
    }
    private var confirmationLabel:String {
        if loan != nil { return "核对\(scopeName)还款计划" }
        let pending = selection.filter(\.waitingForAccount).count
        if pending == 0 { return "记入\(scopeName)账本 · \(selection.count) 笔" }
        if pending == selection.count { return "放入待核对 · \(pending) 笔" }
        return "记入 \(selection.count-pending) 笔 · 待核对 \(pending) 笔"
    }

    private var footer: some View {
        VStack(alignment:.leading,spacing:8) {
            if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
            if !entries.isEmpty && entries.allSatisfy(\.sameOrder) {
                Button("完成") { saved() }.buttonStyle(.borderedProminent)
            } else if linkedOnly {
                Button("已沿用已有账单 · 完成") { saved() }.buttonStyle(.borderedProminent)
            } else if hasDraft && !busy {
                if !answer.isEmpty { Text(answer).font(.footnote).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently) }
                HStack {
                    TextField(loan == nil ? "如，第二笔改成医疗" : "问还款计划或修改期数",text:$question)
                        .focused($focused).submitLabel(.send).onSubmit { respond() }
                    Button { respond() } label: {
                        Image(systemName:"arrow.up.circle.fill").font(.title2).frame(width:44,height:44)
                    }.accessibilityLabel("发送给本机助手").disabled(question.isEmpty || asking)
                }.padding(.leading,14).background(LedgerPalette.panel,in:Capsule())
                if !focused {
                    if family { Text("将与家人共享，原图不共享。").font(.footnote).foregroundStyle(.secondary) }
                    Button {
                        if loan != nil { plan = true } else { commit() }
                    } label: {
                        Text(confirmationLabel)
                            .frame(maxWidth:.infinity,minHeight:38)
                    }.buttonStyle(.borderedProminent).disabled(written || asking || (loan == nil && invalid))
                }
            }
        }.padding(.horizontal).padding(.vertical,8).background(.regularMaterial)
    }

    private func read(_ item: PhotosPickerItem) async {
        busy = true
        error = ""
        focused = false
        defer { if !Task.isCancelled { busy = false; image = nil } }
        do {
            guard let raw = try await item.loadTransferable(type:Data.self) else { throw LedgerError("未能读取图片，请重新选择。") }
            let result = try await Task.detached(priority:.userInitiated) {
                let bytes = try LocalMedia.shrink(raw,size:3200)
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["zh-Hans","en-US"]
                request.recognitionLevel = .accurate
                try VNImageRequestHandler(data:bytes,options:[:]).perform([request])
                let lines = (request.results ?? []).compactMap { observation -> OCRLine? in
                    guard let top = observation.topCandidates(1).first else { return nil }
                    return OCRLine(text:top.string,box:observation.boundingBox)
                }
                return CaptureParser.parse(lines)
            }.value
            guard !Task.isCancelled && !hidden else { return }
            switch result {
            case .loan(let info):
                clearReview()
                loan = info
            case .payments(let items,let missing):
                clearReview()
                let hasPayer = items.contains { !$0.bill.payerLabel.isEmpty }
                if hasPayer {
                    guard model.scope != .personal && !UserDefaults.standard.bool(forKey:"fc15_localOnly") else {
                        error = "请切换到家庭账本再识别成员支出。"
                        return
                    }
                    family = true
                    payers = try DatabaseManager.shared.receiptMembers()
                }
                let date = Date()
                day = date
                skipped = missing
                entries = items.map { item in
                    var row = ScannedEntry(item,accounts:accounts,day:date,family:family)
                    if maskNames { row.expanded = false }
                    if !row.payerLabel.isEmpty {
                        row.payerID = DatabaseManager.shared.receiptPayer(row.payerLabel,members:payers) ?? ""
                        row.expanded = !maskNames && (row.payerID.isEmpty || row.needsVerification)
                    }
                    return row
                }
                excludeDuplicates()
            case .unreadable: error = "没有识别到完整交易或还款计划。请换一张清晰截图，或使用小票和手动记账。"
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func clearReview() {
        entries = []; payers = [:]; loan = nil; terms = ""; question = ""; answer = ""; skipped = 0
        choices = [:]; batch = []; linkedOnly = false; written = false
    }
    @State private var recheck: Task<Void,Never>?
    private func queueCheck() {
        recheck?.cancel()
        recheck = Task { @MainActor in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            excludeDuplicates()
        }
    }
    private func excludeDuplicates() {
        let calendar = Calendar.current
        let db = DatabaseManager.shared
        let member = db.currentMemberId
        var byDay = [Date:[TransactionRecord]]()
        let scope: ViewScope = family ? .family : .personal
        for i in entries.indices {
            let row = entries[i]
            if family && row.kind == .expense && !row.orderKey.isEmpty,
               let existing = try? db.familyOrder(order:row.orderKey,priorTransfer:row.priorTransfer) {
                entries[i].existing = existing
                entries[i].differentAmount = existing.amountCents != row.cents
                entries[i].selected = false
                continue
            }
            entries[i].existing = nil
            let anchor = calendar.startOfDay(for:row.date)
            if byDay[anchor] == nil, let end = calendar.date(byAdding:.day,value:1,to:anchor) {
                let range = DateInterval(start:anchor.addingTimeInterval(-600),end:end.addingTimeInterval(600))
                byDay[anchor] = try? db.fetchTransactions(scope:scope,interval:range)
            }
            guard let existing = byDay[anchor] else { continue }
            let duplicate = existing.contains { tx in
                guard tx.paidByMemberId == (row.payerID.isEmpty ? member : row.payerID), tx.type == row.kind, tx.amountCents == row.cents else { return false }
                if !row.orderKey.isEmpty && !tx.isBankNotice && tx.fingerprint.hasPrefix("order:") && tx.fingerprint != row.orderKey { return false }
                let seconds = abs(tx.occurredDate.timeIntervalSince(row.date))
                if row.kind != .transfer && (tx.isBankNotice || tx.fingerprint.hasPrefix("wallet:")) {
                    return seconds <= 90 || (seconds <= 600 && BillResolver.normalizeMerchantKey(tx.merchant) == BillResolver.normalizeMerchantKey(row.merchant))
                }
                return seconds <= 60 && BillResolver.normalizeMerchantKey(tx.merchant) == BillResolver.normalizeMerchantKey(row.merchant)
            }
            entries[i].duplicate = duplicate
            entries[i].selected = !row.needsVerification && (row.userSelection ?? (!duplicate && row.kind != .transfer))
        }
    }
    private func commit() {
        guard !written && !invalid && !hidden && !asking && !busy else { return }
        do {
            let options = accounts
            batch = try selection.map { try $0.record(family:family,accounts:options,members:payers) }
            choices = [:]
            saveBatch()
        } catch { self.error = error.localizedDescription }
    }
    private func resolve(_ match:CaptureConflict,useExisting:Bool) {
        choices[match.incoming.id] = CaptureChoice(existing:match.existing,useExisting:useExisting)
        Task { @MainActor in
            await Task.yield()
            saveBatch()
        }
    }
    private func saveBatch() {
        guard !written && !hidden && !batch.isEmpty else { return }
        do {
            let legacy = selection.reduce(into:[String:String]()) { map,row in
                if !row.priorTransfer.isEmpty { map[row.orderKey] = row.priorTransfer }
            }
            let count = try model.recordScreenshot(batch, choices:choices, legacy:legacy)
            if count > 0 && family {
                for row in selection where row.rememberPayer && !row.payerLabel.isEmpty {
                    DatabaseManager.shared.rememberReceiptPayer(row.payerID,label:row.payerLabel)
                }
            }
            written = true
            error = ""
            if count == 0 { linkedOnly = true }
            else { saved() }
        } catch let match as CaptureConflict {
            conflict = match
        } catch { self.error = error.localizedDescription }
    }

    private func classify() async {
        defer { asking = false }
        var changed = 0
        for i in entries.indices {
            guard !Task.isCancelled, !hidden else { return }
            let row = entries[i]
            guard row.selected, row.kind == .expense, !row.manualCategory else { continue }
            let safe = row.merchant.filter { $0.isLetter }
            guard safe.count >= 2 else { continue }
            let suggested = await RemoteAIClassifier.shared.classifyMerchant(merchant:String(safe),channel:row.channel)
            guard !Task.isCancelled else { return }
            if let id = suggested.category, BillCategory.all.contains(where:{ $0.id == id && $0.type == .expense }) {
                entries[i].category = id
                changed += 1
            }
        }
        answer = changed > 0 ? "已为 \(changed) 笔建议分类，仍可点开修改。" : "未获得新分类，保留本机结果。"
    }

    private func respond() {
        let text = question.filter { !$0.isWhitespace }
        guard !text.isEmpty && !asking else { return }
        focused = false
        error = ""
        question = ""
        if let loan {
            if let phrase = CaptureParser.find(#"^(?:还剩|剩余|剩|共|分)?[0-9]{1,3}期$"#,in:text),
               let count = Int(phrase.filter { $0.isNumber }), (1...600).contains(count) {
                terms = String(count)
                answer = "已填 \(count) 期，包含首期。请核对月供与还款日。"
            } else if text.contains("多少期") || text.contains("几期") || text.contains("期数") {
                if let n = Int(terms) ?? loan.periods(monthly:loan.cents) {
                    answer = (terms.isEmpty && loan.statedPeriods == nil ? "按未还本金和月供估算约 " : "还剩 ") + String(n) + " 期，包含首期。"
                } else { answer = "没有识别到剩余期数或未还本金，可以只安排本期。" }
            } else if text.contains("本金"), let balance = loan.principal {
                answer = "未还本金为 " + MoneyFormat.yuan(fromCents:balance) + "，月供含利息时估算可能有偏差。"
            } else {
                answer = "最近应还 " + MoneyFormat.yuan(fromCents:loan.cents) + "。点下方核对计划。"
            }
            return
        }
        if ["昨天","都是昨天","全部改成昨天","今天","都是今天","全部改成今天"].contains(text) {
            applyDay(Calendar.current.date(byAdding:.day,value:text.contains("昨天") ? -1 : 0,to:Date()) ?? Date())
            return
        }
        let askingAmount = ["多少","几元","金额","多钱"].contains { text.contains($0) }
        let asksTotal = ["合计","一共","总共"].contains { text.contains($0) }
        let numerals = ["一","二","三","四","五","六","七","八","九","十"]
        var index:Int?
        var command = text
        if let prefix = CaptureParser.find(#"^第?(?:[0-9]{1,3}|[一二三四五六七八九十])笔"#,in:text) {
            let number = prefix.replacingOccurrences(of:"第",with:"").dropLast()
            index = Int(number).map { $0 - 1 } ?? numerals.firstIndex(of:String(number))
            command = String(text.dropFirst(prefix.count))
        } else if let marker = text.range(of:"那笔") {
            let name = String(text[..<marker.lowerBound])
            let matches = entries.indices.filter { entries[$0].merchant.contains(name) }
            if !name.isEmpty && matches.count == 1 { index = matches[0] }
            command = String(text[marker.upperBound...])
        } else if askingAmount && !asksTotal {
            let names = entries.indices.filter { !entries[$0].merchant.isEmpty && text.contains(entries[$0].merchant) }
            if names.count > 1 { answer = "找到多笔同名账单，请告诉我第几笔。"; return }
            index = names.first
        } else if entries.count == 1 && !askingAmount && !asksTotal { index = 0 }
        if askingAmount || asksTotal {
            if let index, entries.indices.contains(index) {
                let row = entries[index]
                let title = maskNames ? row.kind.displayName : row.merchant
                let amount = row.verifyRefund ? "退款金额待确认" : MoneyFormat.yuan(fromCents:row.cents)
                answer = "第\(index+1)笔 · " + title + " " + amount + (row.selected ? "，已勾选。" : "，未勾选。")
            } else if !asksTotal && (text.contains("笔") || text.contains("第")) {
                answer = "想查第几笔？请按截图顺序告诉我。"
            } else {
                answer = "已选支出合计 " + MoneyFormat.yuan(fromCents:cost) + "，不含转账、退款和收入。"
            }
            return
        }
        guard let index, entries.indices.contains(index) else {
            answer = "请指定第几笔，例如“第二笔改成医疗”或“第三笔不记”。"
            return
        }
        if ["不记","跳过","去掉","不要"].contains(command) {
            entries[index].choose(false)
            answer = "已取消选择第 \(index+1) 笔。"
            return
        }
        let term = command.replacingOccurrences(of:#"^(改成|改为|是|算作|记为|归到)"#,with:"",options:.regularExpression)
        let available = BillCategory.all.filter { $0.type == entries[index].categoryType }
        let aliases = ["医疗":"medical","交通":"transport","购物":"shopping","买菜":"groceries","吃饭":"dining"]
        if let category = available.first(where:{ $0.name == term || $0.id == aliases[term] }) {
            entries[index].category = category.id
            entries[index].manualCategory = true
            answer = "第 \(index+1) 笔已改为" + category.name + "。"
        } else if let amount = CaptureParser.find(#"^[0-9]{1,10}(?:\.[0-9]{1,2})?元$"#,in:term),
                  let cents = MoneyFormat.parse(String(amount.dropLast())), cents > 0 {
            entries[index].amount = String(format:"%.2f",Double(cents)/100)
            excludeDuplicates()
            answer = "第 \(index+1) 笔金额已改为 " + MoneyFormat.yuan(fromCents:cents) + "。"
        } else {
            answer = "未改动账单。可说“第一笔改成餐饮”“第二笔改成20元”，或点开手动调整。"
        }
    }
}
