import SwiftUI

struct AutomationGuideView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var nameInput: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("双机家庭同步（当前：直连模式）") {
                    HStack {
                        Circle()
                            .fill(viewModel.connectedPeersCount > 0 ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        Text(viewModel.peerStatusText)
                            .font(.subheadline)
                    }

                    HStack {
                        TextField("本机称呼（如：陈默 / 林夏）", text: $nameInput)
                        Button("保存") {
                            viewModel.updateMemberName(nameInput)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button(viewModel.connectedPeersCount > 0 ? "立即与配偶手机同步" : "搜索并连接配偶手机") {
                        viewModel.triggerManualPeerSync()
                    }
                }

                Section("快捷指令触发配置") {
                    Label("1. 新建快捷指令：截屏 -> 调用「家账 · 截屏自动记账」", systemImage: "1.circle.fill")
                    Label("2. 设置 -> 辅助功能 -> 触控 -> 轻点背面 -> 轻点两下 -> 绑定该快捷指令", systemImage: "2.circle.fill")
                    Label("3. 可选：同步绑定 iPhone 操作按钮或控制中心按钮", systemImage: "3.circle.fill")
                }

                Section("本地截屏识别测试") {
                    ForEach(SamplePaymentScreen.presets) { sample in
                        Button(sample.title) {
                            viewModel.simulateScreenshotParse(sample: sample)
                        }
                    }
                    if let status = viewModel.syncBannerText {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.teal)
                    }
                }

                Section("已记住的商户规则（本地优先）") {
                    if viewModel.merchantRules.isEmpty {
                        Text("在顶部确认卡片或账单里调整分类/账本后会自动记住")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.merchantRules) { rule in
                            HStack {
                                Text(rule.merchantKey)
                                Spacer()
                                Text(BillCategory.find(rule.categoryId).name)
                                    .foregroundStyle(.secondary)
                                Text(rule.defaultLedgerId == DatabaseManager.familyLedgerID ? "家庭" : "个人")
                                    .font(.caption)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(.teal)
                            }
                        }
                    }
                }
            }
            .navigationTitle("自动记账")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                nameInput = viewModel.memberName
            }
        }
    }
}
