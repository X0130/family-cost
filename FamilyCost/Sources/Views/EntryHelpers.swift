import SwiftUI

struct EntryReviewLine: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let detail: String
    let amount: String

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                             : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).lineLimit(stacked ? nil : 2)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(stacked ? nil : 2)
            }
            if !stacked { Spacer(minLength: 0) }
            Text(amount).font(.body.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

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
                } label: {
                    HStack {
                        Text("不关联原单")
                        Spacer()
                        if selection.isEmpty { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selection.isEmpty ? .isSelected : [])
                Section("可退款的消费") {
                    let rows = matches
                    if rows.isEmpty {
                        Text(search.isEmpty ? "暂无可退款的消费" : "没有符合条件的消费").foregroundStyle(.secondary)
                    }
                    ForEach(rows) { row in
                        Button {
                            selection = row.id
                            dismiss()
                        } label: {
                            HStack {
                                EntryReviewLine(title: row.merchant,
                                    detail: row.occurredDate.formatted(date: .numeric, time: .omitted) + " · " + row.paymentLabel,
                                    amount: "可退 " + MoneyFormat.display(remaining[row.id] ?? 0, hidden: hidden))
                                if selection == row.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(selection == row.id ? .isSelected : [])
                    }
                }
            }
            .navigationTitle("关联原消费").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .searchable(text:$search,placement:.navigationBarDrawer(displayMode:.always),
                        prompt: hidden ? "商户、分类或备注" : "商户、分类、金额或备注")
        }
    }
}

struct EntryCategoryShortcut: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: BillCategory
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 4) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: item.symbol).font(.body)
                        .foregroundStyle(selected ? accent : LedgerPalette.category(item).ink)
                }
                Text(item.name)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.78))
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .minimumScaleFactor(0.7).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(selected ? accent.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(accent, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct FrequentEntryCategories: View {
    @Environment(\.dynamicTypeSize) private var typeSize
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
            let columns = min(typeSize.isAccessibilitySize ? 2 : 4, recent.count)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
                ForEach(recent) { item in
                    EntryCategoryShortcut(item: item, selected: selected == item.id) { pick(item.id) }
                }
            }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        }
    }
}
