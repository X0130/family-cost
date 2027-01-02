import SwiftUI
import Charts

struct CashFlowChart: View {
    @AppStorage("fc15_mask_names") private var maskNames = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection: CashFlowSeries.Point.ID?
    @State private var detail: TransactionRecord?
    @State private var zoom: CashFlowWindow?
    @GestureState private var pinch: CashFlowWindow? = nil
    private let records: [TransactionRecord]
    @Binding private var summarize: Bool
    private let summaryScale: CashFlowSeries.Scale?
    private let range: DateInterval
    private let series: CashFlowSeries

    init(records: [TransactionRecord], range: DateInterval, summaryScale: CashFlowSeries.Scale?,
         summarize: Binding<Bool>) {
        self.records = records
        self.range = range
        self.summaryScale = summaryScale
        self._summarize = summarize
        let scale: CashFlowSeries.Scale = summarize.wrappedValue ? (summaryScale ?? .transaction) : .transaction
        let entries = records.map { row in
            CashFlowSeries.Entry(id: row.id, date: row.occurredDate,
                                 income: row.type == .income ? row.amountCents : nil,
                                 netCost: row.netCost)
        }
        series = CashFlowSeries(entries: entries, range: range, scale: scale)
    }

    private var full: CashFlowWindow { CashFlowWindow(total: series.points.count) }

    private var window: CashFlowWindow {
        let candidate = pinch ?? zoom ?? full
        return candidate.last <= series.points.count ? candidate : full
    }

    private var selected: CashFlowSeries.Point? {
        guard !series.points.isEmpty else { return nil }
        let visible = window
        let points = series.points[(visible.first - 1)..<visible.last]
        return points.first { $0.id == selection } ?? points.last { $0.count > 0 } ?? points.last
    }

    private func commit(_ next: CashFlowWindow) {
        guard next.count > 0, next.last <= series.points.count else { return }
        zoom = next == full ? nil : next
        if let active = series.points.first(where: { $0.id == selection }),
           (next.first...next.last).contains(active.position) { return }
        selection = series.points[(next.first - 1)..<next.last].last { $0.count > 0 }?.id
    }

