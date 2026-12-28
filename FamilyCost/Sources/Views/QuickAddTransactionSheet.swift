import SwiftUI

private struct EntryPreset: Identifiable, Codable {
    var id = UUID()
    let family: Bool
    let type: TransactionType
    let amount: String
    let category: String
    let account: String
    let target: String
    let fee: String
    let note: String
    let merchant: String
    let tag: String
    var title: String {
        if !merchant.isEmpty { return merchant }
        if type == .transfer { return "转账" }
        return BillCategory.find(category).name
    }
}

struct QuickAddTransactionSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let initialScope: ViewScope
    var template: TransactionRecord? = nil
    var linkingRefund: Bool = false
    var preset: TransactionType = .expense
    var spoken = ""
    let onSaved: () -> Void

    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc_default_ledger") private var defaultLedger = "family"
    @AppStorage("fc_defaults_v13") private var intelligent = true
    @State private var attachment: Data?
    @State private var duplicate = false
    @State private var saveAnother = false
    @State private var configured = false
    @State private var sentence = ""
    @State private var assistantHint = ""
    @State private var classifying = false
    @State private var showSentence = false
    @State private var scan = false
    @State private var savedTemplate = false
    @State private var showTemplates = false
    @AppStorage("fc15_entry_presets") private var presetData = Data()
    @AppStorage("fc15_entry_grid") private var grid = false
    @AppStorage("fc15_entry_note") private var showNote = true
    private var presets: [EntryPreset] {
        (try? JSONDecoder().decode([EntryPreset].self,from:presetData)) ?? []
    }
    private var scopedPresets: [EntryPreset] { presets.filter { $0.family == isFamily } }
    private var allowTemplate: Bool { !linkingRefund && !hidden && refundId.isEmpty }
    private var allowScan: Bool { !linkingRefund && template == nil && !hidden }
    @State private var recent: [TransactionRecord] = []
    @State private var showSaved = false
    @State private var preselectRefund = false
    @State private var savedCount = 0
    @State private var confirmSharing = false

    @State private var showCatalog = false
    @State private var amountString = ""
    @State private var type: TransactionType = .expense
    @State private var categoryId = "groceries"
    @State private var isFamily = true
    @State private var selectedAccountId: String = ""
    @State private var note = ""
    @State private var merchant = ""
    @State private var eventTag = ""
    @State private var targetId = ""
    @State private var feeText = ""
    @State private var date = Date()
    @State private var refundId = ""
    @State private var originals: [TransactionRecord] = []
    @State private var showMoreOptions = false

    private var ledger: String { isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID }

    private var parsedYuan: Double {
        Double(MoneyFormat.expressionCents(amountString) ?? 0) / 100
    }

    private var availableCategories: [BillCategory] {
        BillCategory.all.filter { type == .refund ? $0.type == .expense : $0.type == type }
    }

    private var account: Account? {
        viewModel.visibleAccounts.first { $0.id == selectedAccountId }?.account
    }

    private var canSave: Bool {
        parsedYuan > 0 && (selectedAccountId.isEmpty || account != nil)
            && (type != .transfer || (!selectedAccountId.isEmpty && !targetId.isEmpty && targetId != selectedAccountId))
    }

    @State private var keyboard = false
    @State private var padOpen = true
    @State private var batch: ParsedBatch?
    @State private var finishedBatch = false

    private var suggestions: [String] {
        var seen = Set<String>()
        return Array(recent.filter { $0.categoryId == categoryId && $0.type == type }
            .map(\.note)
            .filter { !$0.isEmpty && $0 != note && (note.isEmpty || $0.localizedCaseInsensitiveContains(note)) && seen.insert($0).inserted }
            .prefix(4))
    }

    private var categoryShortcuts: some View {
        CategoryPages(type:type,family:isFamily,recent:hidden ? [] : recent,selected:$categoryId)
    }

    @ViewBuilder private var sentenceForm: some View {
                            TextField("早餐15，午饭35，下午咖啡18", text: $sentence, axis: .vertical)
                            Button("识别并核对") { fillSentence() }.buttonStyle(.borderless).disabled(sentence.isEmpty)
                            if !assistantHint.isEmpty { Text(assistantHint).font(.footnote).foregroundStyle(.secondary) }
                            if type == .expense && !merchant.isEmpty && RemoteAIClassifier.isEnabled {
                                Text("只发送上面识别出的商户文字给千问分类，可能消耗百炼额度。").font(.caption)
                                Button(classifying ? "分类中…" : "千问分类 · " + merchant) { refine() }
                                    .buttonStyle(.borderless).disabled(classifying)
                            }
    }

    private func storePresets(_ records:[EntryPreset]) {
        do { presetData = try JSONEncoder().encode(records) }
        catch { viewModel.problem = error.localizedDescription }
    }

    private func remember() {
        guard allowTemplate, canSave else { return }
        guard presetData.isEmpty || (try? JSONDecoder().decode([EntryPreset].self,from:presetData)) != nil else {
            viewModel.problem = "模板读取失败，已保留原数据"
            return
        }
        let record = EntryPreset(family:isFamily,type:type,amount:amountString,category:categoryId,
            account:selectedAccountId,target:targetId,fee:feeText,note:note,merchant:merchant,tag:eventTag)
        storePresets([record] + presets)
        savedTemplate = true
        Task {
            try? await Task.sleep(for:.seconds(1.6))
            savedTemplate = false
        }
    }

    private func loadPreset(_ entry:EntryPreset) {
        guard entry.family == isFamily else { return }
        let ids = Set(viewModel.visibleAccounts.map(\.id))
        guard (entry.account.isEmpty || ids.contains(entry.account)) &&
              (entry.type != .transfer || ids.contains(entry.target)) else {
            showTemplates = false
            viewModel.problem = "模板中的账户已归档或在当前账本不可用"
            return
        }
        if entry.type != .transfer && !BillCategory.all.contains(where:{ $0.id == entry.category }) {
            showTemplates = false
            viewModel.problem = "模板中的分类已变更，请重新选择分类并保存模板"
            return
        }
        type = entry.type
        categoryId = entry.category
        amountString = entry.amount
        note = entry.note
        merchant = entry.merchant
        eventTag = entry.tag
        selectedAccountId = entry.account
        targetId = entry.target
        feeText = entry.fee
        refundId = ""
        preselectRefund = false
        savedTemplate = false
        showTemplates = false
        showMoreOptions = !merchant.isEmpty
        date = Date()
        padOpen = true
    }

    private var templateList: some View {
        NavigationStack {
            List {
                ForEach(scopedPresets) { entry in
                    Button { loadPreset(entry) } label: {
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text(entry.title).font(.headline)
                                Text(entry.type.displayName + (entry.note.isEmpty ? "" : " · " + entry.note))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(MoneyFormat.yuan(fromCents:MoneyFormat.expressionCents(entry.amount) ?? 0)).monospacedDigit()
                        }
                    }.buttonStyle(.plain)
                    .swipeActions {
                        Button("删除",role:.destructive) { storePresets(presets.filter { $0.id != entry.id }) }
                    }
                }
            }
            .overlay {
                if scopedPresets.isEmpty {
                    ContentUnavailableView("还没有模板",systemImage:"bookmark",description:Text("填写一笔账单后点「存为模板」。模板仅存本机，不保存照片和时间。"))
                }
            }
            .navigationTitle(isFamily ? "家庭记账模板" : "我的记账模板").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { showTemplates = false } } }
        }
    }

    private var scanner: some View {
        NavigationStack {
            List {
                ScanPanel(photo:$attachment) { name,amount in
                    merchant = name
                    amountString = amount
                    type = .expense
                    categoryId = BillResolver.classifyCategoryNLP(merchant:name,note:"")
                    suggest(name,for:.expense)
                    showMoreOptions = true
                    scan = false
                }
            }.navigationTitle("小票与附件").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { scan = false } } }
        }
    }

    private var bottomPad: some View {
        VStack(spacing:4) {
            HStack(spacing:16) {
                Button { withAnimation(.snappy) { padOpen.toggle() } } label: {
                    Image(systemName:padOpen ? "keyboard.chevron.compact.down" : "keyboard")
                        .frame(minWidth:36,minHeight:42)
                }.accessibilityLabel(padOpen ? "收起键盘" : "输入金额")
                if !padOpen {
                    Button("再记一笔") { commitSave(again:true) }.disabled(!canSave)
                }
                Spacer(minLength:0)
                if allowTemplate {
                    Button { remember() } label: {
                        Label(savedTemplate ? "已存模板" : "存为模板",systemImage:savedTemplate ? "checkmark" : "bookmark")
                    }.disabled(!canSave || savedTemplate)
                }
                if !padOpen {
                    Button("完成") { commitSave(again:false) }.buttonStyle(.borderedProminent).disabled(!canSave)
                }
            }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.76)
            if padOpen {
                CashPad(text:$amountString,enabled:canSave,again:{ commitSave(again:true) },save:{ commitSave(again:false) })
            }
        }.padding(.horizontal).padding(.bottom,5).background(.regularMaterial)
    }

    private var amountHeader: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("类型",selection:$type) {
                Text("支出").tag(TransactionType.expense)
                Text("收入").tag(TransactionType.income)
                Text("转账").tag(TransactionType.transfer)
                Text("退款").tag(TransactionType.refund)
            }.pickerStyle(.segmented)
            HStack(spacing:10) {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
                    padOpen = true
                } label: {
                    HStack(alignment:.firstTextBaseline,spacing:5) {
                        Text("¥").font(.title2.weight(.semibold))
                        Text(amountString.isEmpty ? "0.00" : amountString)
                            .font(.system(size:40,weight:.semibold,design:.rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.36)
                    }.foregroundStyle(Color.accentColor).frame(maxWidth:.infinity,minHeight:54,alignment:.leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).contextMenu { Button("清空金额") { amountString = "" } }
                if allowScan {
                    Button { scan = true } label: {
                        Image(systemName:attachment == nil ? "camera" : "paperclip.circle.fill")
                            .font(.title3).frame(width:44,height:44)
                            .background(Color.accentColor.opacity(0.10),in:Circle())
                    }.buttonStyle(.borderless).accessibilityLabel("拍照、扫描小票或添加附件")
                }
            }
            if showSaved { Label("上一笔已保存",systemImage:"checkmark.circle.fill").font(.caption).foregroundStyle(.teal) }
            if !amountString.isEmpty {
                if let cents = MoneyFormat.expressionCents(amountString), cents > 0 {
                    if amountString.contains("+") || amountString.contains("-") {
                        Text("合计 " + MoneyFormat.yuan(fromCents:cents)).monospacedDigit()
                    }
                } else { Text("请输入有效金额，最多两位小数").font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(.vertical,4)
    }
    private func fieldLabel(_ name:String,_ icon:String) -> some View {
        HStack(spacing:9) {
            Image(systemName:icon).frame(width:20)
            Text(name)
        }.font(.subheadline).foregroundStyle(.secondary)
    }
    private var categoryRow: some View {
        let item = BillCategory.find(categoryId)
        return Button { showCatalog = true } label: {
            HStack(spacing:12) {
                fieldLabel("分类","square.grid.2x2")
                Spacer(minLength:0)
                if let parent = item.parentID {
                    Text(BillCategory.find(parent).name).foregroundStyle(.secondary)
                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                Label(item.name,systemImage:item.symbol).foregroundStyle(item.tint)
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }.lineLimit(1).minimumScaleFactor(0.7).frame(minHeight:34).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var paymentFields: some View {
        Section {
            if type != .transfer && (type != .refund || refundId.isEmpty) { categoryRow }
            if grid && (type == .expense || type == .income) { categoryShortcuts }
            Picker(selection:$selectedAccountId) {
                Text(type == .transfer ? "请选择" : "不关联账户").tag("")
                ForEach(viewModel.visibleAccounts) { item in Text(item.account.name).tag(item.account.id) }
            } label: { fieldLabel(type == .transfer ? "转出" : "账户","creditcard") }
                .pickerStyle(.menu)
            specialFields
            DatePicker(selection:$date,in: ...Date(),displayedComponents:[.date,.hourAndMinute]) {
                fieldLabel("时间","clock")
            }.datePickerStyle(.compact)
            if showNote || !note.isEmpty {
                HStack(spacing:16) {
                    fieldLabel("备注","square.and.pencil")
                    TextField("选填",text:$note).multilineTextAlignment(.trailing)
                }
            }
            if !hidden && !note.isEmpty && !suggestions.isEmpty {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack {
                        ForEach(suggestions,id:\.self) { suggestion in
                            Button(suggestion) { note = suggestion }.buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }
    @ViewBuilder private var specialFields: some View {
        if isFamily && account?.scope == .private {
            Label("家庭成员可见这笔账单和备注，私密卡信息仅自己可见。", systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
        } else if !isFamily && account?.scope == .shared {
            Label("个人账单仅在本机扣款，两台手机上的共享账户余额可能不同。", systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }

        if type == .transfer {
            Picker("转入账户", selection: $targetId) {
                Text("请选择").tag("")
                ForEach(viewModel.visibleAccounts.filter { $0.account.id != selectedAccountId }) { item in
                    Text(item.account.name).tag(item.account.id)
                }
            }
            HStack {
                Text("手续费")
                    .foregroundStyle(Color.secondary)
                TextField("0.00（可选）", text: $feeText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
            }
        } else if type == .refund {
            Picker("关联原消费", selection: $refundId) {
                Text("不关联原单").tag("")
                ForEach(originals) { item in
                    Text("\(item.occurredDate.formatted(date: .numeric, time: .omitted)) · \(item.merchant) · \(MoneyFormat.display(item.amountCents, hidden: hidden))").tag(item.id)
                }
            }
            .task(id: ledger) {
                do {
                    originals = try DatabaseManager.shared.expenses(ledger: ledger)
                    if preselectRefund, let template, originals.contains(where: { $0.id == template.id }) {
                        refundId = template.id
                    } else if !originals.contains(where: { $0.id == refundId }) {
                        refundId = ""
                    }
                    preselectRefund = false
                } catch { viewModel.problem = error.localizedDescription }
            }
        }

    }
    private var ledgerChip: some View {
        Menu {
            ForEach([true,false],id:\.self) { value in
                Button {
                    guard isFamily != value else { return }
                    if value && (!note.isEmpty || !merchant.isEmpty || !eventTag.isEmpty) { confirmSharing = true }
                    else { changeLedger(toFamily:value) }
                } label: { Label(value ? "家庭" : "我的",systemImage:isFamily == value ? "checkmark" : value ? "house" : "person") }
            }
        } label: { Label(isFamily ? "家庭" : "我的",systemImage:isFamily ? "house" : "person") }
        .disabled(viewModel.scope != .all || linkingRefund)
    }
    @ViewBuilder private var shortcuts: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:8) {
                ledgerChip
                Button { showMoreOptions.toggle(); padOpen = !showMoreOptions } label: {
                    Label(merchant.isEmpty ? "商户" : merchant,systemImage:"storefront")
                }
                Menu {
                    Picker("项目",selection:$eventTag) {
                        Text("无").tag("")
                        ForEach(BillCategory.presetEventTags,id:\.self) { tag in Text(tag).tag(tag) }
                    }
                } label: { Label(eventTag.isEmpty ? "项目" : eventTag,systemImage:"tag") }
                if !linkingRefund && template == nil {
                    Button { showSentence.toggle(); padOpen = !showSentence } label: {
                        Label("一句话",systemImage:"waveform")
                    }
                }
            }.buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline).lineLimit(1)
        }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:2,leading:0,bottom:2,trailing:0))
        if showMoreOptions {
            TextField("商户名称",text:$merchant).onSubmit { suggest(merchant,for:type) }
        }
        if showSentence { sentenceForm }
    }

    var body: some View {
        NavigationStack {
            List {
                amountHeader.listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top:4,leading:0,bottom:2,trailing:0))
                paymentFields
                shortcuts
            }
            .listStyle(.insetGrouped).listSectionSpacing(8)
            .contentMargins(.top,4,for:.scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(linkingRefund && type == .refund ? "关联退款" : "记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItemGroup(placement:.topBarTrailing) {
                    if !linkingRefund && !hidden {
                        Button { showTemplates = true } label: { Image(systemName:"bookmark") }.accessibilityLabel("记账模板")
                    }
                    Menu {
                        Toggle("常用分类网格",isOn:$grid)
                        Toggle("显示备注栏",isOn:$showNote)
                        if !linkingRefund && template == nil {
                            Button("一句话 / 多笔记账") { showSentence = true; padOpen = false }
                        }
                    } label: { Image(systemName:"slider.horizontal.3") }.accessibilityLabel("自定义记账页")
                    Button { commitSave(again:false) } label: { Image(systemName:"checkmark") }
                        .disabled(!canSave).accessibilityLabel("完成记账")
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("收起") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .safeAreaInset(edge:.bottom,spacing:0) { if !keyboard { bottomPad } }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
            .sheet(item:$batch,onDismiss:{ if finishedBatch { onSaved(); dismiss() } }) { list in
                BatchPreview(batch:list) { finishedBatch = true }
            }
            .confirmationDialog("切换到家庭账本后，保存时会一并分享商户、备注和标签。",
                                isPresented: $confirmSharing, titleVisibility: .visible) {
                Button("切换到家庭账本") { changeLedger(toFamily: true) }
            }
            .confirmationDialog("同一账本 10 分钟内已有相同金额的同类交易，请核对是否重复。", isPresented: $duplicate, titleVisibility: .visible) {
                Button("仍然保存") { commitSave(again: saveAnother, checked: true) }
                Button("返回核对", role: .cancel) {}
            }
            .sheet(isPresented: $showCatalog) {
                CategoryPicker(kind: type, current: categoryId, recent: hidden ? [] : recent) { categoryId = $0 }
            }
            .sheet(isPresented:$scan) { scanner }
            .sheet(isPresented:$showTemplates) { templateList }
            .onChange(of:selectedAccountId) { if selectedAccountId == targetId { targetId = "" } }
            .onAppear { prepare() }
            .onChange(of: type) { _, newType in
                if !availableCategories.contains(where: { $0.id == categoryId }) {
                    categoryId = availableCategories.first?.id ?? "other_expense"
                }
                if newType != .refund { refundId = ""; preselectRefund = false }
                if newType != .transfer { targetId = ""; feeText = "" }
            }
            .onChange(of: amountString) { _, new in
                if !new.isEmpty { showSaved = false }
                savedTemplate = false
            }
            .sensoryFeedback(.success, trigger: savedCount)
        }
    }

    private func prepare() {
        guard !configured else { return }
        configured = true
        isFamily = initialScope == .family || (initialScope == .all && defaultLedger != "personal")
        type = preset
        if preset == .income { categoryId = "salary" }
        if template == nil && (preset == .income || preset == .expense) {
            let ranked = CategoryPrefs.ordered(BillCategory.all.filter { $0.type == preset },family:isFamily)
            if let top = ranked.first { categoryId = top.id }
        }
        if let template { isFamily = template.isFamilyBill }
        selectRecentAccount()
        if let template {
            type = linkingRefund ? .refund : template.type
            categoryId = template.categoryId
            merchant = template.merchant
            eventTag = template.eventTag
            showMoreOptions = true
            preselectRefund = linkingRefund
            if let id = template.accountId, viewModel.visibleAccounts.contains(where: { $0.id == id }) {
                selectedAccountId = id
            } else {
                selectedAccountId = ""
            }
            if !linkingRefund {
                note = template.note
                if !hidden { amountString = String(format: "%.2f", Double(template.amountCents) / 100) }
                if let id = template.targetAccountId, viewModel.visibleAccounts.contains(where: { $0.id == id }) {
                    targetId = id
                }
            }
        }
        if template == nil && spoken.isEmpty { suggest("", for: preset) }
        if !spoken.isEmpty { sentence = spoken; showSentence = true; padOpen = false; fillSentence() }
        else { padOpen = true }
    }

    private func fillSentence() {
        do {
            if sentence.rangeOfCharacter(from:CharacterSet(charactersIn:"，,；;、。\n")) != nil,
               sentence.components(separatedBy:CharacterSet(charactersIn:"，,；;、。\n")).filter({ !$0.trimmingCharacters(in:.whitespaces).isEmpty }).count > 1 {
                guard attachment == nil && amountString.isEmpty && note.isEmpty && merchant.isEmpty && eventTag.isEmpty else {
                    throw LedgerError("请先保存当前单笔内容，再使用多笔记账")
                }
                batch = try ParsedBatch(text:sentence,ledger:ledger,account:account)
                return
            }
            let (cents, label, when, income) = try SpokenLedger.parse(sentence)
            let key = BillResolver.normalizeMerchantKey(label)
            let rule = try DatabaseManager.shared.fetchMerchantRule(for: key)
            amountString = String(format: "%.2f", Double(cents) / 100)
            date = when
            type = income ? .income : .expense
            merchant = label
            showMoreOptions = true
            categoryId = income ? (label.contains("工资") ? "salary" : "other_income") :
                (rule?.categoryId ?? SpokenLedger.category(sentence) ?? BillResolver.classifyCategoryNLP(merchant: label, note: ""))
            if rule == nil { suggest(label, for: income ? .income : .expense) }
            assistantHint = "已填入，核对金额、时间和账本后保存。"
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } catch { assistantHint = error.localizedDescription }
    }

    private func refine() {
        let text = merchant
        let old = categoryId
        classifying = true
        Task {
            let (id, hint) = await RemoteAIClassifier.shared.classifyMerchant(merchant: text, channel: "手动录入")
            classifying = false
            guard text == merchant, old == categoryId, type == .expense else { return }
            if let id { categoryId = id }
            assistantHint = hint
        }
    }

    private func changeLedger(toFamily value: Bool) {
        isFamily = value
        preselectRefund = false
        refundId = ""
        originals = []
        targetId = ""
        if value && (!merchant.isEmpty || !eventTag.isEmpty) { showMoreOptions = true }
        selectRecentAccount()
    }

    private func selectRecentAccount() {
        let key = "fc_recent_account_" + ledger
        let accounts = viewModel.visibleAccounts
        let remembered = UserDefaults.standard.string(forKey: key)
        let preferred = accounts.first { $0.id == remembered }
        let fallback = accounts.first { $0.account.scope == (isFamily ? .shared : .private) }
        selectedAccountId = remembered == "" ? "" : (preferred?.id ?? fallback?.id ?? "")
        do {
            recent = try DatabaseManager.shared.fetchTransactions(scope: isFamily ? .family : .personal, limit: 100)
        } catch {
            recent = []
            viewModel.problem = error.localizedDescription
        }
    }

    private func suggest(_ name: String, for kind: TransactionType) {
        guard intelligent, kind == .expense || kind == .income else { return }
        let key = BillResolver.normalizeMerchantKey(name)
        let hour = Calendar.current.component(.hour, from: date)
        let same = recent.filter { tx in
            guard tx.type == kind, !tx.needsReview, tx.paidByMemberId == DatabaseManager.shared.currentMemberId else { return false }
            if !key.isEmpty { return BillResolver.normalizeMerchantKey(tx.merchant) == key }
            return abs(Calendar.current.component(.hour, from: tx.occurredDate) - hour) <= 1
        }
        let groups = Dictionary(grouping: same, by: \.categoryId)
        guard let best = groups.values.max(by: { $0.count < $1.count }),
              best.count >= (key.isEmpty ? 3 : 1), let first = best.first else { return }
        if !CategoryPrefs.list("hidden").contains(first.categoryId) { categoryId = first.categoryId }
        if let id = first.accountId, viewModel.visibleAccounts.contains(where: { $0.id == id }),
           UserDefaults.standard.string(forKey: "fc_recent_account_" + ledger) != "" { selectedAccountId = id }
    }

    private func commitSave(again: Bool, checked: Bool = false) {
        guard canSave else { return }
        if !checked && (type == .expense || type == .income) {
            do {
                let interval = DateInterval(start: date.addingTimeInterval(-600), end: date.addingTimeInterval(601))
                let rows = try DatabaseManager.shared.fetchTransactions(scope: isFamily ? .family : .personal, interval: interval)
                let key = BillResolver.normalizeMerchantKey(merchant)
                if rows.contains(where: { tx in
                    tx.type == type && tx.paidByMemberId == DatabaseManager.shared.currentMemberId &&
                    tx.amountCents == MoneyFormat.expressionCents(amountString) &&
                    (key.isEmpty || tx.categoryId == categoryId || BillResolver.normalizeMerchantKey(tx.merchant) == key)
                }) {
                    saveAnother = again; duplicate = true; return
                }
            } catch { viewModel.problem = error.localizedDescription; return }
        }
        let acc = account
        let fee = feeText.isEmpty ? 0 : (MoneyFormat.parse(feeText.replacingOccurrences(of: ",", with: ".")) ?? -1)
        if type == .transfer && fee < 0 { viewModel.problem = "请填写有效手续费"; return }
        if viewModel.addManualTransaction(
            merchant: merchant,
            note: note,
            eventTag: eventTag,
            amountYuan: parsedYuan,
            type: type,
            categoryId: categoryId,
            ledgerId: isFamily ? DatabaseManager.familyLedgerID : DatabaseManager.personalLedgerID,
            account: acc,
            target: type == .transfer ? targetId : nil,
            fee: fee,
            refundOf: refundId.isEmpty ? nil : refundId,
            date: date, attachment: attachment
        ) {
            attachment = nil
            UserDefaults.standard.set(selectedAccountId, forKey: "fc_recent_account_" + ledger)
            if again {
                amountString = ""
                showSentence = false
                showMoreOptions = false
                scan = false
                sentence = ""
                assistantHint = ""
                note = ""
                merchant = ""
                eventTag = ""
                targetId = ""
                feeText = ""
                refundId = ""
                date = Date()
                savedCount += 1
                showSaved = true
                selectRecentAccount()
                padOpen = true
            } else {
                onSaved()
                dismiss()
            }
        }
    }
}
