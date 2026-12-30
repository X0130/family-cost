import SwiftUI

enum EntryPicker: String, Identifiable {
    case account, destination, time
    var id: String { rawValue }
}

struct EntryAccountIcon: View {
    let account: Account?
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 26

    var body: some View {
        let symbol = Image(systemName: account?.walletSymbol ?? "minus.circle")
        Group {
            if let account, let color = WalletColor.selected(account.id) {
                symbol.font(.caption.weight(.medium)).foregroundStyle(.white)
                    .frame(width: size, height: size).background(color, in: Circle())
            } else {
                symbol.font(.body).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct EntryAccountPicker: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let title: String
    let selected: String
    let excluding: String
    let required: Bool
    let choose: (String) -> Void

    private var rows: [AccountBalanceSummary] {
        WalletPrefs.sorted(model.visibleAccounts.filter { $0.id != excluding })
    }

    private var sheetHeight: CGFloat {
        let count = rows.count + (required ? 0 : 1)
        return CGFloat(max(310, 124 + 66 * min(6, count)))
    }

    var body: some View {
        NavigationStack {
            List {
                if rows.isEmpty && required {
                    ContentUnavailableView("没有可选账户", systemImage: "wallet.bifold",
                        description: Text("转账需要两个不同的账户，请先在账户页添加。"))
                        .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(rows) { row in
                        option(row.account)
                    }
                    if !required { option(nil) }
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 12, for: .scrollContent)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.tint(.primary)
                }
            }
        }
        .presentationDetents([.height(sheetHeight), .large])
        .presentationDragIndicator(.visible)
    }

    private func option(_ account: Account?) -> some View {
        let id = account?.id ?? ""
        let checked = id == selected
        return Button {
            choose(id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                EntryAccountIcon(account: account)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account?.name ?? "不关联账户")
                        .font(.body.weight(.medium))
                    if let account {
                        Text((account.scope == .shared ? "家庭" : "我的") + " · " + account.typeLabel)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if checked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3).foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

enum EntryDateLabel {
    static func string(_ date: Date, now: Date = Date(), full: Bool = false) -> String {
        let cal = Calendar.current
        let time = date.formatted(.dateTime.hour().minute())
        if !full {
            if cal.isDate(date, inSameDayAs: now) { return "今天  " + time }
            if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
               cal.isDate(date, inSameDayAs: yesterday) { return "昨天  " + time }
        }
        let style = Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN"))
        let showYear = full || !cal.isDate(date, equalTo: now, toGranularity: .year)
        let day = date.formatted(showYear ? style.year() : style)
        return day + "  " + time
    }
}

struct EntryTimePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pending: Date
    private let choose: (Date) -> Void
    private let shortcuts = ["今天", "昨天", "前天"]

    init(date: Date, choose: @escaping (Date) -> Void) {
        _pending = State(initialValue: min(date, Date()))
        self.choose = choose
    }

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { _ in
                let now = Date()
                ScrollView {
                    VStack(spacing: 14) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7),
                                                  count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 7) {
                            ForEach(shortcuts.indices, id: \.self) { index in
                                dayButton(index, now: now)
                            }
                            Button {
                                pending = Date()
                            } label: {
                                Text("现在")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }.buttonStyle(.plain)
                        }
                        .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
                        VStack(spacing: 0) {
                            Text(EntryDateLabel.string(pending, full: true))
                                .font(.headline.monospacedDigit()).padding(.vertical, 14)
                            Divider().padding(.horizontal)
                            DatePicker("交易时间", selection: $pending, in: ...now,
                                       displayedComponents: [.date, .hourAndMinute])
                                .datePickerStyle(.wheel).labelsHidden()
                                .frame(maxWidth: .infinity)
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 20))
                    }.padding(.horizontal, 12).padding(.vertical, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("选择时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.tint(.primary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { choose(min(pending, Date())); dismiss() }
                }
            }
        }
        .presentationDetents([.height(430), .large])
        .presentationDragIndicator(.visible)
    }

    private func dayButton(_ index: Int, now: Date) -> some View {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: -index, to: now) ?? now
        let current = cal.isDate(pending, inSameDayAs: day)
        return Button {
            let time = cal.date(bySettingHour: cal.component(.hour, from: pending),
                                minute: cal.component(.minute, from: pending), second: 0, of: day)
            pending = min(time ?? day, now)
        } label: {
            Text(shortcuts[index])
                .fontWeight(current ? .semibold : .regular)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    if current { Capsule().fill(.tint).opacity(0.16) }
                    else { Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground)) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
