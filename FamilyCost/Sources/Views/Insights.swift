import SwiftUI

struct AskLedger: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var input = ""
    @State private var answer: SpokenLedger.Answer?
    @State private var scope: ViewScope = .all
    @State private var question = ""
    @State private var failure = ""
    @State private var followup = ""
    @State private var trail: [String] = []
    @State private var loading = false
    @State private var interpreting = false
    @State private var consent = false
    @State private var queryHint = ""
    let initial: String
    private var asksWhy: Bool {
        ["为什么","怎么","变化","分析","原因","多花","少花"].contains(where:question.contains) &&
        ["上月","上个月","这个月","本月","月度"].contains(where:question.contains)
    }
    var body: some View {
        NavigationStack {
            List {
                if model.scope == .all {
                Picker("范围", selection: $scope) {
                    ForEach(ViewScope.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                }
                Section {
                    TextField("上周打车花了多少？", text: $input, axis: .vertical).lineLimit(1...3)
                    HStack {
                        if RemoteAIClassifier.isEnabled {
                            Button(interpreting ? "解析中…" : "用千问解析") { consent = true }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("本机查账") { submit() }.buttonStyle(.borderedProminent)
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || interpreting || loading)
                    if !queryHint.isEmpty { Text(queryHint).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("默认查本月，金额在本机汇总。")
                }
                if asksWhy { MonthlyComparison(scope:scope,month:Date()) }
                if loading { ProgressView() }
                if !failure.isEmpty { Text(failure).foregroundStyle(.secondary) }
                if let answer {
                    Section(question) {
                        Text(answer.title).font(.footnote).foregroundStyle(.secondary)
                        if answer.rows.isEmpty {
                            Text("没有匹配的记录，试试更短的关键词。")
                        } else {
                            Text(MoneyFormat.display(answer.cents, hidden: hidden)).font(.largeTitle.bold().monospacedDigit())
                            if !hidden && scope != .personal {
                                AnswerMembers(rows:answer.rows)
                            }
                            NavigationLink("查看 \(answer.rows.count) 笔账单") { BillList(title: "查询结果", records: answer.rows) }
                        }
                    }
                }
                if let answer, !answer.rows.isEmpty, !hidden, !loading {
                    Section("在结果中追问") {
                        HStack {
                            TextField("其中外卖占多少", text: $followup)
                            Button("追问") {
                                var text = followup
                                for word in ["其中","这里面","占多少","占比","多少","花了","钱","？","?","的","呢"," "] {
                                    text = text.replacingOccurrences(of: word, with: "")
                                }
                                if !text.isEmpty { trail.append(text); followup = "" }
                            }.buttonStyle(.bordered)
                        }
                        if !trail.isEmpty {
                            let matches = answer.rows.filter { row in
                                let fields = [row.merchant, row.note, row.eventTag, row.paidByName, row.paymentLabel, BillCategory.find(row.costCategory).name].joined(separator: " ")
                                return trail.allSatisfy { fields.localizedCaseInsensitiveContains($0) }
                            }
                            let subtotal = matches.reduce(0) { $0 + ($1.type == .income ? $1.amountCents : $1.netCost) }
                            Text(trail.joined(separator: " → ")).font(.caption).foregroundStyle(.secondary)
                            Text(MoneyFormat.yuan(fromCents: subtotal)).font(.title2.monospacedDigit())
                            if answer.cents > 0 {
                                Text(String(format: "占原查询结果 %.1f%%", Double(subtotal) * 100 / Double(answer.cents)))
                            }
                            NavigationLink("查看 \(matches.count) 笔") { BillList(title: "追问结果", records: matches) }
                            Button("返回上一层") { if !trail.isEmpty { trail.removeLast() } }
                        }
                    }
                }
                if question.isEmpty && !loading {
                    Section("常用查询") {
                        ForEach(["这个月外卖花了多少钱","上个月餐饮花了多少","今年收入多少","这个月比上个月多花在哪"], id: \.self) { value in
                            Button { input = value; question = value } label: {
                                HStack {
                                    Text(value).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName:"arrow.up.left").font(.footnote).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .confirmationDialog("只将输入的这句话交给千问提取查询条件。请勿填写隐私信息。不会附带账单，可能消耗百炼额度。", isPresented: $consent, titleVisibility: .visible) {
                Button("发送问题") {
                    let text = input
                    interpreting = true
                    queryHint = ""
                    Task {
                        defer { interpreting = false }
                        do {
                            let result = try await RemoteAIClassifier.shared.interpret(text)
                            guard input == text else { return }
                            input = result
                            queryHint = "已提取查询条件，请核对后点「本机查账」。"
                        } catch { queryHint = error.localizedDescription }
                    }
                }
            }
            .navigationTitle("问账本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if let message = model.undoToastMessage { UndoBanner(message: message).padding(.horizontal) }
            }
            .ledgerAlert(model)
        }
        .onAppear { scope = model.scope; input = initial; question = initial }
        .task(id: "\(scope.rawValue)-\(question)-\(model.dataRevision)") {
            let text = question
            let ledger = scope
            guard !text.isEmpty && !asksWhy else { loading = false; answer = nil; failure = ""; return }
            loading = true
            answer = nil
            failure = ""
            do {
                let value = try await Task.detached { try SpokenLedger.query(text, scope: ledger) }.value
                if !Task.isCancelled { answer = value }
            } catch { if !Task.isCancelled { failure = error.localizedDescription; answer = nil } }
            if !Task.isCancelled { loading = false }
        }
        .onChange(of: scope) { answer = nil; trail = []; followup = "" }
        .onChange(of: question) { trail = []; followup = "" }
        .onChange(of: input) { if input != question { answer = nil; question = "" } }
    }
    private func submit() { question = input.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct MonthlyReview: View {
    let rows: [TransactionRecord]
    let previous: Int?
    let currentMonth: Bool
    @AppStorage("fc_hide_amounts") private var hidden = false
    @AppStorage("fc_alert_amount") private var threshold = 1000
    @State private var explanation = ""
    @State private var requesting = false
    @State private var confirm = false

    private var categories: [(key: String, value: Int)] {
        Dictionary(grouping: rows, by: \.costCategory).mapValues { group in group.reduce(0) { $0 + $1.netCost } }
            .filter { $0.value > 0 }.sorted { $0.value > $1.value }
    }

    var body: some View {
        let net = rows.reduce(0) { $0 + $1.netCost }
        let flagged = rows.filter { $0.type == .expense && $0.amountCents >= threshold * 100 }
        let leaders = categories
        Section(currentMonth ? "本月回顾" : "月度回顾") {
            if hidden {
                Label("显示金额后查看分析", systemImage: "eye.slash").foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Text("记下第一笔后生成月报").foregroundStyle(.secondary)
            } else {
                if let top = leaders.first {
                    LabeledContent("支出最多 · " + BillCategory.find(top.key).name,value:MoneyFormat.ledgerAmount(top.value))
                }
                if let previous {
                    LabeledContent(currentMonth ? "较上月同期" : "较上月",value: net == previous ? "持平" : MoneyFormat.yuan(fromCents:net-previous,signed:true))
                }
                if let peak = rows.filter({ $0.type == .expense }).max(by: { $0.amountCents < $1.amountCents }) {
                    LabeledContent("最大一笔 · " + peak.merchant,value:MoneyFormat.ledgerAmount(peak.amountCents))
                }
                if !flagged.isEmpty {
                    NavigationLink(value: BillBreakdown.large(threshold)) {
                        LabeledContent("大额支出",value:"\(flagged.count) 笔")
                    }
                }
                DisclosureGroup("大额提醒 · 单笔满 \(threshold) 元") {
                    Stepper("调整到 \(threshold) 元", value: $threshold, in: 100...100000, step: 100)
                }
                if !leaders.isEmpty && RemoteAIClassifier.isEnabled {
                    Button { confirm = true } label: {
                        Label(requesting ? "正在分析…" : "用千问分析分类占比", systemImage: "chart.pie")
                    }.disabled(requesting)
                    if !explanation.isEmpty { Text(explanation).font(.subheadline) }
                }
            }
        }
        .confirmationDialog("仅发送排名靠前的分类和占比，不发送流水、金额、姓名或备注。可能消耗百炼额度。", isPresented: $confirm, titleVisibility: .visible) {
            Button("生成解读") {
                requesting = true
                let total = max(1,leaders.reduce(0) { $0 + $1.value })
                let percentages = Dictionary(uniqueKeysWithValues: leaders.prefix(5).map { ($0.key,Int(Double($0.value) * 100 / Double(total))) })
                Task {
                    explanation = await RemoteAIClassifier.shared.review(shares: percentages)
                    requesting = false
                }
            }
        }
    }
}

struct FamilyShares: View {
    let rows: [TransactionRecord]
    @AppStorage("fc_hide_amounts") private var hidden = false

    var body: some View {
        let members = Dictionary(grouping: rows.filter { $0.isFamilyBill && $0.netCost != 0 }, by: \.paidByMemberId)
        let amounts = members.mapValues { $0.reduce(0) { $0 + $1.netCost } }
        let total = amounts.values.reduce(0) { $0 + max(0,$1) }
        if !members.isEmpty {
            Section("家庭支出分担") {
                ForEach(members.keys.sorted(), id: \.self) { id in
                    let name = members[id]?.first?.paidByName ?? "家人"
                    let amount = amounts[id] ?? 0
                    NavigationLink(value: BillBreakdown.familyMember(id, name)) {
                        HStack {
                            MemberAvatar(member: id, name: name)
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(name)
                                    Spacer()
                                    Text(MoneyFormat.display(amount, hidden: hidden)).monospacedDigit()
                                }
                                if !hidden && total > 0 && amount >= 0 {
                                    HStack {
                                        ProgressView(value: Double(amount) / Double(total))
                                        Text((Double(amount) / Double(total)).formatted(.percent.precision(.fractionLength(0))))
                                            .font(.caption.monospacedDigit())
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct AnswerMembers: View {
    let rows: [TransactionRecord]
    var body: some View {
        let members = Dictionary(grouping:rows,by:\.paidByMemberId)
        let amounts = members.mapValues { list in list.reduce(0) { $0 + ($1.type == .income ? $1.amountCents : $1.netCost) } }
        if members.count > 1 {
            ForEach(members.keys.sorted(by:{ amounts[$0,default:0] > amounts[$1,default:0] }),id:\.self) { key in
                LabeledContent(members[key]?.first?.paidByName ?? "家人",value:MoneyFormat.yuan(fromCents:amounts[key,default:0]))
            }
        }
    }
}
