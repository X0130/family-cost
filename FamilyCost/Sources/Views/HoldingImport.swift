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
                        HStack {
                            if reading {
                                ProgressView().controlSize(.small)
                                Text("正在识别持仓")
                            } else {
                                Label(lines.isEmpty ? "选择持仓截图" : "更换截图",systemImage:"photo")
                            }
                        }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                    }.disabled(reading || hidden)
                    if !message.isEmpty {
                        Label(message,systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    if lines.isEmpty {
                        Text("币种和数量需在同一行。只在本机识别，原图不会上传或存入账本。")
                    }
                }
                if !lines.isEmpty && !hidden {
                    Section {
                        ForEach($lines) { $line in
                            ImportBalanceRow(line:$line)
                        }
                    } header: { Text("核对持仓") }
                    footer: {
                        Text("只替换选中持仓的数量，其他持仓不变。" +
                             (shared ? "更改会同步给家人。" : "仅更新本机个人持仓。"))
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
                    if matches.isEmpty { message = "未识别到持仓，请换一张完整的余额截图。" }
                    else { prepare() }
                } catch { message = "无法识别，请换一张清晰的持仓截图。" }
            }
        }
    }
}

private struct ImportBalanceRow: View {
    @Binding var line: HoldingImportLine
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        VStack(alignment:.leading,spacing:4) {
            layout {
                Button { line.enabled.toggle() } label: {
                    HStack(spacing:8) {
                        Image(systemName:line.enabled ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(line.enabled ? accent : Color.secondary).font(.title3)
                        Text(line.kind.label).font(.body.weight(.medium)).foregroundStyle(.primary)
                    }.frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                 .accessibilityLabel((line.enabled ? "取消选择 " : "选择 ") + line.kind.label)
                 .accessibilityAddTraits(line.enabled ? .isSelected : [])
                HStack(spacing:5) {
                    TextField("数量",text:$line.units).keyboardType(.decimalPad)
                        .monospacedDigit().multilineTextAlignment(.trailing)
                        .onChange(of:line.units) { line.enabled = !line.unchanged }
                        .accessibilityLabel(line.kind.label + " 数量（" + line.kind.unit + "）")
                    Text(line.kind.unit).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if line.options.count > 1 {
                Picker("更新哪笔",selection:$line.chosen) {
                    Text("请选择").tag(nil as UUID?)
                    ForEach(Array(line.options.enumerated()),id:\.element.id) { index,item in
                        Text("\(index + 1) · \(item.title) · \(item.units) 枚").tag(Optional(item.id))
                    }
                }.pickerStyle(.menu)
            }
            if line.enabled && !line.canApply {
                Text(line.unchanged ? "数量未变，请取消勾选" : line.options.count > 1 && line.chosen == nil ? "请选择一笔持仓" : "数量需大于零，最多 8 位小数")
                    .font(.caption).foregroundStyle(.orange)
            } else if let item = line.original {
                Text(line.unchanged ? "数量未变" : "原持仓 " + item.units + " " + line.kind.unit)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:.trailing)
            } else if line.options.isEmpty && line.enabled {
                Text("新增持仓").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:.trailing)
            }
        }
    }
}