    private func magnified(_ value: MagnifyGesture.Value) -> CashFlowWindow {
        (zoom ?? full).zoom(by: Double(value.magnification), anchor: Double(value.startAnchor.x),
                            total: series.points.count)
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = magnified(value) }
            .onEnded { value in commit(magnified(value)) }
    }

    private func axisLabel(_ point: CashFlowSeries.Point) -> String {
        switch point.id {
        case .bill:
            return "第\(point.position)笔"
        case .bucket(let start):
            let calendar = Calendar.current
            let month = calendar.component(.month, from: start)
            if series.scale == .month {
                if calendar.isDate(range.start, equalTo: range.end.addingTimeInterval(-1), toGranularity: .year) {
                    return "\(month)月"
                }
                return start.formatted(.dateTime.year(.twoDigits).month(.defaultDigits))
            }
            let day = calendar.component(.day, from: start)
            if calendar.isDate(range.start, equalTo: range.end.addingTimeInterval(-1), toGranularity: .month) {
                return "\(day)日"
            }
            return "\(month)/\(day)"
        }
    }

    private var ticks: [Double] {
        let count = window.count
        let start = Double(window.first)
        guard count > 1 else { return [start] }
        let steps = min(count - 1, typeSize.isAccessibilitySize ? 1 : (count > 99 ? 2 : 3))
        return (0...steps).map { start + (Double($0 * (count - 1)) / Double(steps)).rounded() }
    }

    var body: some View {
        Section {
            if let point = selected {
                VStack(alignment: .leading, spacing: 14) {
                    if series.scale == .transaction && series.points.count > 1 {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                legend.fixedSize()
                                Spacer(minLength: 0)
                                billControls(point).fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                legend
                                billControls(point).frame(maxWidth: .infinity)
                            }
                        }
                    } else {
                        legend
                    }
                    plot(point)
                    if window != full {
                        zoomControls
                    }
                }
                .padding(.vertical, 6)
                readout(point)
            } else {
                Text("这段时间暂无收支").font(.subheadline).foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("收支折线图 · \(series.transactionCount) 笔")
                Spacer(minLength: 8)
                if let summaryScale, selected != nil {
                    Menu {
                        Picker("图表显示", selection: $summarize) {
                            Text("逐笔").tag(false)
                            Text(summaryScale.rawValue + "汇总").tag(true)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(series.scale.rawValue)
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                        .foregroundStyle(LedgerPalette.pine)
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("图表显示")
                    .accessibilityValue(series.scale.rawValue)
                }
            }
        }
        .onChange(of: series.scale) { _, _ in selection = nil; zoom = nil }
        .onChange(of: series.points.count) { _, _ in zoom = nil }
        .listRowBackground(LedgerPalette.panel)
        .sheet(item: $detail) { bill in
            BillPager(bill, in: records.reversed().filter { $0.type == .income || $0.netCost != 0 })
                .environment(\.cashFlowBreakdown, true)
        }
    }

    private var zoomControls: some View {
        let lower = series.points[window.first - 1]
        let upper = series.points[window.last - 1]
        let caption = lower.id == upper.id ? axisLabel(lower) : axisLabel(lower) + " – " + axisLabel(upper)
        return HStack {
            Text(caption).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("还原") { commit(full) }
                .buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("显示整个时间范围")
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Circle().fill(LedgerPalette.outflow).frame(width: 8, height: 8)
                Text("净支出")
            }
            HStack(spacing: 5) {
                Rectangle().fill(LedgerPalette.pine).frame(width: 8, height: 8)
                Text("收入")
            }
        }
        .font(.subheadline)
    }

    private func billControls(_ point: CashFlowSeries.Point) -> some View {
        HStack(spacing: 0) {
            Button { move(from: point, by: -1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(point.position == 1).accessibilityLabel("上一笔")
            Text("\(point.position) / \(series.points.count)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityLabel("共\(series.points.count)笔，第\(point.position)笔")
            Button { move(from: point, by: 1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(point.position == series.points.count).accessibilityLabel("下一笔")
        }.buttonStyle(.plain)
    }

    private func move(from point: CashFlowSeries.Point, by step: Int) {
        guard let target = series.point(at: Double(point.position + step)) else { return }
        let next = window.revealing(target.position, total: series.points.count)
        zoom = next == full ? nil : next
        selection = target.id
    }

    private func plot(_ current: CashFlowSeries.Point) -> some View {
        let visible = window
        let count = visible.count
        let size: CGFloat = count > 80 ? 4 : (count > 18 ? 12 : 28)
        return Chart {
            RuleMark(x: .value("位置", Double(current.position)))
                .foregroundStyle(Color.secondary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            ForEach(series.points[(visible.first - 1)..<visible.last]) { point in
                let x = Double(point.position)
                if let cents = point.netCost {
                    let value = Double(cents) / 100
                    LineMark(x: .value("位置", x), y: .value("元", value), series: .value("收支", "净支出"))
                        .foregroundStyle(LedgerPalette.outflow)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                    PointMark(x: .value("位置", x), y: .value("元", value))
                        .foregroundStyle(LedgerPalette.outflow)
                        .symbolSize(point.id == current.id ? 76 : size)
                }
                if let cents = point.income {
                    let value = Double(cents) / 100
                    LineMark(x: .value("位置", x), y: .value("元", value), series: .value("收支", "收入"))
                        .foregroundStyle(LedgerPalette.pine)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    PointMark(x: .value("位置", x), y: .value("元", value))
                        .foregroundStyle(LedgerPalette.pine)
                        .symbol(.square)
                        .symbolSize(point.id == current.id ? 52 : size * 0.7)
                }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: (Double(visible.first) - 0.5)...(Double(visible.last) + 0.5))
        .chartXAxis {
            AxisMarks(values: ticks) { tick in
                if let number = tick.as(Double.self), let point = series.point(at: number) {
                    AxisValueLabel { Text(axisLabel(point)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .chartXSelection(value: Binding<Double?>(
            get: { Double(current.position) },
            set: { x in
                // Keep the last inspected point available after lifting the finger.
                if pinch == nil, let x, let point = series.point(at: x),
                   (visible.first...visible.last).contains(point.position) { selection = point.id }
            }
        ))
        .frame(height: typeSize.isAccessibilitySize ? 218 : 166)
        .simultaneousGesture(magnify)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("收支折线图")
        .accessibilityAction(named: "放大区间") {
            let anchor = (Double(current.position - visible.first) + 0.5) / Double(count)
            let next = visible.zoom(by: 2, anchor: anchor, total: series.points.count)
            commit(next.revealing(current.position, total: series.points.count))
        }
        .accessibilityAction(named: "缩小区间") {
            commit(visible.zoom(by: 0.5, anchor: 0.5, total: series.points.count))
        }
        .accessibilityValue(spokenValue(current))
        .accessibilityHint("上下轻扫切换数据点，在下方查看明细")
        .accessibilityAdjustableAction { direction in
            move(from: current, by: direction == .increment ? 1 : -1)
        }
    }

    private func spokenValue(_ point: CashFlowSeries.Point) -> String {
        var parts = [axisLabel(point)]
        if let cost = point.netCost { parts.append("净支出" + MoneyFormat.ledgerAmount(cost)) }
        if let income = point.income { parts.append("收入" + MoneyFormat.ledgerAmount(income)) }
        return parts.joined(separator: "，")
    }

    @ViewBuilder private func readout(_ point: CashFlowSeries.Point) -> some View {
        switch point.id {
        case .bill(let id):
            if let bill = records.first(where: { $0.id == id }) {
                Button { detail = bill } label: {
                    HStack(spacing: 8) {
                        billLabel(bill)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看这笔账单")
            }
        case .bucket(let start):
            let byDay = series.scale == .day
            let title = byDay ? start.formatted(.dateTime.year().month().day()) : start.formatted(.dateTime.year().month())
            if point.count > 0, let bucket = Calendar.current.dateInterval(of: byDay ? .day : .month, for: start),
               let included = bucket.intersection(with: range) {
                NavigationLink(value: BillBreakdown.cashFlow(included, title)) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(title) · \(point.count) 笔").font(.subheadline.weight(.medium))
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) { bucketAmounts(point) }.fixedSize()
                            VStack(alignment: .leading, spacing: 4) { bucketAmounts(point) }
                        }.font(.footnote.monospacedDigit())
                    }
                }
            } else {
                Text(title + " · 暂无收支").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func bucketAmounts(_ point: CashFlowSeries.Point) -> some View {
        Text("净支出 " + MoneyFormat.ledgerAmount(point.netCost ?? 0)).foregroundStyle(LedgerPalette.outflow)
        Text("收入 " + MoneyFormat.ledgerAmount(point.income ?? 0)).foregroundStyle(LedgerPalette.pine)
    }

    private func billTime(_ date: Date) -> String {
        let last = range.end.addingTimeInterval(-1)
        let calendar = Calendar.current
        if calendar.isDate(range.start, inSameDayAs: last) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDate(range.start, equalTo: last, toGranularity: .year) {
            return date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
        }
        return date.formatted(date: .numeric, time: .shortened)
    }

    private func billLabel(_ bill: TransactionRecord) -> some View {
        let category = BillCategory.find(bill.costCategory).name
        let title = maskNames || bill.merchant.isEmpty ? category : bill.merchant
        let kind = bill.type == .transfer ? "手续费" : bill.type == .refund ? "退款" : bill.type == .income ? "收入" : "支出"
        let amount = bill.type == .transfer ? bill.feeCents : bill.amountCents
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).lineLimit(2)
                Text("\(billTime(bill.occurredDate)) · \(kind)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(MoneyFormat.ledgerAmount(amount))
                .font(.body.weight(.semibold).monospacedDigit())
                .foregroundStyle(bill.type == .income ? LedgerPalette.pine : LedgerPalette.outflow)
                .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
        }
        .frame(minHeight: 44)
    }
}
