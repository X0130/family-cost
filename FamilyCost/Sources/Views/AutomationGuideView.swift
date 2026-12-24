import SwiftUI
import UIKit

struct AutomationGuideView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var nameInput: String = ""
    @State private var provider: RemoteSyncProvider = .customHTTP
    @State private var endpointURL: String = ""
    @State private var apiKey: String = ""
    @State private var familyCode: String = ""
    @State private var copiedHint: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section("家庭云同步（4G/5G 移动网络）") {
                    HStack {
                        Circle()
                            .fill(viewModel.remoteConnected ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        Text(viewModel.remoteStatusText)
                            .font(.subheadline)
                    }

                    HStack {
                        TextField("本机称呼（如：陈默 / 林夏）", text: $nameInput)
                        Button("保存") {
                            viewModel.updateMemberName(nameInput)
                        }
                        .buttonStyle(.bordered)
                    }

                    Picker("同步服务", selection: $provider) {
                        ForEach(RemoteSyncProvider.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }

                    TextField(
                        provider == .supabase
                            ? "Supabase URL（如 https://xxx.supabase.co）"
                            : "NAS HTTPS 地址（如 https://xxx.ts.net）",
                        text: $endpointURL
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                    TextField(
                        provider == .supabase ? "Supabase Anon Key（必填）" : "API Key（可选）",
                        text: $apiKey
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    HStack {
                        TextField("家庭同步口令（两部手机填同一个）", text: $familyCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button("随机") {
                            familyCode = RemoteCloudSyncManager.generateFamilyCode()
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 12) {
                        Button("保存并立即同步") {
                            viewModel.updateMemberName(nameInput)
                            let cfg = RemoteSyncConfig(
                                provider: provider,
                                endpointURL: endpointURL,
                                apiKey: apiKey,
                                familyCode: familyCode
                            )
                            viewModel.saveRemoteConfigAndSync(cfg)
                        }
                        .buttonStyle(.borderedProminent)

                        if !familyCode.isEmpty {
                            Button(copiedHint ? "已复制" : "复制口令") {
                                UIPasteboard.general.string = familyCode
                                copiedHint = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedHint = false
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Section("零操作无感通道（推荐优先配置）") {
                    Label("银行短信：快捷指令 -> 自动化 -> 信息（含“消费/支出/扣款”）-> 立即运行 ->「银行短信/邮件无感记账」", systemImage: "message.badge.filled.fill")
                    Label("动账邮件：快捷指令 -> 自动化 -> 电子邮件（银行消费提醒）-> 立即运行 ->「银行短信/邮件无感记账」", systemImage: "envelope.badge.fill")
                    Label("Apple Pay：快捷指令 -> 自动化 -> 交易 -> 立即运行 ->「Apple Pay 无感记账」", systemImage: "wave.3.right.circle.fill")
                }

                Section("微信/支付宝零钱与小票兜底（轻点背面）") {
                    Label("1. 新建快捷指令：截屏 -> 调用「家账 · 截屏自动记账」（支持支付页/外卖订单/纸质小票）", systemImage: "1.circle.fill")
                    Label("2. 设置 -> 辅助功能 -> 触控 -> 轻点背面 -> 轻点两下 -> 绑定该快捷指令", systemImage: "2.circle.fill")
                    Label("3. 识别后可在顶部横幅直接一键换分类、补备注、切家庭/个人", systemImage: "3.circle.fill")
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
                let cfg = RemoteCloudSyncManager.shared.loadConfig()
                provider = cfg.provider
                endpointURL = cfg.endpointURL
                apiKey = cfg.apiKey
                familyCode = cfg.familyCode
            }
        }
    }
}
