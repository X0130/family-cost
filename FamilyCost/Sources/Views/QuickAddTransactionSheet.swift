import SwiftUI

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

    private var bottomPad: some View {
        VStack(spacing:6) {
            HStack {
                Button { withAnimation(.snappy) { padOpen.toggle() } } label: {
                    Image(systemName:padOpen ? "keyboard.chevron.compact.down" : "keyboard")
                    Text((isFamily ? "家庭" : "我的") + " · " + (type == .transfer ? "转账" : BillCategory.find(categoryId).name)).lineLimit(1)
                }
                Spacer()
                if padOpen {
                    if !Calendar.current.isDateInToday(date) { Text(date.formatted(date:.abbreviated,time:.omitted)).font(.caption) }
                    else if !note.isEmpty || !merchant.isEmpty || !eventTag.isEmpty { Image(systemName:"text.badge.checkmark") }
                } else {
                    Button("保存再记") { commitSave(again:true) }.disabled(!canSave)
                    Button("完成") { commitSave(again:false) }.buttonStyle(.borderedProminent).disabled(!canSave)
                }
            }.font(.subheadline).frame(minHeight:36)
            if padOpen {
                CashPad(text:$amountString,enabled:canSave,again:{ commitSave(again:true) },save:{ commitSave(again:false) })
            }
        }.padding(.horizontal).padding(.bottom,5).background(.regularMaterial)
    }

    @ViewBuilder private var extraFields: some View {
                if showMoreOptions && !hidden && !suggestions.isEmpty {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(suggestions, id: \.self) { value in
                                    Button { note = value } label: {
                                        Text(value).lineLimit(1).frame(maxWidth: 180)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }

                if scan && !linkingRefund && template == nil {
                    if !hidden {
                        ScanPanel(photo: $attachment) { name, amount in
                            merchant = name
                            amountString = amount
                            type = .expense
                            categoryId = BillResolver.classifyCategoryNLP(merchant: name, note: "")
                            suggest(name, for: .expense)
                            showMoreOptions = true
                        }
                    }
                }
                if showMoreOptions {
                    Section {
                        HStack {
                            Text("商户")
                                .foregroundStyle(Color.secondary)
                            TextField("可选（默认用分类名）", text: $merchant)
                                .multilineTextAlignment(.trailing)
                                .onSubmit { suggest(merchant, for: type) }
                        }
                        DatePicker("交易时间", selection: $date, in: ...Date())
                        Picker("专项标签", selection: $eventTag) {
                            Text("无").tag("")
                            ForEach(BillCategory.presetEventTags, id: \.self) { tag in
                                Text("#\(tag)").tag(tag)
                            }
                        }
                    }
                }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        Picker("类型", selection: $type) {
                            Text("支出").tag(TransactionType.expense)
                            Text("收入").tag(TransactionType.income)
                            Text("退款").tag(TransactionType.refund)
                            Text("转账").tag(TransactionType.transfer)
                        }
                        .pickerStyle(.segmented)

                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("¥")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.secondary)
                            Button {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
                                padOpen = true
                            } label: {
                                Text(amountString.isEmpty ? "0.00" : amountString)
                                    .font(.largeTitle.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.4)
                                    .foregroundStyle(amountString.isEmpty ? Color.secondary : Color.primary)
                                    .frame(minWidth:120,maxWidth:270)
                            }.buttonStyle(.plain).contextMenu { Button("清空金额") { amountString = "" } }
                        }
                        if !amountString.isEmpty {
                            if let total = MoneyFormat.expressionCents(amountString) {
                                if total <= 0 {
                                    Text("合计金额需要大于零").font(.footnote).foregroundStyle(.secondary)
                                } else if amountString.contains("+") || amountString.contains("-") {
                                    Text("合计 \(MoneyFormat.yuan(fromCents: total))").monospacedDigit()
                                }
                            } else {
                                Text("请补全金额，最多两位小数").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if type == .expense || type == .income {
                            HStack {
                                Text("常用分类").font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                                Button { showCatalog = true } label: {
                                    Label("全部分类", systemImage: "square.grid.2x2")
                                }.font(.subheadline).buttonStyle(.borderless)
                            }
                            categoryShortcuts
                        }
                        if showSaved { Label("上一笔已保存", systemImage: "checkmark.circle.fill").foregroundStyle(.teal) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

                Section {
                    HStack(spacing:6) {
                    Picker(type == .transfer ? "转出账户" : "账户", selection: $selectedAccountId) {
                        Text(type == .transfer ? "请选择" : "不关联账户").tag("")
                        ForEach(viewModel.visibleAccounts) { item in
                            Text(item.account.name).tag(item.account.id)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu)
                    Spacer()
                    Button { withAnimation(.snappy) { showMoreOptions.toggle(); padOpen = !showMoreOptions } } label: {
                        Label(showMoreOptions ? "收起" : "更多",systemImage:showMoreOptions ? "chevron.up" : "ellipsis.circle")
                            .frame(minHeight:44)
                    }
                    }.font(.footnote).buttonStyle(.borderless)
                    if type == .refund && refundId.isEmpty {
                        CategoryButton(kind:type,value:categoryId) { categoryId = $0 }
                    }
                    if showSentence { sentenceForm }
                    if showMoreOptions {
                        if viewModel.scope == .all {
                    Picker("账本", selection: Binding(get: { isFamily }, set: { value in
                        guard value != isFamily else { return }
                        if value && (!note.isEmpty || !merchant.isEmpty || !eventTag.isEmpty) {
                            confirmSharing = true
                        } else {
                            changeLedger(toFamily: value)
                        }
                    })) {
                        Text("家庭").tag(true)
                        Text("个人").tag(false)
                    }

                    .pickerStyle(.menu)
                        }
                        TextField("添加备注",text:$note)
                    }
                    Color.clear.frame(height:0).listRowInsets(EdgeInsets())
                    .onChange(of: selectedAccountId) { _, newID in
                        if newID == targetId { targetId = "" }
                    }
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

                extraFields
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(12)
            .contentMargins(.top, 6, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(linkingRefund && type == .refund ? "关联退款" : "记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .ledgerAlert(viewModel)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                if !linkingRefund && template == nil {
                    ToolbarItem(placement:.topBarTrailing) {
                        Menu {
                            Button {
                                showSentence.toggle()
                                padOpen = !showSentence
                            } label: { Label(showSentence ? "收起一句话" : "一句话 / 多笔记账",systemImage:"waveform") }
                            if !hidden {
                                Button {
                                    scan.toggle()
                                    padOpen = !scan
                                } label: { Label(scan ? "收起小票" : "扫描小票或添加附件",systemImage:"doc.viewfinder") }
                            }
                        } label: { Image(systemName:attachment == nil ? "wand.and.stars" : "paperclip") }
                        .accessibilityLabel("智能记账与附件")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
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
