import AppIntents
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct BackupJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ShortcutSelfCheckResult: Identifiable {
    let id = UUID()
    let title: String
    let passed: Bool
    let detail: String
}

struct AutomationGuideView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.openURL) private var openURL

    @State private var includeSyncSettings = false
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var showCSVImporter: Bool = false
    @State private var exportDocument: BackupJSONDocument = BackupJSONDocument(data: Data())
    @State private var backupMessage: String?
    @State private var csvReportMessage: String?
    @State private var showShortcutWizard: Bool = false

    @AppStorage("fc_hide_amounts") private var hideAmounts: Bool = false
    @State private var faceIDEnabled: Bool = AppLockManager.shared.isLockEnabled
    @State private var autoNotifyEnabled: Bool = AutoNotifyPreference.isEnabled
    @State private var notifyHint: String?
    @AppStorage("shortcut_icloud_link") private var savedShortcutURL: String = "https://www.icloud.com/shortcuts/a3aedddf07dd46398c426a7e22ebbb09"
    @AppStorage("shortcut_sms_icloud_link") private var savedSMSShortcutURL: String = "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4"

    var body: some View {
        NavigationStack {
            List {
                // 1. Clean 1-row Cloud Sync Summary (sensitive URL/Key/Code tucked inside CloudSyncSettingsView)
                Section {
                    NavigationLink {
                        CloudSyncSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill((viewModel.remoteConnected ? Color.teal : Color.orange).opacity(0.14))
                                    .frame(width: 40, height: 40)
                                Image(systemName: viewModel.remoteConnected ? "icloud.fill" : "icloud.slash")
                                    .foregroundStyle(viewModel.remoteConnected ? Color.teal : Color.orange)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("家庭云同步")
                                        .font(.subheadline.weight(.semibold))
                                    Text(viewModel.memberName)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                        .foregroundStyle(Color.teal)
                                }
                                Text(viewModel.remoteStatusText)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Button {
                        viewModel.triggerRemoteSync(reason: "手动同步")
                    } label: {
                        Label("立即同步家庭账本", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(.teal)
                } header: {
                    Text("我的家庭")
                }

                // 1.5 Privacy & Lightweight Auto-Record Notification
                Section("隐私与提醒") {
                    Toggle("面容 ID 解锁保护", isOn: $faceIDEnabled)
                        .onChange(of: faceIDEnabled) { _, newValue in
                            AppLockManager.shared.isLockEnabled = newValue
                        }

                    Toggle("隐藏页面金额（¥****）", isOn: $hideAmounts)

                    Toggle("短信自动入账轻量通知", isOn: $autoNotifyEnabled)
                        .onChange(of: autoNotifyEnabled) { _, newValue in
                            AutoNotifyPreference.requestPermissionAndEnable(newValue) { granted in
                                autoNotifyEnabled = granted
                                notifyHint = newValue && !granted ? "请在系统设置 -> 通知 -> FamilyCost 中允许通知" : nil
                            }
                        }

                    if let notifyHint {
                        Text(notifyHint)
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    } else {
                        Text("开启通知后，后台静默记账完成会弹出简短横幅（仅含商户与金额，绝不显示卡号或余额）。")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }
                }

                // 2. Built-in One-Tap Apple Shortcuts Installer & Self-Check
                Section("自动记账与快捷指令") {
                    Button {
                        let target = savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalStr = target.hasPrefix("https://") ? target : "https://www.icloud.com/shortcuts/a3aedddf07dd46398c426a7e22ebbb09"
                        if let url = URL(string: finalStr) {
                            openURL(url)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "icloud.and.arrow.down.fill")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .frame(width: 36, height: 36)
                                .background(Color.teal, in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一键安装「截屏自动记账」快捷指令")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Text("已内置官方预配动作，点一下直接添加（再绑定轻点背面即可）")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.teal)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)

                    Button {
                        let target = savedSMSShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalStr = target.hasPrefix("https://") ? target : "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4"
                        if let url = URL(string: finalStr) {
                            openURL(url)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "message.badge.filled.fill")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .frame(width: 36, height: 36)
                                .background(Color.green, in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一键安装「银行短信自动记账」快捷指令")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Text("已内置你的短信自动化链接，点一下直接添加（收到即直接入账）")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.green)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showShortcutWizard = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "wand.and.stars")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .frame(width: 36, height: 36)
                                .background(Color.teal, in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("招行短信无感引导 · 链接管理与引擎自检")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Text("查看 95555 短信无感步骤、替换自定义链接或运行 4 项引擎自检")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)

                    ShortcutsLink()
                        .shortcutsLinkStyle(.automatic)
                }

                // 3. Monthly Official WeChat / Alipay CSV Reconciler
                Section("月末官方账单查漏去重（微信 / 支付宝 CSV）") {
                    Text("自动记账偶尔漏单时，导入微信或支付宝导出的 CSV 账单，按北京时间解析，支持 GBK/UTF-8 编码，相同订单自动跳过，疑似重复或转账信息不全的记录暂不计入余额。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    Button {
                        showCSVImporter = true
                    } label: {
                        Label("导入微信 / 支付宝 CSV 查漏补录", systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.teal)

                    if let csvReportMessage {
                        Text(csvReportMessage)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }

                // 4. Backup & Restore
                Section("数据安全与换机备份") {
                    Toggle("导入和导出时包含同步配置", isOn: $includeSyncSettings)
                    Text(includeSyncSettings ? "JSON 包含明文同步口令和密钥，请妥善保管。只恢复自己的备份。" : "默认只备份账本数据，导入时保留本机同步设置。").font(.caption)
                    Button {
                        if let data = try? DatabaseManager.shared.exportFullBackupData(includeSyncSettings: includeSyncSettings) {
                            exportDocument = BackupJSONDocument(data: data)
                            showExporter = true
                        } else {
                            backupMessage = "生成备份失败"
                        }
                    } label: {
                        Label("备份全部数据到「文件 / iCloud Drive」", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label("从备份文件一键恢复", systemImage: "square.and.arrow.down")
                    }

                    if let msg = backupMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }

                // 5. Local Merchant Rules
                Section("已记住的商户规则（\(viewModel.merchantRules.count) 条）") {
                    if viewModel.merchantRules.isEmpty {
                        Text("修改任意账单的分类或家庭/个人归属后会自动记住")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(viewModel.merchantRules) { rule in
                            HStack {
                                Text(rule.merchantKey)
                                Spacer()
                                Text(BillCategory.find(rule.categoryId).name)
                                    .foregroundStyle(Color.secondary)
                                Text(rule.defaultLedgerId == DatabaseManager.familyLedgerID ? "家庭" : "个人")
                                    .font(.caption)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(Color.teal)
                            }
                        }
                    }
                }
            }
            .contentMargins(.bottom, 108, for: .scrollContent)
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showShortcutWizard) {
                OneTapShortcutSetupSheet(savedShortcutURL: $savedShortcutURL, savedSMSShortcutURL: $savedSMSShortcutURL)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "FamilyCost完整备份"
            ) { result in
                switch result {
                case .success:
                    backupMessage = "已导出账本备份，请妥善保管"
                case .failure(let err):
                    backupMessage = "导出失败：\(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showCSVImporter,
                allowedContentTypes: [.commaSeparatedText, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let granted = url.startAccessingSecurityScopedResource()
                    Task { @MainActor in
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let report = try await viewModel.importBillCSV(data: data)
                        csvReportMessage = "\(report.sourceName)：共解析 \(report.totalRows) 笔 · 自动去重跳过 \(report.skippedDuplicates) 笔 · 新增记录 \(report.importedCount) 笔（含待确认 \(report.reviewCount) 笔）"
                    } catch {
                        csvReportMessage = "导入失败：\(error.localizedDescription)"
                    }
                    }
                case .failure(let err):
                    csvReportMessage = "选择文件失败：\(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let stats = try DatabaseManager.shared.importFullBackupData(data, restoreSettings: includeSyncSettings)
                        viewModel.reload()
                        if !includeSyncSettings { viewModel.triggerRemoteSync(reason: "恢复备份后同步") }
                        backupMessage = "已恢复 \(stats.txCount) 笔账单与 \(stats.accountCount) 个账户"
                    } catch {
                        backupMessage = "恢复失败：\(error.localizedDescription)"
                    }
                case .failure(let err):
                    backupMessage = "选择文件失败：\(err.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - Hidden Secondary Page for Sensitive Cloud Sync Configuration

private struct CloudSyncSettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var nameInput: String = ""
    @State private var syncMode: SyncTransportMode = .hybrid
    @State private var provider: RemoteSyncProvider = .customHTTP
    @State private var endpointURL: String = ""
    @State private var apiKey: String = ""
    @State private var familyCode: String = ""
    @State private var revealSecrets: Bool = false
    @State private var copiedHint: Bool = false
    @State private var aiEnabled: Bool = RemoteAIClassifier.isEnabled
    @State private var aiTestStatus: String?

    var body: some View {
        Form {
            Section("同步方式与连接状态") {
                Picker("同步模式", selection: $syncMode) {
                    ForEach(SyncTransportMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.remoteConnected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(viewModel.remoteStatusText)
                        .font(.subheadline)
                }
                TextField("本机称呼（如：陈默 / 林夏）", text: $nameInput)
            }

            if syncMode.usesLocalWifi {
                Section("同 Wi-Fi / 局域网自动同步") {
                    Text("两部手机连入同一个 Wi-Fi（或开启蓝牙靠近）时，自动加密发现并秒级同步家庭账本、共享账户与存钱罐，无需 NAS 或公网。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Button("立即搜索同一 Wi-Fi 下的配偶手机") {
                        MultipeerSyncManager.shared.restartDiscovery()
                    }
                    .tint(.teal)
                }
            }

            if syncMode.usesNAS {
            Section {
                Picker("同步服务", selection: $provider) {
                    ForEach(RemoteSyncProvider.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }

                if revealSecrets {
                    TextField(
                        provider == .supabase
                            ? "Supabase URL"
                            : "NAS HTTPS 地址（如 https://xxx.ts.net）",
                        text: $endpointURL
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                    TextField("API Key / Anon Key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("家庭同步口令", text: $familyCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } else {
                    HStack {
                        Text("NAS 地址")
                            .foregroundStyle(Color.secondary)
                        Spacer()
                        Text(endpointURL.isEmpty ? "未填写" : "••••••••")
                            .foregroundStyle(Color.secondary)
                    }
                    HStack {
                        Text("API Key")
                            .foregroundStyle(Color.secondary)
                        Spacer()
                        Text(apiKey.isEmpty ? "未填写" : "••••••••")
                            .foregroundStyle(Color.secondary)
                    }
                    HStack {
                        Text("家庭口令")
                            .foregroundStyle(Color.secondary)
                        Spacer()
                        Text(familyCode.isEmpty ? "未填写" : "••••••••")
                            .foregroundStyle(Color.secondary)
                    }
                }

                Toggle("显示明文配置信息", isOn: $revealSecrets)
            } header: {
                Text("私有云 NAS 连接参数（默认隐藏）")
            }
            }

            Section {
                Toggle("通义千问 AI 脱敏自动分类", isOn: $aiEnabled)
                    .onChange(of: aiEnabled) { _, newValue in
                        RemoteAIClassifier.isEnabled = newValue
                    }
                Text("本地规则先 0 秒直接入账；仅对未命中的陌生商户发送「商户名 + 支付渠道」到你家极空间 /v1/ai/classify，绝不上传金额、卡号、余额或短信原文。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                Button("测试通义千问 AI 分类（样例：途虎养车）") {
                    aiTestStatus = "正在请求极空间 /v1/ai/classify..."
                    Task {
                        let (_, detail) = await RemoteAIClassifier.shared.classifyMerchant(merchant: "途虎养车", channel: "微信支付")
                        await MainActor.run { aiTestStatus = detail }
                    }
                }
                .tint(.teal)
                if let aiTestStatus {
                    Text(aiTestStatus)
                        .font(.caption)
                        .foregroundStyle(Color.teal)
                }
            } header: {
                Text("通义千问 AI 智能分类（可随时关闭）")
            }

            Section {
                if syncMode.usesNAS {
                    HStack(spacing: 12) {
                        Button("生成随机口令") {
                            familyCode = RemoteCloudSyncManager.generateFamilyCode()
                            revealSecrets = true
                        }
                        .buttonStyle(.bordered)

                        if !familyCode.isEmpty {
                            Button(copiedHint ? "已复制口令" : "复制口令发给配偶") {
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

                Button {
                    viewModel.updateMemberName(nameInput)
                    let cfg = RemoteSyncConfig(
                        syncMode: syncMode,
                        provider: provider,
                        endpointURL: endpointURL,
                        apiKey: apiKey,
                        familyCode: familyCode
                    )
                    viewModel.saveRemoteConfigAndSync(cfg)
                    dismiss()
                } label: {
                    Text("保存并立即同步")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }
        }
        .contentMargins(.bottom, 120, for: .scrollContent)
        .navigationTitle("云同步配置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    viewModel.updateMemberName(nameInput)
                    let cfg = RemoteSyncConfig(
                        syncMode: syncMode,
                        provider: provider,
                        endpointURL: endpointURL,
                        apiKey: apiKey,
                        familyCode: familyCode
                    )
                    viewModel.saveRemoteConfigAndSync(cfg)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .onAppear {
            nameInput = viewModel.memberName
            let cfg = RemoteCloudSyncManager.shared.loadConfig()
            syncMode = cfg.syncMode
            provider = cfg.provider
            endpointURL = cfg.endpointURL
            apiKey = cfg.apiKey
            familyCode = cfg.familyCode
            // Automatically show plain text only if not configured yet
            revealSecrets = !cfg.isConfigured
        }
    }
}

// MARK: - Honest Working Shortcuts Setup & Self-Check Sheet

private struct OneTapShortcutSetupSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Binding var savedShortcutURL: String
    @Binding var savedSMSShortcutURL: String

    @AppStorage("step_backtap_done") private var stepBackTapDone = false
    @AppStorage("step_sms_done") private var stepSmsDone = false
    @AppStorage("step_applepay_done") private var stepApplePayDone = false

    @State private var selfCheckResults: [ShortcutSelfCheckResult] = []
    @State private var smsLogs: [SMSDebugLogEntry] = []
    @State private var hintText: String?

    private var hasValidIcloudLink: Bool {
        savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("https://www.icloud.com/shortcuts/")
    }

    var body: some View {
        NavigationStack {
            List {
                if hasValidIcloudLink {
                    Section("已就绪 · 真正一键导入（含全部预填动作）") {
                        Button {
                            if let url = URL(string: savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                openURL(url)
                            }
                        } label: {
                            Label("一键安装「截屏自动记账」快捷指令", systemImage: "icloud.and.arrow.down.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)

                        Button {
                            let target = savedSMSShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let url = URL(string: target.hasPrefix("https://") ? target : "https://www.icloud.com/shortcuts/3f7d0ea6150b4964b0e98fcd76bb50c4") {
                                openURL(url)
                            }
                        } label: {
                            Label("一键安装「银行短信自动记账」快捷指令", systemImage: "message.badge.filled.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    }
                }

                Section("为什么不能直接塞动作 & 正确的一键共享法") {
                    Text("苹果系统限制：App 不能直接往空白快捷指令里写入动作，只有通过「iCloud 快捷指令链接」才能真正一键导入全部预填动作。")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("只需在第一台手机建一次（2 个动作，约 20 秒）：")
                            .font(.caption.weight(.semibold))
                        Text("① 打开系统「快捷指令」点 + -> 搜索添加「截屏」")
                            .font(.caption)
                        Text("② 再搜索添加「FamilyCost · 截屏自动记账」-> 把「支付截图」参数选为上一步的「截屏」")
                            .font(.caption)
                        Text("③ 点底部「共享 -> 拷贝 iCloud 链接」贴进下方并保存，另一台手机经 NAS 同步后即可直接点按钮一键装好！")
                            .font(.caption)
                    }
                    .padding(.vertical, 2)

                    Button {
                        if let url = URL(string: "shortcuts://") {
                            openURL(url)
                        }
                    } label: {
                        Label("打开苹果「快捷指令」App", systemImage: "arrow.up.forward.app.fill")
                    }

                    TextField("粘贴 iCloud 链接（https://www.icloud.com/shortcuts/...）", text: $savedShortcutURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Button("保存链接并同步给配偶手机") {
                        let trimmed = savedShortcutURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("https://www.icloud.com/shortcuts/") {
                            savedShortcutURL = trimmed
                            viewModel.triggerRemoteSync(reason: "同步快捷指令链接")
                            hintText = "已保存并同步给配偶，另一台手机点开此页即可一键安装！"
                        } else {
                            hintText = "链接需以 https://www.icloud.com/shortcuts/ 开头"
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(.teal)
                }

                Section("招商银行短信无感记账（避坑版 3 步）") {
                    Text("① 快捷指令 -> 自动化 -> + -> 信息\n② 发件人留空不要填（招行实际号码常为 106980095555），只在「信息包含」填 招商银行 -> 下方务必选「立即运行」\n③ 添加动作「FamilyCost · 银行短信/邮件无感记账」-> 选「快捷指令输入」后再点一下蓝色标签把类型改为「内容」")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }

                Section("最近短信自动记账触发日志") {
                    if smsLogs.isEmpty {
                        Text("暂无触发记录。如果已收到招行短信但此处为空，说明系统自动化尚未触发（请确认发件人已留空、且选了「立即运行」）。")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(smsLogs) { log in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(log.outcome)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(log.outcome.hasPrefix("已记账") ? Color.teal : Color.orange)
                                Text(log.rawPreview.isEmpty ? "(收到空正文：请把快捷指令输入改为“内容”)" : log.rawPreview)
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 2)
                        }
                        Button("清空日志", role: .destructive) {
                            SMSDebugLogStore.clear()
                            smsLogs = []
                        }
                        .font(.caption)
                    }
                }

                Section("配置完成清单") {
                    Toggle("轻点背面两下 -> 截屏自动记账", isOn: $stepBackTapDone)
                    Toggle("银行短信 / 邮件「立即运行」无感记账", isOn: $stepSmsDone)
                    Toggle("Apple Pay 交易「立即运行」无感记账", isOn: $stepApplePayDone)
                }

                Section("内置 4 项识别引擎自检") {
                    Button {
                        runFullSelfCheck()
                    } label: {
                        Label("运行 4 项核心引擎自检", systemImage: "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.teal)

                    ForEach(selfCheckResults) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(item.passed ? Color.green : Color.red)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }

                    if let hintText {
                        Text(hintText)
                            .font(.caption)
                            .foregroundStyle(Color.teal)
                    }
                }
            }
            .navigationTitle("快捷指令配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                smsLogs = SMSDebugLogStore.fetch()
            }
        }
    }

    private func runFullSelfCheck() {
        var results: [ShortcutSelfCheckResult] = []

        let wechatLines = [
            OCRLine(text: "支付成功", box: CGRect(x: 0.35, y: 0.80, width: 0.30, height: 0.035)),
            OCRLine(text: "山姆会员商店", box: CGRect(x: 0.30, y: 0.72, width: 0.40, height: 0.030)),
            OCRLine(text: "¥328.50", box: CGRect(x: 0.25, y: 0.62, width: 0.50, height: 0.068)),
            OCRLine(text: "支付方式", box: CGRect(x: 0.08, y: 0.44, width: 0.22, height: 0.025)),
            OCRLine(text: "微信亲属卡", box: CGRect(x: 0.65, y: 0.44, width: 0.27, height: 0.025))
        ]
        if let p = PaymentLayoutParser.parse(wechatLines), p.amountCents == 32850, p.merchant.contains("山姆") {
            results.append(ShortcutSelfCheckResult(title: "微信/支付宝标准支付页解析", passed: true, detail: "识别到 \(p.merchant) ¥328.50（\(p.paymentMethod)）"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "微信/支付宝标准支付页解析", passed: false, detail: "未能正确解析标准支付页"))
        }

        let takeawayLines = [
            OCRLine(text: "老乡鸡(软件园店)", box: CGRect(x: 0.18, y: 0.82, width: 0.60, height: 0.030)),
            OCRLine(text: "肥西老母鸡汤", box: CGRect(x: 0.10, y: 0.66, width: 0.40, height: 0.025)),
            OCRLine(text: "满减优惠 -¥11.20", box: CGRect(x: 0.10, y: 0.52, width: 0.50, height: 0.025)),
            OCRLine(text: "配送费 ¥3.00", box: CGRect(x: 0.10, y: 0.45, width: 0.40, height: 0.025)),
            OCRLine(text: "实付款", box: CGRect(x: 0.10, y: 0.34, width: 0.20, height: 0.030)),
            OCRLine(text: "¥46.80", box: CGRect(x: 0.70, y: 0.34, width: 0.22, height: 0.038))
        ]
        if let p = PaymentLayoutParser.parse(takeawayLines), p.amountCents == 4680 {
            results.append(ShortcutSelfCheckResult(title: "外卖订单/小票兜底解析", passed: true, detail: "抓准实付款 ¥46.80，自动备注「\(p.suggestedNote)」"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "外卖订单/小票兜底解析", passed: false, detail: "非标实付款提取异常"))
        }

        let cmbSms = "您尾号8821的招行信用卡12日19:22消费人民币328.50元（山姆会员商店）。[招商银行]"
        if let p = BankTextParser.parse(content: cmbSms, sender: "95555"), p.amountCents == 32850, p.merchant == "山姆会员商店" {
            results.append(ShortcutSelfCheckResult(title: "招行 95555 短信无感解析", passed: true, detail: "识别到 \(p.merchant) ¥328.50 · \(p.paymentMethod)"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "招行 95555 短信无感解析", passed: false, detail: "招行短信解析失败"))
        }

        let sampleReceipt = ParsedBill(channel: .paperReceipt, type: .expense, amountCents: 11860, merchant: "社区果蔬生鲜店", paymentMethod: "零钱", suggestedNote: "排骨、西红柿", confidence: 0.8)
        if let resolved = try? BillResolver.resolve(sampleReceipt),
           resolved.record.ledgerId == DatabaseManager.familyLedgerID,
           resolved.record.categoryId == "groceries" {
            results.append(ShortcutSelfCheckResult(title: "本地 NLP 中文分词 + 家庭分流", passed: true, detail: "「社区果蔬生鲜店」-> 家庭账本 · 买菜日用"))
        } else {
            results.append(ShortcutSelfCheckResult(title: "本地 NLP 中文分词 + 家庭分流", passed: false, detail: "路由结果不符合预期"))
        }

        selfCheckResults = results
        hintText = results.allSatisfy(\.passed) ? "4 项核心识别与招行无感引擎全部验证通过" : "部分项未通过，请检查明细"
    }
}
