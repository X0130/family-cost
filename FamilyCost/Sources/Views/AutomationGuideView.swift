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

private struct AboutFamilyCost: View {
    private static func value(_ key: String) -> String {
        guard let string = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !string.isEmpty, !string.hasPrefix("$(") else { return "未知" }
        return string
    }

    private static let version = value("CFBundleShortVersionString")
    private static let build = value("CFBundleVersion")
    static var summary: String { "\(version)（\(build)）" }
    @State private var copyID: UUID?

    var body: some View {
        List {
            Section("FamilyCost 家庭记账") {
                LabeledContent("版本号", value: Self.version)
                LabeledContent("构建号", value: Self.build)
                Button {
                    UIPasteboard.general.string = "FamilyCost \(Self.summary)"
                    copyID = UUID()
                } label: {
                    Label(copyID == nil ? "复制版本信息" : "已复制版本信息",
                          systemImage: copyID == nil ? "doc.on.doc" : "checkmark")
                }
                .task(id: copyID) {
                    guard let current = copyID else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if copyID == current { copyID = nil }
                }
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AutomationGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: AppViewModel
    @AppStorage("fc_alert_amount") private var familyThreshold = 1000

    @State private var includeSyncSettings = false
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var showCSVImporter: Bool = false
    @State private var restorePlan: RestorePreview?
    @State private var exportDocument: BackupJSONDocument = BackupJSONDocument(data: Data())
    @State private var backupMessage: String?
    @State private var csvReportMessage: String?
    @State private var showAskLedger = false

    @AppStorage("fc_hide_amounts") private var hideAmounts: Bool = false
    @State private var faceIDEnabled: Bool = AppLockManager.shared.isLockEnabled
    @State private var autoNotifyEnabled: Bool = AutoNotifyPreference.isEnabled
    @State private var notifyHint: String?
    @AppStorage("fc_last_nas_success") private var lastSync = 0.0
    @State private var aiEnabled = RemoteAIClassifier.isEnabled
    @AppStorage("fc16_voice_family") private var familyHandsFree = false
    @AppStorage("fc16_voice_personal") private var personalHandsFree = false
    @AppStorage("fc16_voice_suggest") private var askAI = false
    @State private var clearedLogs = false

    var body: some View {
        NavigationStack {
            List {
                FamilyHeader()
                LedgerAppearanceSection()
                if viewModel.scope != .personal {
                    let count = viewModel.pendingFamily(familyThreshold).count
                    if count > 0 {
                        Section {
                            NavigationLink { FamilyActivity() } label: {
                                Label("\(count) 笔大额支出待确认",systemImage:"checkmark.circle")
                            }
                        }
                    }
                    familySettings
                }

                Section {
                    Button { showAskLedger = true } label: {
                        Label("问账本", systemImage: "text.bubble").foregroundStyle(.primary)
                    }
                    NavigationLink { CategoryStudio() } label: { Label("分类与预算", systemImage: "square.grid.2x2") }
                }
                Section {
                    NavigationLink { HomePreferences() } label: { Label("记账与外观", systemImage: "paintpalette") }
                    NavigationLink { ShortcutSetup() } label: { Label("自动记账", systemImage: "bolt") }
                    NavigationLink { privacySettings } label: { Label("隐私与提醒", systemImage: "lock.shield") }
                    NavigationLink {
                        List {
                            NavigationLink { RecentlyDeleted() } label: { Label("最近删除",systemImage:"trash") }
                            NavigationLink { SafetyCenter() } label: { Label("数据安全中心",systemImage:"checkmark.shield") }
                            NavigationLink { dataManagement } label: { Label("导入、备份与恢复",systemImage:"externaldrive") }
                        }.navigationTitle("数据管理")
                    } label: { Label("数据管理",systemImage:"externaldrive") }
                }

                Section {
                    NavigationLink { AboutFamilyCost() } label: {
                        LabeledContent {
                            Text(AboutFamilyCost.summary).monospacedDigit().foregroundStyle(.secondary)
                        } label: {
                            Label("关于", systemImage: "info.circle")
                        }
                    }
                }
            }
            .navigationTitle("我的")
            .ledgerAlert(viewModel)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showAskLedger) { AskLedger(initial: "") }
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
                        csvReportMessage = "\(report.sourceName)共 \(report.totalRows) 笔，跳过重复 \(report.skippedDuplicates) 笔。\n新增 \(report.importedCount) 笔，其中 \(report.reviewCount) 笔待确认。"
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
                        restorePlan = try RestorePreview(data:data, settings:includeSyncSettings)
                    } catch {
                        backupMessage = "恢复失败：\(error.localizedDescription)"
                    }
                case .failure(let err):
                    backupMessage = "选择文件失败：\(err.localizedDescription)"
                }
            }
            .sheet(item:$restorePlan) { plan in RestorePreviewPage(plan:plan) }
        }
    }

    private var familySettings: some View {
        let config = viewModel.remoteConfig
        let cloud = config.syncMode.usesNAS && config.isConfigured
        let pending = cloud && viewModel.pendingUploads > 0
        let retry = pending || (cloud && !viewModel.remoteConnected && lastSync > 0)
        let status = pending ? "\(viewModel.pendingUploads) 项待同步" : "未连接"
        return Section {
            NavigationLink { CloudSyncSettingsView() } label: {
                LabeledContent { if retry { Text(status).font(.subheadline) } } label: {
                    Label("家庭同步", systemImage:viewModel.remoteConnected ? "icloud" : "icloud.slash")
                }
            }
            if retry {
                Button("重新同步") { viewModel.triggerRemoteSync(reason:"手动重试") }
            }
        }
    }

    private var privacySettings: some View {
        Form {
            Section {
                Toggle("面容 ID 解锁", isOn: $faceIDEnabled)
                    .onChange(of: faceIDEnabled) { _, newValue in
                        AppLockManager.shared.isLockEnabled = newValue
                    }
                Toggle("隐藏金额", isOn: $hideAmounts)
            }

            FamilyExpenseSettings()
            Section {
                Toggle("自动记账通知", isOn: $autoNotifyEnabled)
                    .onChange(of: autoNotifyEnabled) { _, newValue in
                        AutoNotifyPreference.requestPermissionAndEnable(newValue) { granted in
                            autoNotifyEnabled = granted
                            notifyHint = newValue && !granted ? "请在系统「设置」的「通知」中允许 FamilyCost 发送通知。" : nil
                        }
                    }
            } footer: {
                if let notifyHint { Text(notifyHint) }
                Text("短信或 Apple Pay 入账后发送通知。开启应用锁或隐藏金额时只显示交易类型。")
            }
            Section {
                DisclosureGroup("记账权限") {
                    Toggle("通义千问自动分类", isOn:$aiEnabled)
                        .onChange(of:aiEnabled) { _,enabled in RemoteAIClassifier.isEnabled = enabled }
                    Toggle("为语音记账建议分类",isOn:$askAI).disabled(!aiEnabled && !askAI)
                    Text("开启后，家庭服务器会将未分类的商户名和支付渠道，或语音中的支出事项发给通义千问，可能消耗百炼额度。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if viewModel.scope != .personal { Toggle("语音自动记入家庭账本",isOn:$familyHandsFree) }
                    if viewModel.scope != .family { Toggle("语音自动记入我的账本",isOn:$personalHandsFree) }
                    Text("选定单一账本时生效，语音倒计时结束前可暂停核对。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(clearedLogs ? "已清除本机处理记录" : "清除本机处理记录",role:.destructive) {
                        SMSDebugLogStore.clear()
                        clearedLogs = true
                    }.disabled(clearedLogs)
                }
            }
        }
        .navigationTitle("隐私与提醒")
    }

    private var dataManagement: some View {
        List {
            Section {
                Button { showCSVImporter = true } label: {
                    Label("导入 CSV 账单", systemImage: "doc.text")
                }
                if let csvReportMessage { Text(csvReportMessage).font(.subheadline) }
            } header: {
                Text("微信与支付宝")
            } footer: {
                Text("相同订单会跳过。疑似重复或转账信息不全的账单暂不计入余额。")
                Text("按北京时间读取，支持 GBK 和 UTF-8。")
            }

            Section("账本备份") {
                Toggle("导入和导出时包含同步配置", isOn: $includeSyncSettings)
                if includeSyncSettings {
                    Label("备份会以明文保存同步口令和密钥。请妥善保管，只恢复自己的备份。", systemImage: "exclamationmark.triangle")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("只备份账本数据，恢复时保留本机同步设置。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    if let data = try? DatabaseManager.shared.exportFullBackupData(includeSyncSettings: includeSyncSettings) {
                        exportDocument = BackupJSONDocument(data: data)
                        showExporter = true
                    } else {
                        backupMessage = "生成备份失败"
                    }
                } label: {
                    Label("导出 JSON 到「文件」", systemImage: "square.and.arrow.up")
                }

                Button {
                    showImporter = true
                } label: {
                    Label("选择备份并预览差异", systemImage: "square.and.arrow.down")
                }

                if let msg = backupMessage { Text(msg).font(.subheadline) }
            }

        }
        .navigationTitle("导入、备份与恢复")
    }
}

