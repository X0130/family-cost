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
    var source: String
    var target: String
    var selected: Bool
    var expanded = false
    var cents: Int { MoneyFormat.parse(amount) ?? 0 }
    var categoryType: TransactionType { kind == .refund ? .expense : kind }
    var needsAccounts: Bool { kind == .transfer && (source.isEmpty || target.isEmpty || source == target) }

    init(_ item:CaptureParser.Payment, accounts:[Account], day:Date) {
        let bill = item.bill
        merchant = bill.merchant
        method = bill.paymentMethod
        channel = bill.channel.rawValue
        amount = String(format:"%.2f", Double(bill.amountCents)/100)
        kind = bill.type
        category = Self.suggested(bill.type, bill.merchant)
        let clock = item.clock?.split(separator:":").compactMap { Int($0) } ?? []
        date = clock.count == 2 ? Calendar.current.date(bySettingHour:clock[0],minute:clock[1],second:0,of:day) ?? day : day
        source = Self.account(bill.paymentMethod, accounts)
        target = bill.type == .transfer && bill.suggestedNote == "转入成功" && bill.merchant.contains(Account.pocketKeyword) ?
            Self.account(bill.merchant,accounts) : ""
        if bill.type == .transfer && bill.suggestedNote != "转入成功" { source = "" }
        // Transfers never count as consumption and must be explicitly selected.
        selected = bill.type != .transfer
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

    func record(family:Bool, accounts:[Account]) throws -> TransactionRecord {
        let name = merchant.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, cents > 0, date <= Date(), !needsAccounts,
              BillCategory.all.contains(where:{ $0.id == category && $0.type == categoryType }) else {
            throw LedgerError("请检查商户、分类、时间和账户")
        }
        let db = DatabaseManager.shared
        let now = Int64(date.timeIntervalSince1970)
        let account = accounts.first { $0.id == source }
        guard source.isEmpty || account != nil else { throw LedgerError("付款账户已变更") }
        return TransactionRecord(id:id.uuidString, ledgerId:family ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
            accountId:account?.id,targetAccountId:kind == .transfer ? target : nil,type:kind,amountCents:cents,
            categoryId:category,merchant:name,note:"",occurredAt:now,paidByMemberId:db.currentMemberId,
            paidByName:db.currentMemberName,paymentLabel:account?.name ?? "截图记账",
            fingerprint:"\(now/60)_\(cents)_\(BillResolver.normalizeMerchantKey(name))",
            isDeleted:false,movedOutOfFamilyAt:nil,eventTag:"",partnerAckBy:"",partnerComment:"",
            needsReview:false,updatedAt:Int64(Date().timeIntervalSince1970))
    }
}

