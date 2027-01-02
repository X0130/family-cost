import SwiftUI
import AVFoundation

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
    @Environment(\.ledgerAccent) private var entryTint
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var amountSize: CGFloat = 44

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
    @AppStorage("fc15_entry_grid") private var legacyGrid = false
    @AppStorage("fc15_entry_note") private var legacyNote = true
    @AppStorage("fc17_family_grid") private var familyGrid: Bool?
    @AppStorage("fc17_personal_grid") private var personalGrid: Bool?
    @AppStorage("fc17_family_note") private var familyNote: Bool?
    @AppStorage("fc17_personal_note") private var personalNote: Bool?
    private var grid: Bool { (isFamily ? familyGrid : personalGrid) ?? legacyGrid }
    private var showNote: Bool { (isFamily ? familyNote : personalNote) ?? legacyNote }
    @State private var showPreferences = false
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
    @State private var entryPicker: EntryPicker?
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
    @State private var editingMerchant = false
    @State private var merchantInput = ""

    @Environment(\.scenePhase) private var phase
    @StateObject private var voice = VoiceCapture()
    @State private var categoryFixed = false
    @State private var accountFixed = false
    @State private var aiCategory: String?
    @State private var aiToken = UUID()
    @State private var suggestionSource = ""
    @State private var writing = false
    @State private var closing = false
    @State private var draftPrompt = false
    @State private var draftError = false
    @State private var discardPrompt = false
    @State private var refundSearch = false
    @State private var remaining = [String:Int]()
    @State private var beforeVoice: EntryDraft?
    @State private var previousPad = true
    @State private var previousSentence = false
    @AppStorage("fc17_family_recents") private var familyRecents = true
    @AppStorage("fc17_personal_recents") private var personalRecents = true
    @State private var savedDraft: EntryDraft?
    @State private var baseline: EntryDraft?
    @State private var parsedSentence = ""
    @AppStorage("fc16_voice_family") private var familyHandsFree = false
    @AppStorage("fc16_voice_personal") private var personalHandsFree = false
    @State private var automatic:VoiceConfirmation?
    @State private var countdown = 0
    @State private var beganEmpty = false
    private struct VoiceConfirmation:Identifiable {
        let id = UUID()
        let draft:EntryDraft
    }
    private var handsFree:Bool {
        initialScope == .family ? familyHandsFree : initialScope == .personal && personalHandsFree
    }
    @AppStorage("fc16_voice_suggest") private var askAI = false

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
        (!showSentence || sentence.isEmpty || parsedSentence == sentence) &&
        (type != .refund || (!preselectRefund && (refundId.isEmpty || (MoneyFormat.expressionCents(amountString) ?? 0) <= (remaining[refundId] ?? 0)))) &&
        !voice.active && !writing && !closing && !draftPrompt && !draftError &&
        (type == .transfer || availableCategories.contains { $0.id == categoryId }) &&
        parsedYuan > 0 && (selectedAccountId.isEmpty || account != nil)
            && (type != .transfer || (!selectedAccountId.isEmpty && !targetId.isEmpty && targetId != selectedAccountId && viewModel.visibleAccounts.contains { $0.id == targetId }))
    }

    @State private var keyboard = false
    @State private var padOpen = true
    @State private var sidePad = false
    @State private var batch: ParsedBatch?
    @State private var correction: VoiceCorrection?
    @State private var switchBook = false
    @State private var routed = false
    @State private var finishedBatch = false

    private var suggestions: [String] {
        var seen = Set<String>()
        return Array(recent.filter { $0.categoryId == categoryId && $0.type == type }
            .map(\.note)
            .filter { !$0.isEmpty && $0 != note && (note.isEmpty || $0.localizedCaseInsensitiveContains(note)) && seen.insert($0).inserted }
            .prefix(4))
    }

    private var categoryShortcuts: some View {
        CategoryPages(type:type,family:isFamily,recent:hidden ? [] : recent,selected:Binding(get:{ categoryId },set:pickCategory))
    }

    private func pickCategory(_ value:String) {
        categoryId = value
        categoryFixed = true
        if intelligent && !accountFixed && (type == .expense || type == .income) {
            let past = recent.filter { $0.categoryId == value && $0.type == type && !$0.needsReview && $0.paidByMemberId == DatabaseManager.shared.currentMemberId }
            let groups = Dictionary(grouping:past.compactMap(\.accountId),by:{ $0 })
            if let best = groups.max(by:{ $0.value.count < $1.value.count }),
               best.value.count >= 2, best.value.count * 2 > past.count,
               viewModel.visibleAccounts.contains(where:{ $0.id == best.key && ($0.account.scope == .shared) == isFamily }),
               UserDefaults.standard.string(forKey:"fc_recent_account_" + ledger) != "" {
                selectedAccountId = best.key
            }
        }
        assistantHint = ""
        resetAI()
        suggestionSource = "已手动选择"
    }

    private func resetAI() {
        aiToken = UUID()
        aiCategory = nil
        classifying = false
    }

    private func cancelVoice() {
        voice.cancel()
        automatic = nil
        assistantHint = ""
        if let draft = beforeVoice {
            resetAI()
            if currentDraft != draft { applyDraft(draft) }
            showSentence = previousSentence
            padOpen = previousPad
            beforeVoice = nil
        }
    }

    private func toggleVoice() {
        if voice.phase == .listening { voice.finish(); return }
        if voice.active { cancelVoice(); return }
        beforeVoice = currentDraft
        previousPad = padOpen
        previousSentence = showSentence
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        resetAI()
        showSentence = true
        padOpen = false
        assistantHint = ""
        automatic = nil
        beganEmpty = !hasChanges && amountString.isEmpty && note.isEmpty && merchant.isEmpty && attachment == nil && sentence.isEmpty
        voice.begin()
    }

    private var voiceToolbarButton: some View {
        Button { toggleVoice() } label: {
            Image(systemName: voice.active ? "stop.fill" : "waveform")
                .font(.system(size: voice.active ? 15 : 19, weight: .medium))
                .foregroundStyle(voice.active ? Color.red : Color.primary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .tint(voice.active ? Color.red : Color.primary)
        .accessibilityLabel(voice.active ? "结束语音" : "智能语音记账")
        .accessibilityHint(voice.active ? "停止收音并识别" : "说出一笔消费或收入")
    }

    private func openScanner() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        scan = true
    }

    private var noteRow: some View {
        HStack(spacing:10) {
            fieldLabel("备注","square.and.pencil").fixedSize().accessibilityHidden(true)
            TextField("",text:$note).multilineTextAlignment(.trailing)
                .frame(minHeight: 44)
                .accessibilityLabel("备注，选填")
            if allowScan {
                Button { openScanner() } label: {
                    Image(systemName:attachment == nil ? "camera" : "paperclip.circle.fill")
                        .font(.title3).foregroundStyle(attachment == nil ? Color.secondary : entryTint)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                 .accessibilityLabel(attachment == nil ? "截图识别、拍照或添加附件" : "查看或移除附件")
            }
        }.listRowInsets(EdgeInsets(top:3,leading:16,bottom:3,trailing:6))
    }

    private var recognizedLine:String {
        let name = BillCategory.find(categoryId)
        let category = (name.parentID.map { BillCategory.find($0).name + " › " } ?? "") + name.name
        let value = MoneyFormat.display(MoneyFormat.expressionCents(amountString) ?? 0,hidden:hidden)
        return [isFamily ? "家庭" : "我的",type.displayName,type == .transfer ? "" : category,value,suggestionSource]
            .filter { !$0.isEmpty }.joined(separator:" · ")
    }

    private var phraseText:Binding<String> {
        Binding(get:{ sentence },set:{ text in
            automatic = nil
            sentence = text
            resetAI()
            assistantHint = ""
        })
    }

    private var autoBar:some View {
        HStack {
            Image(systemName:"timer")
            Text("\(countdown) 秒后记入" + (isFamily ? "家庭" : "我的") + "账本")
            Spacer()
            Button("暂停核对") { automatic = nil }.buttonStyle(.bordered)
        }.font(.subheadline).padding(.horizontal).padding(.vertical,5)
            .background(.regularMaterial)
    }
    private func awaitConfirmation() async {
        guard let pending = automatic else { return }
        for n in (1...4).reversed() {
            countdown = n
            do { try await Task.sleep(for:.seconds(1)) } catch { return }
        }
        guard !Task.isCancelled, automatic?.id == pending.id else { return }
        automatic = nil
        guard canSave, currentDraft == pending.draft, handsFree, phase == .active, !hidden,
              viewModel.scope == initialScope, entryPicker == nil, !showCatalog, !showTemplates, !scan, !discardPrompt, !keyboard else { return }
        commitSave(again:false)
    }

    @ViewBuilder private var sentenceForm: some View {
        Section {
            if voice.active {
                HStack {
                    Image(systemName:"waveform").foregroundStyle(.red).symbolEffect(.variableColor.iterative)
                    Text(voice.phase == .requesting ? "正在请求权限…" : voice.phase == .finishing ? "正在识别…" :
                         voice.partial.isEmpty ? "请说出事项和金额" : voice.partial)
                    Spacer()
                    Button("取消") { cancelVoice() }.buttonStyle(.borderless)
                }.font(.subheadline)
            } else {
                HStack {
                    TextField("事项和金额，多笔用逗号分隔",text:phraseText,axis:.vertical).lineLimit(1...4)
                    Button("识别") { fillSentence() }.buttonStyle(.borderless).disabled(sentence.isEmpty)
                }
                if !parsedSentence.isEmpty && parsedSentence == sentence {
                    Label {
                        Text(recognizedLine).foregroundStyle(.secondary).monospacedDigit()
                    } icon: {
                        Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("已识别")
                    }.font(.subheadline)
                }
                if let old = beforeVoice, old != currentDraft, old != baseline {
                    Button("恢复语音输入前的内容") { cancelVoice() }.font(.subheadline).buttonStyle(.borderless)
                }
                if !assistantHint.isEmpty {
                    Text(assistantHint).font(.footnote).foregroundStyle(.secondary)
                }
                if voice.denied {
                    Button("打开系统设置") {
                        if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                if automatic == nil && type == .expense && !merchant.isEmpty && RemoteAIClassifier.isEnabled && parsedSentence == sentence {
                    if let aiCategory {
                        Button("采用千问建议 · " + BillCategory.find(aiCategory).name) {
                            pickCategory(aiCategory)
                            assistantHint = "已采用千问建议"
                        }.buttonStyle(.bordered)
                    } else if !categoryFixed && suggestionSource.isEmpty {
                        Button(classifying ? "正在获取分类建议…" : "获取千问分类建议") { refine() }
                            .buttonStyle(.borderless).disabled(classifying || !safeLabel)
                    }
                }
            }
        } footer: {
            if handsFree && voice.active {
                Text("单笔收支识别清楚后，倒计时 4 秒自动入账。")
            } else if RemoteAIClassifier.isEnabled && !voice.active {
                Text("语音在本机转写。千问仅接收去掉金额后的商户或事项，可能消耗百炼额度。")
            }
        }
    }

    private var safeLabel:Bool {
        !merchant.isEmpty && merchant.count <= 40 &&
        merchant.range(of:#"[0-9@￥¥：:/]|电话|地址|卡号|密码|验证码|身份证"#,options:.regularExpression) == nil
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
        resetAI()
        categoryFixed = true
        accountFixed = true
        sentence = ""
        assistantHint = ""
        parsedSentence = ""
        showSentence = false
        beforeVoice = nil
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
        date = Date()
        padOpen = true
    }

    private var templateList: some View {
        NavigationStack {
            List {
                ForEach(scopedPresets) { entry in
                    Button { loadPreset(entry) } label: {
                        EntryReviewLine(title: entry.title,
                            detail: entry.type.displayName + (entry.note.isEmpty ? "" : " · " + entry.note),
                            amount: MoneyFormat.yuan(fromCents: MoneyFormat.expressionCents(entry.amount) ?? 0))
                    }.buttonStyle(.plain)
                    .swipeActions {
                        Button("删除",role:.destructive) { storePresets(presets.filter { $0.id != entry.id }) }
                    }
                }
            }
            .overlay {
                if scopedPresets.isEmpty {
                    ContentUnavailableView("暂无记账模板",systemImage:"bookmark",description:Text("填好账单后，在顶部菜单选择「存为模板」。模板只存本机，不保存照片和时间。"))
                }
            }
            .navigationTitle(isFamily ? "家庭记账模板" : "我的记账模板").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { showTemplates = false } } }
        }
    }

    @State private var importFinished = false
    private var scanner: some View {
        NavigationStack {
            ScreenshotReview(family:isFamily, attachment:$attachment, fill:{ name,amount in
                    beforeVoice = nil
                    merchant = name
                    amountString = amount
                    if type != .expense { categoryFixed = false }
                    type = .expense
                    if !categoryFixed { categoryId = BillResolver.classifyCategoryNLP(merchant:name,note:"") }
                    suggest(name,for:.expense)
                    scan = false
            }, saved:{
                importFinished = true
                scan = false
            })
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { scan = false } } }
        }
    }
    private func finishScan() {
        guard importFinished else { return }
        importFinished = false
        // Never discard a partially filled manual entry after importing a separate screenshot.
        guard !hasChanges && attachment == nil else {
            showSaved = viewModel.entryNotice != nil
            return
        }
        closing = true
        onSaved()
        dismiss()
    }

    private var bottomPad: some View {
        VStack(spacing: 6) {
            if savedTemplate {
                Label("已存模板", systemImage: "checkmark").font(.subheadline).foregroundStyle(.secondary)
            }
            if padOpen {
                CashPad(text:$amountString,enabled:canSave,again:{ commitSave(again:true) },roomy:sidePad,save:{ commitSave(again:false) })
            } else {
                HStack(spacing: 8) {
                    Button { withAnimation(.snappy) { padOpen = true } } label: {
                        Image(systemName: "keyboard").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("输入金额")
                    Button { commitSave(again: true) } label: {
                        Text("再记一笔").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(CashKeyStyle(kind: .command)).disabled(!canSave)
                    Button { commitSave(again: false) } label: {
                        Text("完成").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(CashKeyStyle(kind: .save)).disabled(!canSave)
                }
                .font(.headline).minimumScaleFactor(0.76)
            }
        }.padding(.horizontal,12).padding(.vertical,8)
            .background { CashPadBackdrop() }
    }

    private func switchType(_ next: TransactionType) {
        guard next != type, !voice.active else { return }
        // Keep the segmented control's horizontal motion local to the control.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if !parsedSentence.isEmpty || beforeVoice != nil {
                if !parsedSentence.isEmpty { merchant = "" }
                sentence = ""
                parsedSentence = ""
                assistantHint = ""
                showSentence = false
                automatic = nil
                beforeVoice = nil
            }
            categoryFixed = false
            resetAI()
            suggestionSource = ""
            type = next
        }
    }

    private var typeSwipe: some Gesture {
        DragGesture(minimumDistance: 22).onEnded { gesture in
            let delta = gesture.translation
            let kinds = TransactionType.allCases
            guard abs(delta.width) > 36, abs(delta.width) > 1.6 * abs(delta.height),
                  let index = kinds.firstIndex(of: type) else { return }
            let next = index + (delta.width < 0 ? 1 : -1)
            if kinds.indices.contains(next) { switchType(kinds[next]) }
        }
    }

    private var amountField: some View {
        let amount = amountString.isEmpty ? "0.00" : MoneyFormat.groupedExpression(amountString)
        let longExpression = amount.count > 16 || (amountSize > 56 && amount.count > 10)
        return Button {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
            padOpen = true
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("¥").font(.title2.weight(.medium)).foregroundStyle(.secondary)
                Text(amount)
                    .contentTransition(.numericText()).animation(.snappy(duration: 0.16), value: amountString)
                    .font(longExpression ? .title3.weight(.semibold) : .system(size: amountSize, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(longExpression ? nil : 1).minimumScaleFactor(0.35)
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle((MoneyFormat.expressionCents(amountString) ?? 0) > 0 ? LedgerPalette.transaction(type) : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("金额")
        .accessibilityValue("¥" + amount)
        .contextMenu { Button("清空金额") { amountString = "" } }
    }

    private var amountHeader: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("类型",selection:Binding(get:{ type },set:switchType)) {
                Text("支出").tag(TransactionType.expense)
                Text("收入").tag(TransactionType.income)
                Text("转账").tag(TransactionType.transfer)
                Text("退款").tag(TransactionType.refund)
            }.pickerStyle(.segmented).disabled(voice.active)
            HStack(spacing: 6) {
                amountField
                if padOpen && !keyboard && !voice.active && automatic == nil {
                    Button { withAnimation(.snappy) { padOpen = false } } label: {
                        Image(systemName: "keyboard.chevron.compact.down").foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("收起键盘")
                }
            }
            .contentShape(Rectangle()).simultaneousGesture(typeSwipe)
            if showSaved, let receipt = viewModel.entryNotice { SavedEntryBanner(receipt:receipt,allowJump:false) }
            if !amountString.isEmpty {
                if let cents = MoneyFormat.expressionCents(amountString), cents > 0 {
                    if amountString.contains("+") || amountString.contains("-") {
                        Text("合计 " + MoneyFormat.yuan(fromCents:cents)).monospacedDigit()
                    }
                } else if amountString.last != "+" && amountString.last != "-" && !["0", "0.", "0.0"].contains(amountString) {
                    Text("请输入有效金额，最多两位小数").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical,4)
    }
    private func fieldLabel(_ name: String, _ icon: String, account: Account? = nil) -> some View {
        HStack(spacing:9) {
            if !typeSize.isAccessibilitySize {
                if let account { EntryAccountIcon(account: account) }
                else { Image(systemName:icon).frame(width:26).foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            Text(name).foregroundStyle(.secondary)
        }.font(.subheadline)
    }
    private var categoryRow: some View {
        let item = BillCategory.find(categoryId)
        return Button { showCatalog = true } label: {
            HStack(spacing:9) {
                fieldLabel("分类",item.symbol).fixedSize()
                Spacer(minLength:0)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.name).foregroundStyle(LedgerPalette.category(item).ink)
                    if let parent = item.parentID {
                        Text(BillCategory.find(parent).name).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.tertiary).accessibilityHidden(true)
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    private func pickerRow(_ picker: EntryPicker) -> some View {
        let destination = picker == .destination
        let selected = destination ? viewModel.visibleAccounts.first { $0.id == targetId }?.account : account
        let caption = destination ? "转入" : (type == .transfer ? "转出" : "账户")
        let placeholder = type == .transfer ? "请选择" : "不关联账户"
        return Button {
            automatic = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
            entryPicker = picker
        } label: {
            HStack(spacing: 9) {
                fieldLabel(picker == .time ? "时间" : caption,
                           picker == .time ? "clock" : (destination ? "arrow.right.circle" : "creditcard"),
                           account: picker == .time ? nil : selected)
                    .fixedSize()
                Spacer(minLength: 0)
                if picker == .time {
                    Text(EntryDateLabel.string(date)).monospacedDigit()
                } else if let selected {
                    Text(selected.name)
                } else {
                    Text(placeholder).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .multilineTextAlignment(.trailing)
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    @ViewBuilder private func selectionSheet(_ picker: EntryPicker) -> some View {
        if picker == .time {
            EntryTimePicker(date: date) { date = $0 }
        } else {
            let destination = picker == .destination
            let title = destination ? "转入账户" : (type == .transfer ? "转出账户" : "选择账户")
            EntryAccountPicker(title: title, selected: destination ? targetId : selectedAccountId,
                               excluding: destination ? selectedAccountId : "", required: type == .transfer) { id in
                if destination {
                    targetId = id
                } else {
                    if type == .transfer && id == targetId { targetId = selectedAccountId }
                    selectedAccountId = id
                    accountFixed = true
                }
            }
        }
    }

    private var paymentFields: some View {
        Section {
            if type != .transfer && (type != .refund || refundId.isEmpty) { categoryRow }
            if grid && (type == .expense || type == .income) { categoryShortcuts }
            pickerRow(.account)
            specialFields
            pickerRow(.time)
            if showNote || !note.isEmpty || attachment != nil { noteRow }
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
    private var refundField:some View {
        let original = originals.first { $0.id == refundId }
        let left = remaining[refundId] ?? 0
        return Button { refundSearch = true } label: {
            HStack {
                fieldLabel("原消费","arrow.uturn.backward")
                Spacer()
                VStack(alignment:.trailing) {
                    Text(original?.merchant ?? "不关联原单").lineLimit(1)
                    if original != nil {
                        Text("可退 " + MoneyFormat.display(max(0,left),hidden:hidden))
                            .font(.caption).foregroundStyle((MoneyFormat.expressionCents(amountString) ?? 0) > left ? Color.red : Color.secondary)
                    }
                }
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }.frame(minHeight:34).contentShape(Rectangle())
        }.buttonStyle(.plain)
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
            pickerRow(.destination)
            if !selectedAccountId.isEmpty && !targetId.isEmpty {
                Button { let old = selectedAccountId; selectedAccountId = targetId; targetId = old; accountFixed = true }
                    label: { Label("交换转入与转出",systemImage:"arrow.up.arrow.down").font(.subheadline) }
                    .buttonStyle(.borderless)
            } else {
                Text("请选择两个不同的转账账户").font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Text("手续费")
                    .foregroundStyle(Color.secondary)
                TextField("0.00", text: $feeText)
                    .keyboardType(.decimalPad)
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .accessibilityLabel("手续费，选填")
            }
        } else if type == .refund {
            refundField
                .sheet(isPresented:$refundSearch) {
                    RefundOptions(originals:originals,remaining:remaining,hidden:hidden,selection:$refundId)
                }
                .task(id: ledger) {
                do {
                    let bills = try DatabaseManager.shared.fetchTransactions(scope:isFamily ? .family : .personal)
                    originals = bills.filter { $0.type == .expense }
                    var left = Dictionary(uniqueKeysWithValues:originals.map { ($0.id,$0.amountCents) })
                    for row in bills where row.type == .refund {
                        if let id = row.refundOf { left[id,default:0] -= row.amountCents }
                    }
                    remaining = left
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
    private var ledgerMenu: some View {
        Menu {
            ForEach([true,false],id:\.self) { value in
                Button {
                    guard isFamily != value else { return }
                    if value && (!note.isEmpty || !merchant.isEmpty || !eventTag.isEmpty) { confirmSharing = true }
                    else { changeLedger(toFamily:value) }
                } label: { Label(value ? "家庭" : "我的",systemImage:isFamily == value ? "checkmark" : value ? "house" : "person") }
            }
        } label: { Label(isFamily ? "账本 · 家庭" : "账本 · 我的",systemImage:isFamily ? "house" : "person") }
        .disabled(viewModel.scope != .all || linkingRefund)
    }
    @ViewBuilder private var entryTitleActions: some View {
        Group {
            if !linkingRefund && !hidden {
                Button { showTemplates = true } label: { Label("记账模板", systemImage: "bookmark") }
            }
            if allowTemplate {
                Button { remember() } label: { Label("存为模板",systemImage:"bookmark.badge.plus") }
                    .disabled(!canSave || savedTemplate)
            }
            if viewModel.scope == .all && !linkingRefund { ledgerMenu }
            Button {
                merchantInput = merchant
                editingMerchant = true
            } label: {
                Label(merchant.isEmpty ? "商户" : "商户 · " + merchant,systemImage:"storefront")
            }
            Menu {
                Picker("项目",selection:$eventTag) {
                    Text("无").tag("")
                    ForEach(BillCategory.presetEventTags,id:\.self) { tag in Text(tag).tag(tag) }
                }.pickerStyle(.inline)
            } label: { Label(eventTag.isEmpty ? "项目" : "项目 · " + eventTag,systemImage:"tag") }
            if !linkingRefund && template == nil {
                Button {
                    showSentence.toggle()
                    padOpen = !showSentence
                } label: {
                    Label(showSentence ? "收起文字输入" : "文字 / 多笔记账",systemImage:"text.alignleft")
                }
            }
            if allowScan {
                Button { openScanner() } label: { Label("截图识别与小票",systemImage:"text.viewfinder") }
            }
            Divider()
            Button { showPreferences = true } label: { Label("记账偏好",systemImage:"slider.horizontal.3") }
        }
    }

    private var entryList: some View {
        List {
            amountHeader.listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top:4,leading:0,bottom:2,trailing:0))
            if showSentence { sentenceForm }
            paymentFields.disabled(voice.active).listRowBackground(LedgerPalette.panel)
            if !grid && !hidden && !voice.active && !showSentence && (isFamily ? familyRecents : personalRecents) && (type == .expense || type == .income) {
                FrequentEntryCategories(rows:recent,kind:type,selected:categoryId,member:DatabaseManager.shared.currentMemberId,moment:date,smart:intelligent,pick:pickCategory)
            }
        }
        .listStyle(.insetGrouped).listSectionSpacing(8)
        .scrollContentBackground(.hidden).background(LedgerPalette.paper)
        .transaction(value: type) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .contentMargins(.top,4,for:.scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(linkingRefund && type == .refund ? "关联退款" :
            (viewModel.scope == .all ? (isFamily ? "家庭记账" : "个人记账") : "记一笔"))
        .navigationBarTitleDisplayMode(.inline)
        .ledgerAlert(viewModel)
    }

    private var entryControls: some View {
        entryList
            .toolbarTitleMenu {
                entryTitleActions.disabled(voice.active || automatic != nil)
            }
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button { requestClose() } label: { Image(systemName: "xmark") }
                        .tint(.primary).accessibilityLabel("取消")
                }
                if !linkingRefund && template == nil {
                    ToolbarItem(placement:.topBarTrailing) { voiceToolbarButton }
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("完成") { commitSave(again:false) }.disabled(!canSave)
                    Button("收起") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .disabled(automatic != nil)
            .safeAreaInset(edge:.trailing,alignment:.top,spacing:0) {
                if sidePad && automatic == nil && !keyboard && !voice.active && padOpen {
                    bottomPad.frame(width:324).clipShape(RoundedRectangle(cornerRadius:20))
                        .padding(.trailing,16).padding(.top,44)
                }
            }
            .safeAreaInset(edge:.bottom,spacing:0) {
                if automatic != nil { autoBar }
                else if !keyboard && !voice.active && (!sidePad || !padOpen) { bottomPad }
            }
            .onGeometryChange(for:Bool.self) { $0.size.width >= 714 } action: { sidePad = $0 }
    }

    private var entryPage: some View {
        NavigationStack {
            entryControls
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
            .sheet(item:$batch,onDismiss:{ if finishedBatch { closing = true; clearDraft(); onSaved(); dismiss() } }) { list in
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
                CategoryPicker(kind: type, current: categoryId, recent: hidden ? [] : recent) { pickCategory($0) }
            }
            .alert("商户",isPresented:$editingMerchant) {
                TextField("商户名称",text:$merchantInput)
                Button("取消",role:.cancel) {}
                Button("确定") {
                    merchant = merchantInput.trimmingCharacters(in:.whitespacesAndNewlines)
                    suggest(merchant,for:type)
                }
            }
            .sheet(isPresented:$scan,onDismiss:finishScan) { scanner }
            .sheet(isPresented:$showPreferences) {
                NavigationStack {
                    HomePreferences().toolbar {
                        ToolbarItem(placement:.confirmationAction) { Button("完成") { showPreferences = false } }
                    }
                }
            }
            .sheet(isPresented:$showTemplates) { templateList }
            .sheet(item: $entryPicker) { picker in selectionSheet(picker).tint(entryTint) }
            .onChange(of:selectedAccountId) { if selectedAccountId == targetId { targetId = "" } }
            .onAppear { prepare() }
            .onChange(of: type) { _, newType in
                if !availableCategories.contains(where: { $0.id == categoryId }) {
                    categoryFixed = false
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
        .tint(entryTint)
    }

    private var timedEntry: some View {
        entryPage
            .interactiveDismissDisabled(voice.active || hasChanges || draftPrompt || draftError)
            .task(id:automatic?.id) { await self.awaitConfirmation() }
            .onChange(of:keyboard) { _,visible in if visible { automatic = nil } }
            .onChange(of:hidden) { _,_ in automatic = nil }
            .onChange(of:handsFree) { _,_ in automatic = nil }
    }

    private var draftEntry: some View {
        timedEntry
            .onChange(of:currentDraft) { _, value in
                if let pending = automatic, pending.draft != value { automatic = nil }
                guard baseline != nil && !closing && !draftPrompt && !draftError && managesDraft else { return }
                if hasChanges { persist(value) } else { clearDraft() }
            }
            .onChange(of:phase) {
                if phase != .active { automatic = nil }
                if phase == .background {
                    if voice.active { cancelVoice() }
                    if managesDraft && hasChanges && !closing && !draftPrompt && !draftError { persist(currentDraft) }
                }
            }
    }

    private var dictationEntry: some View {
        draftEntry
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in
                automatic = nil
                if voice.active { cancelVoice(); viewModel.problem = "录音中断，请重试。" }
            }
            .onDisappear { automatic = nil; voice.cancel(); resetAI() }
            .onChange(of:voice.completion) {
                sentence = voice.partial
                fillSentence(fromVoice:true)
            }
            .onChange(of:voice.error) {
                guard !voice.error.isEmpty else { return }
                if !voice.partial.isEmpty { sentence = voice.partial }
                assistantHint = voice.error
            }
            .onChange(of:merchant) { _,new in
                if !parsedSentence.isEmpty && (try? SpokenLedger.parse(SpokenLedger.instruction(parsedSentence).text).1) != new {
                    resetAI()
                    sentence = ""
                    parsedSentence = ""
                    assistantHint = ""
                }
            }
    }

    var body: some View {
        dictationEntry
            .sheet(item:$correction) { request in
                CorrectionReview(request:request) {
                    closing = true
                    clearDraft()
                    onSaved()
                    correction = nil
                    dismiss()
                }
            }
            .confirmationDialog("切换到\(isFamily ? "我的" : "家庭")账本继续识别？保存到家庭后家人可见。",isPresented:$switchBook,titleVisibility:.visible) {
                Button("切换并核对") {
                    clearDraft()
                    routed = true
                    viewModel.scope = isFamily ? .personal : .family
                    changeLedger(toFamily:!isFamily)
                    fillSentence()
                }
                Button("取消",role:.cancel) {}
            }
            .confirmationDialog("有一笔尚未完成的记账",isPresented:$draftPrompt,titleVisibility:.visible) {
                Button("继续填写") { restoreDraft() }
                Button("放弃草稿",role:.destructive) { savedDraft = nil; clearDraft() }
                Button("稍后再记",role:.cancel) { closing = true; dismiss() }
            }
            .confirmationDialog("这笔账还没有保存",isPresented:$discardPrompt,titleVisibility:.visible) {
                if managesDraft { Button("保留草稿") { if persist(currentDraft) { closing = true; dismiss() } } }
                Button("放弃",role:.destructive) { closing = true; clearDraft(); dismiss() }
                Button("继续填写",role:.cancel) {}
            }
            .alert("无法读取草稿，已保留原文件",isPresented:$draftError) {
                Button("关闭") { closing = true; dismiss() }
                Button("放弃草稿",role:.destructive) { clearDraft() }
            }
    }
    private var managesDraft:Bool { !routed && template == nil && !linkingRefund && spoken.isEmpty }
    private var draftKey:String {
        [DatabaseManager.shared.currentMemberId, initialScope.rawValue, preset.rawValue].joined(separator:"|")
    }
    private var currentDraft: EntryDraft {
        EntryDraft(family:isFamily,type:type,amount:amountString,category:categoryId,account:selectedAccountId,
                   target:targetId,fee:feeText,note:note,merchant:merchant,tag:eventTag,refund:refundId,
                   sentence:sentence,date:date,attachment:attachment,fixedCategory:categoryFixed,fixedAccount:accountFixed,
                   processed:parsedSentence)
    }
    private var hasChanges:Bool { baseline != nil && baseline != currentDraft && !closing && !writing }
    @discardableResult private func persist(_ draft:EntryDraft) -> Bool {
        do { try draft.write(draftKey); return true }
        catch { viewModel.problem = "草稿暂时无法保存，请核对设备存储空间。"; return false }
    }
    private func clearDraft() {
        guard managesDraft else { return }
        do { try EntryDraft.clear(draftKey) }
        catch { viewModel.problem = "无法清理旧草稿，请勿重复记账。" }
    }
    private func requestClose() {
        automatic = nil
        voice.cancel()
        if hasChanges { discardPrompt = true } else { closing = true; dismiss() }
    }
    private func restoreDraft() {
        guard let saved = savedDraft, initialScope.matches(family:saved.family) else { return }
        applyDraft(saved)
    }
    private func applyDraft(_ saved:EntryDraft) {
        changeLedger(toFamily:saved.family)
        type = saved.type
        amountString = saved.amount
        categoryId = saved.category
        categoryFixed = saved.fixedCategory
        accountFixed = saved.fixedAccount
        let ids = Set(viewModel.visibleAccounts.map(\.id))
        selectedAccountId = ids.contains(saved.account) ? saved.account : ""
        targetId = ids.contains(saved.target) ? saved.target : ""
        if selectedAccountId != saved.account || targetId != saved.target { viewModel.problem = "草稿中的账户已不可用，请重新选择。" }
        feeText = saved.fee
        note = saved.note
        merchant = saved.merchant
        eventTag = saved.tag
        date = min(saved.date,Date())
        attachment = saved.attachment
        sentence = saved.sentence
        parsedSentence = saved.processed ?? ""
        refundId = saved.refund
        showSentence = !sentence.isEmpty
        padOpen = !showSentence
        savedDraft = nil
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
        baseline = currentDraft
        if managesDraft {
            do {
                savedDraft = try EntryDraft.read(draftKey)
                draftPrompt = savedDraft != nil
            } catch { draftError = true }
        }
    }

    private func fillSentence(fromVoice:Bool = false) {
        resetAI()
        automatic = nil
        assistantHint = ""
        do {
            parsedSentence = ""
            let command = try SpokenLedger.instruction(sentence)
            let input = command.text
            let blank = template == nil && attachment == nil && amountString.isEmpty && merchant.isEmpty && eventTag.isEmpty && note.isEmpty && !linkingRefund && !draftPrompt
            if let (old,new) = command.correction {
                guard blank && !hidden else { throw LedgerError("请从空白记账页发起纠错，并先显示金额") }
                let matches = recent.filter { $0.amountCents == old && $0.paidByMemberId == DatabaseManager.shared.currentMemberId &&
                    !$0.needsReview && ($0.type == .expense || $0.type == .income) }.sorted { $0.updatedAt > $1.updatedAt }
                guard !matches.isEmpty else { throw LedgerError("当前账本最近 100 笔中没有匹配的本人收支，请在流水中核对") }
                correction = VoiceCorrection(rows:matches,amount:new)
                return
            }
            if let family = command.family, family != isFamily {
                guard blank && !routed && !(family && UserDefaults.standard.bool(forKey:"fc15_localOnly")) else {
                    throw LedgerError("请先切换到账本，再从空白记账页输入")
                }
                switchBook = true
                return
            }
            if let name = command.account {
                let matches = viewModel.visibleAccounts.filter { ($0.account.scope == .shared) == isFamily && $0.account.matchesSpokenAccount(name) }
                guard matches.count == 1,let match = matches.first else {
                    throw LedgerError("当前账本无法唯一匹配「\(name)」，请删去账户名，手动选择账户后再识别")
                }
                selectedAccountId = match.id
                accountFixed = true
            }
            if (try? SpokenLedger.parse(input)) == nil,
               input.components(separatedBy:CharacterSet(charactersIn:"，,；;、。\n")).filter({ !$0.trimmingCharacters(in:.whitespaces).isEmpty }).count > 1 {
                guard attachment == nil && amountString.isEmpty && note.isEmpty && merchant.isEmpty && eventTag.isEmpty else {
                    throw LedgerError("请先保存当前单笔内容，再使用多笔记账")
                }
                batch = try ParsedBatch(text:input,ledger:ledger,account:account)
                return
            }
            let (cents,label,when,income) = try SpokenLedger.parse(input)
            let kind:TransactionType = income ? .income : .expense
            if kind != type { categoryFixed = false }
            amountString = String(format:"%.2f",Double(cents) / 100)
            date = when
            type = kind
            merchant = label
            parsedSentence = sentence
            if !categoryFixed {
                categoryId = income ? (label.contains("工资") ? "salary" : "other_income") :
                    (SpokenLedger.suggestedCategory(label) ?? BillResolver.classifyCategoryNLP(merchant:label,note:""))
            }
            suggest(label,for:kind)
            if command.family == nil && command.account == nil && !routed && fromVoice && beganEmpty && handsFree && !hidden && phase == .active && !showCatalog && !showTemplates &&
                spoken.isEmpty && managesDraft && canSave && (account == nil || account?.scope == (isFamily ? .shared : .private)) &&
                SpokenLedger.handsFreeCandidate(input,confidence:voice.confidence) {
                countdown = 4
                automatic = VoiceConfirmation(draft:currentDraft)
            }
            if fromVoice && askAI && !hidden && !income && RemoteAIClassifier.isEnabled && !categoryFixed &&
                suggestionSource.isEmpty && SpokenLedger.suggestedCategory(label) == nil && safeLabel {
                refine()
            }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        } catch { assistantHint = error.localizedDescription }
    }

    private func refine() {
        guard safeLabel && !categoryFixed && suggestionSource.isEmpty && !classifying else { return }
        let text = merchant
        let old = categoryId
        let id = UUID()
        aiToken = id
        classifying = true
        Task {
            let (code,hint) = await RemoteAIClassifier.shared.classifyMerchant(merchant:text,channel:"一句话记账")
            guard aiToken == id else { return }
            classifying = false
            guard text == merchant, old == categoryId, type == .expense, !categoryFixed, suggestionSource.isEmpty else { return }
            if let code, code != old { aiCategory = code }
            assistantHint = hint
        }
    }

    private func changeLedger(toFamily value: Bool) {
        resetAI()
        assistantHint = ""
        isFamily = value
        beforeVoice = nil
        preselectRefund = false
        refundId = ""
        originals = []
        targetId = ""
        accountFixed = false
        selectRecentAccount()
        if !categoryFixed && (type == .expense || type == .income) {
            categoryId = CategoryPrefs.ordered(availableCategories,family:isFamily).first?.id ?? categoryId
            suggest(merchant,for:type)
        }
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
        resetAI()
        suggestionSource = categoryFixed ? "已手动选择" : ""
        guard kind == .expense || kind == .income else { return }
        let key = BillResolver.normalizeMerchantKey(name)
        if !categoryFixed, !key.isEmpty, let rule = try? DatabaseManager.shared.fetchMerchantRule(for:key),
           BillCategory.all.contains(where:{ $0.id == rule.categoryId && $0.type == kind }) {
            categoryId = rule.categoryId
            suggestionSource = "商户规则"
        }
        guard intelligent else { return }
        let hour = Calendar.current.component(.hour, from: date)
        let same = recent.filter { tx in
            guard tx.type == kind, !tx.needsReview, tx.paidByMemberId == DatabaseManager.shared.currentMemberId else { return false }
            if !key.isEmpty { return BillResolver.normalizeMerchantKey(tx.merchant) == key }
            return abs(Calendar.current.component(.hour, from: tx.occurredDate) - hour) <= 1
        }
        let groups = Dictionary(grouping: same, by: \.categoryId)
        guard let best = groups.values.max(by: { $0.count < $1.count }),
              best.count >= (key.isEmpty ? 3 : 1), let first = best.first else { return }
        if !categoryFixed && suggestionSource.isEmpty && !CategoryPrefs.list("hidden").contains(first.categoryId)
            && BillCategory.all.contains(where:{ $0.id == first.categoryId && $0.type == kind }) {
            categoryId = first.categoryId
            suggestionSource = "历史习惯"
        }
        if !accountFixed, let id = first.accountId, viewModel.visibleAccounts.contains(where: { $0.id == id && ($0.account.scope == .shared) == isFamily }),
           UserDefaults.standard.string(forKey: "fc_recent_account_" + ledger) != "" { selectedAccountId = id }
    }

    private func commitSave(again: Bool, checked: Bool = false) {
        guard canSave && (!duplicate || checked) else { return }
        if !checked && (type == .expense || type == .income) {
            do {
                let interval = DateInterval(start: date.addingTimeInterval(-600), end: date.addingTimeInterval(601))
                let rows = try DatabaseManager.shared.fetchTransactions(scope: isFamily ? .family : .personal, interval: interval)
                let key = BillResolver.normalizeMerchantKey(merchant)
                if rows.contains(where: { tx in
                    tx.type == type && tx.paidByMemberId == DatabaseManager.shared.currentMemberId &&
                    tx.amountCents == MoneyFormat.expressionCents(amountString) &&
                    tx.accountId == (selectedAccountId.isEmpty ? nil : selectedAccountId) &&
                    tx.categoryId == categoryId &&
                    BillResolver.normalizeMerchantKey(tx.merchant) == (key.isEmpty ? BillResolver.normalizeMerchantKey(BillCategory.find(categoryId).name) : key)
                }) {
                    saveAnother = again; duplicate = true; return
                }
            } catch { viewModel.problem = error.localizedDescription; return }
        }
        let acc = account
        let fee = feeText.isEmpty ? 0 : (MoneyFormat.parse(feeText.replacingOccurrences(of: ",", with: ".")) ?? -1)
        if type == .transfer && fee < 0 { viewModel.problem = "请填写有效手续费"; return }
        writing = true
        let recordID = UUID().uuidString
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
            date: date, recordID: recordID, attachment: attachment
        ) {
            resetAI()
            clearDraft()
            viewModel.announceEntries([recordID])
            attachment = nil
            beforeVoice = nil
            UserDefaults.standard.set(selectedAccountId, forKey: "fc_recent_account_" + ledger)
            if again {
                if !refundId.isEmpty { remaining[refundId,default:0] -= MoneyFormat.expressionCents(amountString) ?? 0 }
                let sameAccount = selectedAccountId
                amountString = ""
                showSentence = false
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
                selectedAccountId = sameAccount
                padOpen = true
                categoryFixed = false
                accountFixed = true
                parsedSentence = ""
                suggestionSource = ""
                baseline = currentDraft
                writing = false
            } else {
                closing = true
                onSaved()
                dismiss()
            }
        } else { writing = false }
    }
}