// MARK: - Family sync

private struct CloudSyncSettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var nameInput: String = ""
    @State private var syncMode: SyncTransportMode = SyncTransportMode.parse(nil)
    @State private var provider: RemoteSyncProvider = .customHTTP
    @State private var endpointURL: String = ""
    @State private var apiKey: String = ""
    @State private var familyCode: String = ""
    @State private var expanded = false
    @State private var revealSecrets: Bool = false
    @State private var copiedHint: Bool = false
    @AppStorage("fc_last_nas_success") private var lastSync = 0.0

    var body: some View {
        Form {
            Section {
                Picker("同步方式", selection: $syncMode) {
                    ForEach(SyncTransportMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                LabeledContent("家庭昵称") {
                    TextField("昵称", text: $nameInput).multilineTextAlignment(.trailing)
                }
            } footer: {
                if syncMode == .offline {
                    Text("仅本机模式下，账本只保存在这台设备。切换同步方式并保存后才会连接家人。")
                } else if syncMode != viewModel.remoteConfig.syncMode {
                    Text("保存后使用新的同步方式。")
                } else {
                    Text(viewModel.remoteStatusText)
                }
            }

            if syncMode != .offline && syncMode == viewModel.remoteConfig.syncMode {
                Section {
                    Button("立即同步") { viewModel.triggerRemoteSync(reason:"手动同步") }
                    if syncMode.usesNAS && lastSync > 0 {
                        LabeledContent("上次云同步",value:Date(timeIntervalSince1970:lastSync).formatted(date:.abbreviated,time:.shortened))
                    }
                }
            }
            if syncMode.usesLocalWifi {
                Section {
                    Button("搜索附近的家人") {
                        MultipeerSyncManager.shared.restartDiscovery()
                    }.disabled(!viewModel.remoteConfig.syncMode.usesLocalWifi)
                } footer: {
                    Text("连入同一 Wi-Fi，或打开蓝牙并靠近。家庭账本、共享账户和存钱罐会在设备间加密同步，无需 NAS 或公网。")
                }
            }

            if syncMode.usesNAS {
                Text("使用旧口令会合并原有家庭数据。如需空白账本，请生成新口令。")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("服务器与家庭口令", isExpanded: $expanded) {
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
                        LabeledContent(provider == .supabase ? "Supabase 地址" : "NAS 地址", value: endpointURL.isEmpty ? "未填写" : "••••••••")
                        LabeledContent("API Key", value: apiKey.isEmpty ? "未填写" : "••••••••")
                        LabeledContent("家庭口令", value: familyCode.isEmpty ? "未填写" : "••••••••")
                    }

                    Toggle("显示明文并编辑", isOn: $revealSecrets)
                    Button("生成随机口令") {
                        familyCode = RemoteCloudSyncManager.generateFamilyCode()
                        revealSecrets = true
                    }
                    if !familyCode.isEmpty {
                        Button(copiedHint ? "已复制口令" : "复制家庭口令") {
                            UIPasteboard.general.string = familyCode
                            copiedHint = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedHint = false
                            }
                        }
                    }
                    Text("家庭口令只分享给共同记账的家人。").font(.footnote).foregroundStyle(.secondary)
                }

            }
        }
        .navigationTitle("家庭同步")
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
            expanded = !cfg.isConfigured
            revealSecrets = !cfg.isConfigured
        }
    }
}