struct ScreenshotReview: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_hide_amounts") private var hidden = false
    let family: Bool
    @Binding var attachment: Data?
    let fill: (String,String) -> Void
    let saved: () -> Void
    @State private var image: PhotosPickerItem?
    @State private var busy = false
    @State private var entries = [ScannedEntry]()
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
            $0.cents < 1 || $0.needsAccounts || $0.date > Date() || $0.merchant.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        }
    }
    var body: some View {
        List {
            if hidden {
                Text("金额已隐藏，显示金额后再识别。")
            } else {
                Section {
                    PhotosPicker(selection:$image,matching:.images) {
                        Label(hasDraft ? "换一张截图" : "从相册选取截图",systemImage:"text.viewfinder")
                            .frame(minHeight:44)
                    }.disabled(busy || asking)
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
                if let loan { loanCard(loan) }
                if !entries.isEmpty { paymentCards.disabled(asking) }
            }
        }
        .navigationTitle(hasDraft ? "核对截图" : "截图识别")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .listSectionSpacing(12)
        .safeAreaInset(edge:.bottom,spacing:0) {
            if !hidden && (hasDraft || !error.isEmpty) { footer }
        }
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
            Button("发送已选商户和渠道") { asking = true }
        } message: {
            Text("仅发送已勾选支出的商户名和支付渠道，经家庭服务器处理，可能消耗百炼额度。请先核对商户名。原图、金额、卡号和对话不会发送。")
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
        } footer: {
            Text("仅预填固定支出计划，不记为已还款。未还本金不计入支出。")
        }
    }
    @ViewBuilder private var paymentCards: some View {
        Section {
            DatePicker("账单日期",selection:$day,in:...Date(),displayedComponents:.date)
                .onChange(of:day) { _, date in
                    for i in entries.indices {
                        let c = Calendar.current
                        let old = entries[i].date
                        entries[i].date = c.date(bySettingHour:c.component(.hour,from:old),minute:c.component(.minute,from:old),second:0,of:date) ?? old
                    }
                    answer = "已更新所有交易日期。"
                    excludeDuplicates()
                    error = ""
                }
        } footer: {
            Text("日期默认今天，缺少时间时按当前时间预填。点开每笔可修改。")
            if skipped > 0 { Text("跳过 \(skipped) 条失败或信息不完整的消息。") }
        }
        Section {
            ForEach($entries) { $row in
                let index = (entries.firstIndex { $0.id == row.id } ?? 0) + 1
                entryCard($row,index:index)
            }
        } header: {
            Text("识别到 \(entries.count) 笔 · 选中支出 " + MoneyFormat.yuan(fromCents:cost))
        } footer: {
            if entries.contains(where:{$0.kind == .transfer}) { Text("转账默认不选，选中后需核对转出和转入账户。") }
            if selection.contains(where:{ $0.source.isEmpty && $0.kind != .transfer }) {
                Text("未关联账户的账单只计收支，不调整账户余额。")
            }
        }
        if RemoteAIClassifier.isEnabled && selection.contains(where:{$0.kind == .expense}) {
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
                    binding.wrappedValue.selected.toggle()
                    if binding.wrappedValue.selected && row.needsAccounts { binding.wrappedValue.expanded = true }
                } label: {
                    Image(systemName:row.selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(row.selected ? LedgerPalette.pine : Color.secondary)
                        .frame(width:40,height:44)
                }.buttonStyle(.plain).accessibilityLabel(row.selected ? "取消选择第 \(index) 笔" : "选择第 \(index) 笔")
                Button { binding.wrappedValue.expanded.toggle() } label: {
                    VStack(alignment:.leading,spacing:5) {
                        HStack(alignment:.firstTextBaseline) {
                            Text("\(index). " + row.merchant).lineLimit(2)
                            Spacer(minLength:4)
                            Text(MoneyFormat.yuan(fromCents:row.cents)).monospacedDigit().fontWeight(.semibold)
                                .fixedSize(horizontal:true,vertical:false)
                        }
                        let label = row.kind == .expense ? BillCategory.find(row.category).name : row.kind.displayName
                        let account = accounts.first(where:{$0.id == row.source})?.name ?? (row.method.isEmpty ? "未关联" : row.method + "（未关联）")
                        Text(row.date.formatted(date:.omitted,time:.shortened) + " · " + label + " · " + account)
                            .font(.footnote).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("展开修改这笔账单")
            }
            if row.selected && row.date > Date() { Text("时间晚于现在，请调整日期或时间。").font(.footnote).foregroundStyle(.orange) }
            if row.expanded {
                Divider()
                TextField("商户",text:binding.merchant)
                LabeledContent("金额") { TextField("0.00",text:binding.amount).multilineTextAlignment(.trailing).keyboardType(.decimalPad) }
                DatePicker("时间",selection:binding.date,displayedComponents:.hourAndMinute)
                Picker("类型",selection:binding.kind) {
                    ForEach(TransactionType.allCases,id:\.self) { Text($0.displayName).tag($0) }
                }.pickerStyle(.segmented).onChange(of:row.kind) { _, kind in
                    binding.wrappedValue.category = ScannedEntry.suggested(kind,row.merchant)
                    binding.wrappedValue.target = ""
                }
                if row.kind != .transfer {
                    CategoryButton(kind:row.categoryType,value:row.category) { binding.wrappedValue.category = $0 }
                }
                if !row.method.isEmpty { Text("图中付款方式 · " + row.method).font(.footnote).foregroundStyle(.secondary) }
                accountPicker(row.kind == .transfer ? "转出" : "账户",binding.source)
                if row.kind == .transfer {
                    accountPicker("转入",binding.target)
                    if row.needsAccounts { Text("请选择两个不同账户。").font(.footnote).foregroundStyle(.orange) }
                }
            }
        }.padding(.vertical,4)
    }
    private func accountPicker(_ title:String,_ value:Binding<String>) -> some View {
        LabeledContent(title) {
            Picker(title,selection:value) {
                Text("未关联").tag("")
                ForEach(accounts) { account in Text(account.name).tag(account.id) }
            }.labelsHidden().pickerStyle(.menu)
        }
    }
    private var footer: some View {
        VStack(alignment:.leading,spacing:8) {
            if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
            if hasDraft {
                if !answer.isEmpty { Text(answer).font(.footnote).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently) }
                HStack {
                    TextField(loan == nil ? "如，第二笔改成医疗" : "如，还剩 24 期",text:$question)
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
                        Text(loan == nil ? "记入\(scopeName)账本 · \(selection.count) 笔" : "核对\(scopeName)还款计划")
                            .frame(maxWidth:.infinity,minHeight:38)
                    }.buttonStyle(.borderedProminent).disabled(written || asking || (loan == nil && invalid))
                }
            }
        }.padding(.horizontal).padding(.vertical,8).background(.regularMaterial)
    }

    private func read(_ item: PhotosPickerItem) async {
        busy = true
        entries = []; loan = nil; terms = ""; error = ""; answer = ""; question = ""; skipped = 0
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
            case .loan(let info): loan = info
            case .payments(let items,let missing):
                day = Date()
                skipped = missing
                entries = items.map { ScannedEntry($0,accounts:accounts,day:day) }
                excludeDuplicates()
            case .unreadable: error = "没有识别到完整交易或还款计划。请换一张清晰截图，或使用小票和手动记账。"
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func excludeDuplicates() {
        guard let interval = Calendar.current.dateInterval(of:.day,for:day),
              let existing = try? DatabaseManager.shared.fetchTransactions(scope:family ? .family : .personal,interval:interval) else { return }
        var count = 0
        for i in entries.indices {
            let row = entries[i]
            if existing.contains(where:{ tx in
                tx.paidByMemberId == DatabaseManager.shared.currentMemberId && tx.type == row.kind &&
                tx.amountCents == row.cents && abs(tx.occurredDate.timeIntervalSince(row.date)) <= 60 &&
                BillResolver.normalizeMerchantKey(tx.merchant) == BillResolver.normalizeMerchantKey(row.merchant)
            }) {
                entries[i].selected = false
                count += 1
            }
        }
        if count > 0 { answer = "有 \(count) 笔可能已入账，已取消勾选。" }
    }
    private func commit() {
        guard !written && !invalid && !hidden && !asking else { return }
        do {
            let bills = try selection.map { try $0.record(family:family,accounts:accounts) }
            try model.recordScreenshot(bills)
            written = true
            saved()
        } catch { self.error = error.localizedDescription }
    }

    private func classify() async {
        defer { asking = false }
        var changed = 0
        for i in entries.indices {
            guard !Task.isCancelled, !hidden else { return }
            let row = entries[i]
            guard row.selected, row.kind == .expense else { continue }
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
            } else if text.contains("本金"), let balance = loan.principal {
                answer = "未还本金为 " + MoneyFormat.yuan(fromCents:balance) + "，不会按本金推算期数。"
            } else {
                answer = "最近应还 " + MoneyFormat.yuan(fromCents:loan.cents) + "。可输入“还剩24期”，或点下方核对计划。"
            }
            return
        }
        if ["昨天","都是昨天","全部改成昨天","今天","都是今天","全部改成今天"].contains(text) {
            day = Calendar.current.date(byAdding:.day,value:text.contains("昨天") ? -1 : 0,to:Date()) ?? Date()
            return
        }
        if text.contains("多少") || text.contains("合计") || text.contains("一共") {
            answer = "已选支出合计 " + MoneyFormat.yuan(fromCents:cost) + "，不含转账、退款和收入。"
            return
        }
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
        } else if entries.count == 1 { index = 0 }
        guard let index, entries.indices.contains(index) else {
            answer = "请指定第几笔，例如“第二笔改成医疗”或“第三笔不记”。"
            return
        }
        if ["不记","跳过","去掉","不要"].contains(command) {
            entries[index].selected = false
            answer = "已取消选择第 \(index+1) 笔。"
            return
        }
        let term = command.replacingOccurrences(of:#"^(改成|改为|是|算作|记为|归到)"#,with:"",options:.regularExpression)
        let available = BillCategory.all.filter { $0.type == entries[index].categoryType }
        let aliases = ["医疗":"medical","交通":"transport","购物":"shopping","买菜":"groceries","吃饭":"dining"]
        if let category = available.first(where:{ $0.name == term || $0.id == aliases[term] }) {
            entries[index].category = category.id
            answer = "第 \(index+1) 笔已改为" + category.name + "。"
        } else if let amount = CaptureParser.find(#"^[0-9]{1,10}(?:\.[0-9]{1,2})?元$"#,in:term),
                  let cents = MoneyFormat.parse(String(amount.dropLast())), cents > 0 {
            entries[index].amount = String(format:"%.2f",Double(cents)/100)
            answer = "第 \(index+1) 笔金额已改为 " + MoneyFormat.yuan(fromCents:cents) + "。"
        } else {
            answer = "未改动账单。可说“第一笔改成餐饮”“第二笔改成20元”，或点开手动调整。"
        }
    }
}
