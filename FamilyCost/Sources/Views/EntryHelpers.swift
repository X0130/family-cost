import SwiftUI

struct RefundOptions: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    let originals: [TransactionRecord]
    let remaining: [String:Int]
    let hidden: Bool
    @Binding var selection: String
    private var matches: [TransactionRecord] {
        let query = search.trimmingCharacters(in:.whitespaces)
        return originals.filter { tx in
            guard (remaining[tx.id] ?? 0) > 0 else { return false }
            let amount = hidden ? "" : MoneyFormat.yuan(fromCents:tx.amountCents)
            return query.isEmpty || [tx.merchant,tx.note,tx.paymentLabel,BillCategory.find(tx.categoryId).name,amount]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
    var body: some View {
        NavigationStack {
            List {
                Button {
                    selection = ""
                    dismiss()
                } label: { Label("不关联原单", systemImage:selection.isEmpty ? "checkmark.circle.fill" : "minus.circle") }
                Section("可退款消费 · 最近优先") {
                    let rows = matches
                    if rows.isEmpty { Text("没有可退款的匹配消费").foregroundStyle(.secondary) }
                    ForEach(rows) { row in
                        Button {
                            selection = row.id
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(row.merchant).font(.headline)
                                    Text(row.occurredDate.formatted(date:.numeric,time:.omitted) + " · " + row.paymentLabel)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("可退 " + MoneyFormat.display(remaining[row.id] ?? 0,hidden:hidden))
                                    .font(.subheadline.monospacedDigit())
                                if selection == row.id { Image(systemName:"checkmark").foregroundStyle(.tint) }
                            }.lineLimit(1).minimumScaleFactor(0.75).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("关联原消费").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .searchable(text:$search,placement:.navigationBarDrawer(displayMode:.always),prompt:"商户、分类、金额或备注")
        }
    }
}

struct FrequentEntryCategories: View {
    let rows: [TransactionRecord]
    let kind: TransactionType
    let selected: String
    let member: String
    let moment: Date
    let smart: Bool
    let pick: (String) -> Void
    private var items: [BillCategory] {
        let hidden = Set(CategoryPrefs.list("hidden"))
        let valid = Set(BillCategory.all.filter { $0.type == kind && !hidden.contains($0.id) }.map(\.id))
        var counts = [String:Int]()
        var order = [String]()
        let hour = Calendar.current.component(.hour,from:moment)
        if smart && kind == .expense {
            let meal = hour < 5 ? "night" : hour < 10 ? "breakfast" : hour < 15 ? "lunch" : hour < 17 ? "coffee" : hour < 21 ? "dinner" : "night"
            for key in ["dining." + meal,"transport","groceries","shopping"] where valid.contains(key) {
                order.append(key)
                counts[key] = key.hasPrefix("dining.") ? 6 : 0
            }
        }
        for row in rows where row.type == kind && row.paidByMemberId == member && !row.needsReview && valid.contains(row.categoryId) {
            if counts[row.categoryId] == nil { order.append(row.categoryId) }
            let delta = abs(Calendar.current.component(.hour,from:row.occurredDate) - hour)
            counts[row.categoryId,default:0] += smart && min(delta,24-delta) <= 1 ? 5 : 1
        }
        return order.sorted { counts[$0,default:0] > counts[$1,default:0] }.prefix(4).map { BillCategory.find($0) }
    }
    var body: some View {
        let recent = items
        if !recent.isEmpty {
            HStack(spacing:5) {
                ForEach(recent) { item in
                    let current = selected == item.id
                    Button { pick(item.id) } label: {
                        VStack(spacing:4) {
                            Image(systemName:item.symbol).foregroundStyle(item.tint)
                            Text(item.name).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth:.infinity,minHeight:52)
                        .background(current ? Color.accentColor.opacity(0.11) : Color.clear,in:RoundedRectangle(cornerRadius:12))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                }
            }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        }
    }
}
