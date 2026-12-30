import SwiftUI

// The same neutral keypad is used for quick entry and inline amount changes.
struct CashPadBackdrop: View {
    var body:some View {
        Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .bottom)
    }
}

struct CashKeyStyle: ButtonStyle {
    enum Kind {
        case digit, command, save
    }
    let kind: Kind
    @Environment(\.self) private var environment

    private var fill: Color {
        guard environment.isEnabled else { return Color(uiColor: .systemGray5) }
        switch kind {
        case .digit: return Color(uiColor: .secondarySystemGroupedBackground)
        case .command: return Color(uiColor: .systemGray4)
        case .save: return environment.ledgerAccent
        }
    }

    private var ink: Color {
        guard environment.isEnabled else { return Color.primary.opacity(0.65) }
        guard case .save = kind else { return .primary }
        // Compare black and white text against the user's actual theme color.
        let rgb = environment.ledgerAccent.resolve(in: environment)
        let luminance = 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        return luminance > 0.179 ? .black : .white
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(ink)
            .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct CashPad: View {
    private func keyKind(_ key: String) -> CashKeyStyle.Kind {
        if key == "完成" { return .save }
        return Int(key) != nil || key == "." ? .digit : .command
    }

    @Binding var text: String
    let enabled: Bool
    var again: (() -> Void)?
    var roomy = false
    let save: () -> Void
    @State private var tick = 0
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    private var gap:CGFloat { verticalSize == .compact || horizontalSize == .compact && UIScreen.main.bounds.height <= 700 ? 4 : 7 }
    private var keys: [String] { ["7","8","9","⌫","4","5","6","+","1","2","3","−",".","0",again == nil ? "清空" : "再记一笔","完成"] }
    var body: some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:gap),count:4),spacing:gap) {
            ForEach(keys,id:\.self) { key in
                let action = key == "完成" || key == "再记一笔"
                Button { press(key) } label: {
                    Text(key).font(key.count > 2 ? .subheadline.weight(.semibold) : key.count > 1 ? .headline : .title2.weight(.medium))
                        .lineLimit(key == "再记一笔" ? 2 : 1).minimumScaleFactor(0.72)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth:.infinity,minHeight:gap == 4 ? 44 : (roomy ? 64 : 48))
                }.buttonStyle(CashKeyStyle(kind: keyKind(key))).disabled(action && !enabled)
                .buttonRepeatBehavior(key == "⌫" ? .enabled : .disabled)
                .accessibilityLabel(key == "⌫" ? "退格" : key)
            }
        }.sensoryFeedback(.selection,trigger:tick)
    }
    private func press(_ key: String) {
        if key == "完成" { save(); return }
        if key == "再记一笔" { again?(); return }
        tick += 1
        if key == "清空" { text = ""; return }
        if key == "⌫" { if !text.isEmpty { text.removeLast() }; return }
        guard text.count < 48 else { return }
        if key == "+" || key == "−" {
            guard !text.isEmpty else { return }
            if text.last == "-" || text.last == "+" { text.removeLast() }
            if text.last == "." { text.append("0") }
            if MoneyFormat.expressionCents(text) != nil { text.append(key == "+" ? "+" : "-") }
            return
        }
        let term = String(text.reversed().prefix { $0 != "+" && $0 != "-" }.reversed())
        if key == "." {
            if !term.contains(".") { text += term.isEmpty ? "0." : "." }
        } else if let dot = term.firstIndex(of:".") {
            if term[dot...].count < 3 { text += key }
        } else if term.count < 10 {
            if term == "0" { text.removeLast() }
            text += key
        }
    }
}

struct CategoryPages: View {
    let type: TransactionType
    let family: Bool
    let recent: [TransactionRecord]
    @Binding var selected: String
    @AppStorage("fc15_revision") private var revision = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var rowHeight: CGFloat = 56
    private var items: [BillCategory] {
        let _ = revision
        let initial = BillCategory.common(for:type,recent:recent)
        var seen = Set<String>()
        let source = (initial + BillCategory.all).filter { $0.type == type && seen.insert($0.id).inserted }
        let list = CategoryPrefs.ordered(source,family:family)
        return list
    }
    var body: some View {
        let list = items
        let columns = typeSize.isAccessibilitySize ? 2 : 4
        let pageSize = columns * 2
        let pages = (list.count + pageSize - 1) / pageSize
        TabView {
            ForEach(0..<pages,id:\.self) { index in
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:columns),spacing:6) {
                    ForEach(Array(list.dropFirst(index * pageSize).prefix(pageSize))) { item in
                        EntryCategoryShortcut(item: item, selected: item.id == selected) { selected = item.id }
                    }
                }.padding(.horizontal,2).padding(.bottom,26)
            }
        }.tabViewStyle(.page(indexDisplayMode:.automatic)).indexViewStyle(.page(backgroundDisplayMode:.always))
            .frame(height: max(rowHeight, 52) * 2 + 36).id(type.rawValue + String(family))
            .sensoryFeedback(.selection,trigger:selected)
    }
}