// MARK: - Apple Shortcuts

enum AccountingShortcut: String, CaseIterable {
    case pocket = "支付宝"
    case capture = "截图"
    case sms = "短信"

    var name:String {
        switch self {
        case .pocket: return "支付宝自动记账"
        case .capture: return "智能截图记账"
        case .sms: return "短信自动记账"
        }
    }
    var symbol:String {
        switch self {
        case .pocket: return "bell"
        case .capture: return "viewfinder"
        case .sms: return "message"
        }
    }
    var share:URL? {
        switch self {
        case .pocket: return URL(string:"https://www.icloud.com/shortcuts/63e5337d3ff848b7bd8f7bdb5a300a53")
        case .capture: return URL(string:"https://www.icloud.com/shortcuts/fef50896612a4ee59924d56ee68308e7")
        case .sms: return URL(string:"https://www.icloud.com/shortcuts/dafa730d02364f07b7713c3e8a9359c5")
        }
    }
    var editor:URL? {
        var components = URLComponents(string:"shortcuts://open-shortcut")
        components?.queryItems = [URLQueryItem(name:"name",value:name)]
        return components?.url
    }
}

struct ShortcutSetup: View {
    @Environment(\.openURL) private var openURL
    @AppStorage("fc15_localOnly") private var localOnly = false
    @AppStorage("fc_automation_error") private var needsRepair = false
    @AppStorage("fc_automation_status") private var status = ""
    @AppStorage("fc_last_pocket_invocation") private var invokedAt = 0.0
    @AppStorage("fc_last_pocket_notice") private var receivedAt = 0.0
    @AppStorage("fc_last_pocket_saved") private var savedAt = 0.0
    @AppStorage("fc_last_pocket_result") private var pocketResult = ""
    @State private var choice:AccountingShortcut = .pocket
    private var repair:AccountingShortcut {
        if status.hasPrefix("小荷包") { return .pocket }
        if status.hasPrefix("支付截图") { return .capture }
        return .sms
    }
    @State private var failed = false
    private var isPhone:Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var blocked:Bool { choice == .pocket && localOnly }

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                Picker("记账方式",selection:$choice) {
                    ForEach(AccountingShortcut.allCases,id:\.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.pickerStyle(.segmented)
                VStack(alignment:.leading,spacing:10) {
                    Label(choice.name,systemImage:choice.symbol)
                        .font(.title2.bold()).foregroundStyle(LedgerPalette.pine)
                        .accessibilityAddTraits(.isHeader)
                    Text(summary).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
                    if choice == .pocket && !blocked {
                        let stamp = Date(timeIntervalSince1970: max(invokedAt, receivedAt))
                        Text(max(invokedAt, receivedAt) > 0 ? "本机上次运行小荷包指令 · " + stamp.formatted(.dateTime.month().day().hour().minute().second())
                             : "本机还没有小荷包指令的运行记录")
                            .font(.footnote).foregroundStyle(.secondary)
                        if !pocketResult.isEmpty {
                            Text(pocketResult).font(.footnote)
                        }
                        if savedAt > 0 {
                            Text("上次加入待核对 · " + Date(timeIntervalSince1970:savedAt).formatted(.dateTime.month().day().hour().minute().second()))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if needsRepair && choice == repair && !blocked {
                        Text(choice == .capture ? "没识别成功？在「记一笔」→ 相机 →「截图识别」中重新选择图片。" :
                            choice == .pocket ? pocketRecovery :
                            "请检查发件号码、信息内容和 FamilyCost 动作的绑定。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal,4)
                VStack(alignment:.leading,spacing:0) {
                    instructions
                }.padding(.horizontal,18).padding(.vertical,4)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .background(LedgerPalette.panel,in:RoundedRectangle(cornerRadius:22,style:.continuous))

                if !blocked {
                    VStack(alignment:.leading,spacing:0) {
                        if choice == .sms {
                            DisclosureGroup("使用旧版短信模板") {
                                VStack(alignment:.leading,spacing:8) {
                                    Text("模板关联旧版 App。请按上方步骤更换记账动作，核对银行号码和筛选条件。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                    Button { open(choice.share) } label: {
                                        Label("添加旧版模板",systemImage:"square.and.arrow.down")
                                    }.frame(minHeight:44)
                                }.padding(.top,8)
                            }.frame(minHeight:44)
                        } else {
                            DisclosureGroup("手动配置") { manual.padding(.top,8) }
                                .frame(minHeight:44)
                        }
                        if choice == .pocket {
                            Text("两人都收到的相似通知会合并展示。系统没有「通知」触发条件时，可改用截图记账。")
                                .font(.footnote).foregroundStyle(LedgerPalette.quiet)
                        }
                        if choice == .sms {
                            DisclosureGroup("银行邮件与 Apple Pay") {
                                VStack(alignment:.leading,spacing:12) {
                                    Text("银行邮件可用「电子邮件」自动化，限定发件邮箱，再将邮件正文传给同一记账动作。")
                                    Text("Apple Pay 请新建「交易」自动化，选择支付卡，添加 FamilyCost 的「交易自动记账」，关联交易金额、商户名称和卡片名称。")
                                }.font(.subheadline).foregroundStyle(.primary).padding(.vertical,8)
                            }.frame(minHeight:48)
                        }
                    }.padding(.horizontal,4).tint(LedgerPalette.pine)
                }
            }.frame(maxWidth:600,alignment:.leading).padding(.horizontal,20).padding(.vertical,16)
                .frame(maxWidth:.infinity)
        }
        .background(LedgerPalette.paper.ignoresSafeArea())
        .navigationTitle("自动记账").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) { commands }
        .onAppear { if needsRepair { choice = repair } }
        .alert("无法打开快捷指令",isPresented:$failed) {
            if let url = choice.share, choice != .sms {
                Button("复制添加链接") { UIPasteboard.general.url = url }
            }
            Button("好",role:.cancel) {}
        } message: { Text("请确认已安装 Apple「快捷指令」，再按本页步骤手动配置。") }
    }

    private var pocketRecovery:String {
        switch status {
        case "小荷包通知未识别","小荷包通知保存失败":
            return "上次通知未加入待核对。请在「小荷包智能对账」中用账单详情截图核对。"
        default:
            return "请检查通知的「标题」和「正文」是否分别传给了对应参数。"
        }
    }

    private var summary:String {
        switch choice {
        case .pocket: return "小荷包支付、转出和转入会放入家庭账单的「待核对」，确认后才入账。"
        case .capture: return localOnly ? "识别单笔支付详情，记入个人账本。" : "识别单笔支付详情，消费默认使用家庭「日常消费」。账户不明确时到「账单」核对。"
        case .sms: return "收到指定银行的动账短信后自动记账，验证码会被跳过。"
        }
    }

    @ViewBuilder private var instructions:some View {
        if blocked {
            Text("请在「我的」→「记账与外观」打开「家庭自动记账」，再设置小荷包通知。")
                .padding(.vertical,16)
        } else {
            switch choice {
            case .pocket:
                step(1,"添加快捷指令","轻点下方「添加支付宝指令」，在系统页面确认添加。")
                Divider()
                step(2,"核对通知条件","选支付宝，标题包含「资金变动」。正文不加筛选，以免漏掉支付。")
                Divider()
                step(3,"允许自动运行","在「快捷指令」中启用这条自动化。如有运行选项，选择「立即运行」。")
            case .capture:
                step(1,"添加快捷指令","轻点下方「添加截图指令」，在系统页面确认添加。")
                Divider()
                if isPhone {
                    step(2,"设置轻点背面","在系统「设置」里依次打开「辅助功能」›「触控」›「轻点背面」。")
                    Divider()
                    step(3,"选择「智能截图记账」","绑定「轻点两下」或「轻点三下」，在支付成功页轻点手机背面。")
                } else {
                    step(2,"放到控制中心","打开控制中心，添加「快捷指令」控制项，选中「智能截图记账」。")
                    Divider()
                    step(3,"在支付详情页使用","从控制中心运行这条指令，按系统提示允许截屏。")
                }
            case .sms:
                step(1,"限定银行号码","在「快捷指令」中新建「信息」自动化，只选择自己的银行发送号码。")
                Divider()
                step(2,"添加 FamilyCost 动作","搜索「银行短信/邮件无感记账」，将「短信或邮件正文」设为收到信息的「内容」。")
                Divider()
                step(3,"保存并启用","如有运行选项，选择「立即运行」。同一银行只保留一条自动化。")
            }
        }
    }

    private func step(_ number:Int,_ title:String,_ detail:String) -> some View {
        HStack(alignment:.top,spacing:14) {
            Text(String(number)).font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(LedgerPalette.pine)
                .frame(minWidth:28,minHeight:28).background(LedgerPalette.sage,in:Circle())
            VStack(alignment:.leading,spacing:6) {
                Text(title).font(.headline).padding(.top,2)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
            }.fixedSize(horizontal:false,vertical:true)
        }.padding(.vertical,16).accessibilityElement(children:.combine)
    }

    private var manual:some View {
        VStack(alignment:.leading,spacing:8) {
            if choice == .pocket {
                Text("在「快捷指令」中新建支付宝通知自动化，筛选标题包含「资金变动」。")
                Text("添加 FamilyCost「小荷包通知待核对」，把通知的「标题」和「正文」分别传给「通知标题」和「通知正文」。")
            } else {
                Text("新建快捷指令，依次添加「截屏」和 FamilyCost「截屏自动记账」。将「支付截图或提取的文本」设为上一步的截屏。")
            }
            Button(choice == .pocket ? "打开快捷指令" : "新建快捷指令") {
                open(URL(string:choice == .pocket ? "shortcuts://" : "shortcuts://create-shortcut"))
            }
                .frame(minHeight:44)
        }.font(.subheadline).frame(maxWidth:.infinity,alignment:.leading)
    }

    private var commands:some View {
        VStack(spacing:2) {
            if blocked {
                NavigationLink("打开记账与外观") { HomePreferences() }.frame(minHeight:44)
                Button("改用截图记账") { choice = .capture }.frame(minHeight:44)
            } else {
                if choice != .sms {
                    Button("编辑已添加的指令") { open(choice.editor) }
                        .font(.subheadline).frame(minHeight:44)
                }
                Button {
                    open(choice == .sms ? URL(string:"shortcuts://") : choice.share)
                } label: {
                    Text(choice == .sms ? "打开快捷指令，按步骤新建" : "添加" + choice.rawValue + "指令")
                        .font(.headline).frame(maxWidth:.infinity,minHeight:34)
                }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }.tint(LedgerPalette.pine).frame(maxWidth:600).padding(.horizontal,20)
            .padding(.bottom,8).frame(maxWidth:.infinity).background(.bar)
    }

    private func open(_ url:URL?) {
        guard let url else { failed = true; return }
        openURL(url) { accepted in
            if !accepted { failed = true }
        }
    }
}
