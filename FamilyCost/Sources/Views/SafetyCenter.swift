import SwiftUI

struct RestorePreview: Identifiable {
    let id = UUID()
    let data: Data
    let settings: Bool
    let date: Date
    let added: Int
    let changed: Int
    let removals: Int
    let ignored: Int
    let accounts: Int
    let current: Int
    let localStamp: [String:Int64]
    init(data: Data, settings: Bool) throws {
        let decoder = JSONDecoder()
        let file = try decoder.decode(FullBackupArchive.self,from:data)
        guard file.version == 1, Set(file.transactions.map(\.id)).count == file.transactions.count else {
            throw LedgerError("备份版本或账单编号异常")
        }
        let local = try decoder.decode(FullBackupArchive.self,from:DatabaseManager.shared.exportFullBackupData())
        let indexed = Dictionary(uniqueKeysWithValues:local.transactions.map { ($0.id,$0) })
        let revisions = file.transactions.filter { tx in
            guard let old = indexed[tx.id] else { return false }
            return old.updatedAt <= tx.updatedAt && tx != old
        }
        self.data = data
        self.settings = settings && !file.remoteProvider.isEmpty
        date = Date(timeIntervalSince1970:Double(file.exportedAt))
        added = file.transactions.filter { indexed[$0.id] == nil && !$0.isDeleted }.count
        removals = revisions.filter { $0.isDeleted && indexed[$0.id]?.isDeleted == false }.count
        changed = revisions.count - removals
        ignored = file.transactions.filter { (indexed[$0.id]?.updatedAt ?? .min) > $0.updatedAt }.count
        accounts = file.accounts.filter { !$0.isDeleted }.count
        current = local.transactions.filter { !$0.isDeleted }.count
        localStamp = indexed.mapValues(\.updatedAt)
    }
}

struct RestorePreviewPage: View {
    let plan: RestorePreview
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppViewModel
    @State private var confirm = false
    @State private var result = ""
    @State private var done = false
    var body: some View {
        NavigationStack {
            List {
                if done {
                    Label(result, systemImage: "checkmark.circle")
                        .font(.headline)
                } else {
                    Section {
                        LabeledContent("备份时间", value: plan.date.formatted())
                        LabeledContent("备份中有效账户", value: "\(plan.accounts) 个")
                        LabeledContent("本机未删除账单", value: "\(plan.current) 笔")
                    }.monospacedDigit()
                    Section {
                        LabeledContent("新增", value: "\(plan.added) 笔")
                        LabeledContent("更新或恢复", value: "\(plan.changed) 笔")
                        LabeledContent("跳过较旧账单", value: "\(plan.ignored) 笔")
                        LabeledContent("标记删除", value: "\(plan.removals) 笔")
                            .foregroundStyle(plan.removals > 0 ? Color.red : Color.primary)
                            .fontWeight(plan.removals > 0 ? .semibold : .regular)
                    } header: {
                        Text("合并后的账单变化")
                    } footer: {
                        Text("相同编号优先保留较新记录。账户、预算、规则、成员昵称和目标也会合并。")
                    }.monospacedDigit()
                    Section {
                        Text("恢复前会在本机创建快照。家庭数据的变更会同步给家人。")
                        if plan.settings {
                            Label("还会导入备份中的同步地址、密钥和家庭口令。请确认备份来源。", systemImage: "exclamationmark.triangle")
                        } else {
                            Text("保留本机同步配置。").foregroundStyle(.secondary)
                        }
                    }.font(.subheadline)
                    if !result.isEmpty { Text(result).foregroundStyle(.red) }
                    Button("继续恢复") { confirm = true }
                }
            }.navigationTitle(done ? "恢复完成" : "恢复预览")
                .toolbar { Button(done ? "完成" : "取消") { dismiss() } }
                .confirmationDialog("确认将备份合并到本机账本？", isPresented: $confirm, titleVisibility: .visible) {
                    Button("确认合并",role:.destructive) {
                        do {
                            let db = DatabaseManager.shared
                            let check = try RestorePreview(data:plan.data,settings:plan.settings)
                            guard check.localStamp == plan.localStamp else { throw LedgerError("账本已变化，请重新选择文件核对") }
                            try db.checkpoint(force:true)
                            _ = try db.importFullBackupData(plan.data,restoreSettings:plan.settings)
                            model.reload()
                            if !plan.settings { model.triggerRemoteSync(reason:"恢复后同步") }
                            done = true
                            result = "已完成合并"
                        } catch { result = error.localizedDescription }
                    }
                } message: {
                    Text("将新增 \(plan.added) 笔，更新或恢复 \(plan.changed) 笔，标记删除 \(plan.removals) 笔。家庭变更会同步给家人。" + (plan.settings ? "本机同步配置也会被替换。" : ""))
                }
        }
    }
}