struct BillNumberEditor: View {
    let original: TransactionRecord
    let submit: (TransactionRecord) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var failure = ""
    private var cents: Int { MoneyFormat.expressionCents(input) ?? 0 }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let amount = input.isEmpty ? "0.00" : MoneyFormat.groupedExpression(input)
                    Text("¥ " + amount)
                        .font(amount.count > 16 ? .title3.weight(.semibold) : .system(.largeTitle, design: .rounded, weight: .semibold))
                        .monospacedDigit().lineLimit(amount.count > 16 ? nil : 1).minimumScaleFactor(0.4)
                    if (input.contains("+") || input.contains("-")), let total = MoneyFormat.expressionCents(input) {
                        Text("合计 " + MoneyFormat.yuan(fromCents: total)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if !failure.isEmpty { Text(failure).foregroundStyle(.red).font(.footnote) }
                    CashPad(text:$input,enabled:cents > 0) {
                        var draft = original
                        draft.amountCents = cents
                        if submit(draft) { dismiss() } else { failure = "金额未更新，请核对已关联退款或重新打开账单" }
                    }
                }.padding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .background { CashPadBackdrop() }
            .navigationTitle("修改金额").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.tint(.primary) }
            }
        }.presentationDetents([.medium,.large])
            .presentationDragIndicator(.visible)
    }
}

struct ParsedBatch: Identifiable {
    let id = UUID()
    let rows: [TransactionRecord]
    init(text: String, ledger: String, account: Account?) throws {
        let db = DatabaseManager.shared
        let stamp = Int64(Date().timeIntervalSince1970)
        let parts = try SpokenLedger.batch(text)
        rows = try parts.enumerated().map { i, entry in
            let (amount,name,date,income) = entry
            let rule = try db.fetchMerchantRule(for: BillResolver.normalizeMerchantKey(name))
            let code = income ? "other_income" : (rule?.categoryId ?? SpokenLedger.suggestedCategory(name) ?? "other_expense")
            return TransactionRecord(id:UUID().uuidString,ledgerId:ledger,accountId:account?.id,targetAccountId:nil,
                type:income ? .income : .expense,amountCents:amount,categoryId:code,merchant:name,note:"",
                occurredAt:Int64(date.timeIntervalSince1970),paidByMemberId:db.currentMemberId,paidByName:db.currentMemberName,
                paymentLabel:account?.name ?? "手动记账",fingerprint:"spoken_\(stamp)_\(i)_\(amount)",
                isDeleted:false,movedOutOfFamilyAt:nil,eventTag:"",partnerAckBy:"",partnerComment:"",needsReview:false,updatedAt:stamp)
        }
    }
}

struct BatchPreview: View {
    @Environment(\.ledgerAccent) private var accent
    let batch: ParsedBatch
    let finished: () -> Void
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var skip = Set<String>()
    @State private var errorText = ""
    @State private var busy = false
    var body: some View {
        let selected = batch.rows.filter { !skip.contains($0.id) }
        NavigationStack {
            List {
                if let first = batch.rows.first {
                    Text((first.isFamilyBill ? "家庭账本 · 家人可见" : "我的账本") + " · " + first.paymentLabel)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                ForEach(batch.rows) { row in
                    let included = !skip.contains(row.id)
                    Button {
                        if !skip.insert(row.id).inserted { skip.remove(row.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(included ? accent : Color.secondary).accessibilityHidden(true)
                            EntryReviewLine(title: row.merchant,
                                detail: BillCategory.find(row.categoryId).name + " · " + row.occurredDate.formatted(date: .abbreviated, time: .omitted),
                                amount: row.amountLabel(hidden: MoneyFormat.isHidden))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(included ? .isSelected : [])
                }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
                Button("确认记入 \(selected.count) 笔") {
                    guard !busy else { return }
                    busy = true
                    do {
                        _ = try DatabaseManager.shared.insertBatch(selected)
                        model.reload()
                        model.announceEntries(selected.map(\.id))
                        if selected.first?.isFamilyBill == true { model.triggerRemoteSync(reason:"多笔记账") }
                        dismiss()
                        finished()
                    } catch { errorText = error.localizedDescription; busy = false }
                }.disabled(busy || selected.isEmpty)
            }.navigationTitle("核对收支").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() }.tint(.primary) } }
        }
    }
}
