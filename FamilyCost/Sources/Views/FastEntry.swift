import SwiftUI

// The same neutral keypad is used for quick entry and inline amount changes.
struct CashPadBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        let dark = scheme == .dark
        LinearGradient(colors: dark
            ? [Color(red:0.12,green:0.13,blue:0.16),Color(red:0.075,green:0.085,blue:0.10)]
            : [Color(red:0.91,green:0.925,blue:0.95),Color(red:0.855,green:0.875,blue:0.91)],
            startPoint:.top,endPoint:.bottom)
        .ignoresSafeArea(edges:.bottom)
    }
}

struct CashPad: View {
    @Environment(\.colorScheme) private var scheme
    private var dark:Bool { scheme == .dark }
    private var digit:Color { dark ? Color(red:0.24,green:0.26,blue:0.30) : Color(red:0.98,green:0.99,blue:1) }
    private var command:Color { dark ? Color(red:0.29,green:0.33,blue:0.40) : Color(red:0.81,green:0.85,blue:0.91) }
    @AppStorage("fc_theme_v13") private var theme = 0
    private var confirm: Color { HomeLayout.tint(theme,dark:dark) }
    private func ink(_ key:String) -> Color {
        if key == "完成" { return dark ? .black : .white }
        if Int(key) != nil || key == "." { return dark ? .white : Color(red:0.09,green:0.14,blue:0.26) }
        return dark ? Color(red:0.85,green:0.90,blue:1) : Color(red:0.18,green:0.26,blue:0.39)
    }

    @Binding var text: String
    let enabled: Bool
    var again: (() -> Void)?
    let save: () -> Void
    @State private var tick = 0
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    private var gap:CGFloat { verticalSize == .compact || horizontalSize == .compact && UIScreen.main.bounds.height <= 700 ? 4 : 7 }
    private var keys: [String] { ["7","8","9","⌫","4","5","6","+","1","2","3","−",".","0",again == nil ? "清空" : "再记一笔","完成"] }
    var body: some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:gap),count:4),spacing:gap) {
            ForEach(keys,id:\.self) { key in
                let final = key == "完成"
                let action = final || key == "再记一笔"
                let fill = final ? confirm : (Int(key) != nil || key == "." ? digit : command)
                Button { press(key) } label: {
                    Text(key).font(key.count > 2 ? .subheadline.weight(.semibold) : key.count > 1 ? .headline : .title2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
                        .frame(maxWidth:.infinity,minHeight:gap == 4 ? 44 : 48)
                        .foregroundStyle(ink(key))
                        .background(fill,in:RoundedRectangle(cornerRadius:14,style:.continuous))
                        .opacity(action && !enabled ? 0.58 : 1)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(action && !enabled)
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
        let pages = (list.count + 7) / 8
        TabView {
            ForEach(0..<pages,id:\.self) { index in
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:4),spacing:6) {
                    ForEach(Array(list.dropFirst(index*8).prefix(8))) { item in
                        let picked = item.id == selected
                        Button { selected = item.id } label: {
                            VStack(spacing:4) {
                                Image(systemName:item.symbol).font(.title3).foregroundStyle(picked ? Color.white : item.tint)
                                Text(item.name).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                            }.frame(maxWidth:.infinity,minHeight:55)
                            .foregroundStyle(picked ? Color.white : Color.primary)
                            .background(picked ? Color.accentColor : Color(.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:14))
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal,2).padding(.bottom,26)
            }
        }.tabViewStyle(.page(indexDisplayMode:.automatic)).indexViewStyle(.page(backgroundDisplayMode:.always))
            .frame(height:150).id(type.rawValue + String(family))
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
        VStack(spacing:16) {
            HStack { Button("取消") { dismiss() }; Spacer(); Text("修改金额").font(.headline); Spacer(); Button("清空") { input = "" } }
            Text(input.isEmpty ? "¥ 0.00" : "¥ " + input).font(.largeTitle.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.4)
            if input.contains("+") || input.contains("-") { Text("合计 " + MoneyFormat.yuan(fromCents:cents)) }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red).font(.caption) }
            CashPad(text:$input,enabled:cents > 0) {
                var draft = original
                draft.amountCents = cents
                if submit(draft) { dismiss() } else { failure = "金额未更新，请核对已关联退款或重新打开账单" }
            }
        }.padding().background { CashPadBackdrop() }.presentationDetents([.medium,.large])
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
                }
                ForEach(batch.rows) { row in
                    Button {
                        if !skip.insert(row.id).inserted { skip.remove(row.id) }
                    } label: {
                        HStack {
                            Image(systemName:skip.contains(row.id) ? "circle" : "checkmark.circle.fill")
                            VStack(alignment:.leading) {
                                Text(row.merchant)
                                Text(BillCategory.find(row.categoryId).name + " · " + row.occurredDate.formatted(date:.abbreviated,time:.omitted)).font(.caption)
                            }
                            Spacer()
                            Text(row.amountLabel(hidden:MoneyFormat.isHidden))
                        }
                    }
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
            }.navigationTitle("核对多笔收支").toolbar { Button("返回") { dismiss() } }
        }
    }
}