struct SafetyCenter: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc_last_nas_success") private var last = 0.0
    @AppStorage("fc15_retention") private var keep = 7
    @AppStorage("fc_backup_error") private var failure = ""
    @State private var copies = [URL]()
    @State private var local = 0
    @State private var remote: Int?
    @State private var checking = false
    @State private var created = false

    var body: some View {
        List {
            if model.scope != .personal { syncSection }
            Section {
                Button("创建独立快照") {
                    do {
                        try DatabaseManager.shared.checkpoint(force: true)
                        failure = ""
                        refresh()
                        created = failure.isEmpty
                    } catch { failure = error.localizedDescription }
                }
                if !failure.isEmpty {
                    Text(failure).foregroundStyle(.red)
                } else if created {
                    Label("已在本机保存快照", systemImage: "checkmark.circle")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Picker("日常快照保留期", selection: $keep) {
                    Text("最近 7 个使用日").tag(7)
                    Text("最近 30 个使用日").tag(30)
                }
            } header: {
                Text("本机快照")
            } footer: {
                Text("启动或回到前台时，每个使用日最多保存一份。升级后首次启动会在迁移前另存一份。同步密钥保存在钥匙串中，不写入偏好副本。")
            }
            if model.scope == .personal { syncSection }
            if !copies.isEmpty {
                Section {
                    ForEach(copies, id: \.self) { url in
                        NavigationLink { SnapshotInfo(url: url) } label: {
                            let value = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                            LabeledContent(value?.formatted() ?? "查看快照",
                                           value: url.lastPathComponent.contains("-daily-") ? "日常" : "独立")
                                .monospacedDigit()
                        }
                    }
                } header: {
                    Text("已保存 \(copies.count) 份")
                }
            }
        }
        .navigationTitle("数据安全中心")
        .task(id: model.dataRevision) { refresh() }
    }

    private var syncSection: some View {
        Section {
            Text(model.remoteStatusText).font(.subheadline)
            if let remote {
                Label(remote == local ? "账单数量一致" : "相差 \(abs(local - remote)) 笔",
                      systemImage: remote == local ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.headline)
            }
            LabeledContent("本机家庭账单", value: "\(local) 笔")
            if let remote { LabeledContent("云端上次返回", value: "\(remote) 笔") }
            if model.remoteConfig.syncMode.usesNAS && model.remoteConfig.isConfigured && model.pendingUploads > 0 {
                LabeledContent("待同步", value: "\(model.pendingUploads) 项")
                    .accessibilityHint("包含家庭账单和小荷包通知的变更")
            }
            LabeledContent("上次云同步", value: last > 0 ? Date(timeIntervalSince1970: last).formatted() : "暂无")
            Button(checking ? "正在核对…" : "同步并核对账单") {
                checking = true
                Task { await model.refreshFromCloud(); refresh(); checking = false }
            }.disabled(checking)
        } header: {
            Text("家庭同步")
        } footer: {
            Text("只比较有效家庭账单的数量，不含个人账单和未确认重复项。数量相同不代表内容完全一致。")
            Text("配置云同步后，应用在前台约每 15 秒重试。")
        }.monospacedDigit()
    }

    private func refresh() {
        do {
            copies = try DatabaseManager.snapshots()
            local = try DatabaseManager.shared.fetchTransactions(scope:.family).count
            remote = RemoteCloudSyncManager.shared.lastFamilyCount()
        } catch { failure = error.localizedDescription }
    }
}

private struct SnapshotInfo: View {
    let url: URL
    @State private var info = ""
    @State private var counts: (bills: Int, accounts: Int)?
    @State private var restorePrefs = false
    var body: some View {
        Form {
            if let counts {
                Section {
                    Label("完整性检查通过", systemImage: "checkmark.circle")
                    LabeledContent("未删除账单", value: "\(counts.bills) 笔")
                    LabeledContent("账户", value: "\(counts.accounts) 个")
                }.monospacedDigit()
                Section {
                    Text("副本包含个人账单，请妥善保管。").font(.subheadline)
                    ShareLink(item: url, label: { Label("导出数据库副本", systemImage: "square.and.arrow.up") })
                } footer: {
                    Text("数据库无法打开时，可从启动恢复页选择快照。正常使用时请通过 JSON 预览并合并账本。")
                }
                if FileManager.default.fileExists(atPath: url.appendingPathExtension("prefs").path) {
                    Button("恢复这份快照的偏好设置") { restorePrefs = true }
                }
            } else if info.isEmpty {
                ProgressView("正在检查快照")
            }
            if !info.isEmpty { Text(info).font(.subheadline) }
        }.navigationTitle("快照详情").task {
            do { counts = try DatabaseManager.inspectSnapshot(url) }
            catch { info = error.localizedDescription }
        }.confirmationDialog("恢复已保存的分类、偏好和快捷指令链接，保留现有同步配置和账单？",isPresented:$restorePrefs,titleVisibility:.visible) {
            Button("恢复偏好") {
                do {
                    let data = try Data(contentsOf:url.appendingPathExtension("prefs"))
                    guard let values = try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else { throw LedgerError("设置副本不可读") }
                    for (key,value) in values where !["fc15_build","fc15_remote_count","fc15_remote_room"].contains(key) && !key.hasPrefix("fc_recurring_start_") {
                        if key == CategoryCatalog.key { CategoryCatalog.include(value as? [String] ?? []) }
                        else { UserDefaults.standard.set(value,forKey:key) }
                    }
                    info = "偏好已恢复。自动入账开关、账本与同步凭据保持不变。"
                } catch { info = error.localizedDescription }
            }
        }
    }
}
