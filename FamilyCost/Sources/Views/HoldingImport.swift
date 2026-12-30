import SwiftUI
import PhotosUI

struct HoldingImport: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc15_holdings") private var local = Data()
    @AppStorage("fc_hide_amounts") private var hidden = false
    @State private var photo: PhotosPickerItem?
    @State private var shared: Bool
    @State private var matches: [HoldingScan.Match] = []
    @State private var lines: [HoldingImportLine] = []
    @State private var snapshot: [Holding] = []
    @State private var reading = false
    @State private var message = ""
    let onSaved: (Int,Bool) -> Void

    init(scope:ViewScope,onSaved:@escaping (Int,Bool) -> Void) {
        _shared = State(initialValue:scope == .family)
        self.onSaved = onSaved
    }
    private var edits:[HoldingEdit] { lines.compactMap(\.edit) }
    private var ready:Bool {
        !hidden && !reading && !edits.isEmpty && lines.allSatisfy { !$0.enabled || $0.canApply }
    }
    private func prepare() {
        let portfolio = PortfolioRows(scope:shared ? .family : .personal,privateData:local,goals:model.savingsGoals)
        lines = []
        guard !portfolio.incomplete else { message = "当前账本有持仓读取失败，请先检查。"; return }
        snapshot = portfolio.items
        lines = matches.map { HoldingImportLine(match:$0,items:snapshot) }
        if !matches.isEmpty { message = "" }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.scope == .all {
                        Picker("更新账本",selection:$shared) {
                            Text("我的").tag(false)
                            Text("家庭").tag(true)
                        }.pickerStyle(.segmented)
                        .onChange(of:shared) { prepare() }
                    } else {
                        LabeledContent("更新账本",value:shared ? "家庭" : "我的")
                    }
                    PhotosPicker(selection:$photo,matching:.images,preferredItemEncoding:.current) {
                        Label(lines.isEmpty ? "选择持仓截图" : "重新选择截图",systemImage:"photo.on.rectangle")
                            .frame(maxWidth:.infinity,minHeight:40)
                    }.disabled(reading || hidden)
                    if reading { ProgressView("正在本机识别持仓…") }
                    if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.orange) }
                } footer: {
                    Text("选择包含币种和数量的余额列表。仅在设备上识别，原图不会上传或存入账本。")
                }
                if !lines.isEmpty && !hidden {
                    Section {
                        ForEach($lines) { $line in
                            ImportBalanceRow(line:$line)
                        }
                    } header: { Text("核对持仓 · " + String(lines.count) + " 项") }
                    footer: {
                        Text("按截图数量替换，未选中或未识别的持仓保持原样。不同账本需分别导入。" +
                             (shared ? "确认后所选持仓会同步给家人。" : "仅更新本机个人持仓。"))
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("截图更新持仓").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(edits.isEmpty ? "更新" : "更新 \(edits.count) 项") {
                        guard ready else { return }
                        let changes = edits
                        do {
                            try model.applyPositions(changes,shared:shared,expected:snapshot)
                            onSaved(changes.count,shared)
                            dismiss()
                        } catch { message = error.localizedDescription }
                    }.disabled(!ready)
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("收起") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .task(id:photo) {
                guard let photo else { return }
                reading = true
                lines = []
                matches = []
                message = ""
                defer { reading = false; self.photo = nil }
                do {
                    guard let raw = try await photo.loadTransferable(type:Data.self) else { throw LedgerError("读取失败") }
                    let result = try await Task.detached(priority:.userInitiated) { try HoldingVision.recognize(raw) }.value
                    guard !Task.isCancelled else { return }
                    matches = result
                    if matches.isEmpty { message = "未找到清晰的币种和同一行的数量，请使用原始余额截图。" }
                    else { prepare() }
                } catch { message = "无法识别，请换一张清晰的持仓截图。" }
            }
        }
    }
}

private struct ImportBalanceRow: View {
    @Binding var line: HoldingImportLine
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Button { line.enabled.toggle() } label: {
                    Image(systemName:line.enabled ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(line.enabled ? Color.teal : Color.secondary)
                        .font(.title2).frame(width:40,height:44)
                }.buttonStyle(.borderless)
                 .accessibilityLabel((line.enabled ? "取消选择 " : "选择 ") + line.kind.label)
                InvestmentIcon(kind:line.kind,size:23)
                Text(line.kind.label).font(.headline)
                Spacer(minLength:4)
                TextField("数量",text:$line.units).keyboardType(.decimalPad)
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .onChange(of:line.units) { line.enabled = !line.unchanged }
                    .accessibilityLabel(line.kind.label + " 数量")
            }
            if line.options.count > 1 {
                Picker("更新哪笔",selection:$line.chosen) {
                    Text("请选择").tag(nil as UUID?)
                    ForEach(Array(line.options.enumerated()),id:\.element.id) { index,item in
                        Text("\(index + 1) · \(item.title) · \(item.units) 枚").tag(Optional(item.id))
                    }
                }.pickerStyle(.menu)
            }
            if let item = line.original {
                Text(line.unchanged ? "与现有数量一致" : "原持仓 " + item.units + " 枚")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else if line.options.isEmpty {
                Text("新增持仓").font(.caption).foregroundStyle(.teal)
            }
            if line.enabled && !line.canApply {
                Text(line.unchanged ? "数量未变，请取消勾选" : line.options.count > 1 && line.chosen == nil ? "请选择一笔持仓" : "数量需大于零，最多 8 位小数")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}
