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
                Section("备份与本机的差异") {
                    LabeledContent("备份时间",value:plan.date.formatted())
                    LabeledContent("本机未删除账单",value:String(plan.current))
                    LabeledContent("将新增",value:String(plan.added))
                    LabeledContent("将更新或恢复",value:String(plan.changed))
                    LabeledContent("将标记删除",value:String(plan.removals))
                    LabeledContent("跳过较旧账单",value:String(plan.ignored))
                    LabeledContent("备份中有效账户",value:String(plan.accounts))
                }
                Text("合并同编号记录时优先保留较新版本。账户、预算、规则、成员昵称和目标也会从备份合并。恢复前会创建本机快照。家庭变更会同步给家人。")
                Text(plan.settings ? "还将导入文件中的同步地址、密钥和家庭码，请确认备份来源。" : "保留本机同步配置。")
                if !result.isEmpty { Text(result) }
                if !done { Button("继续恢复") { confirm = true } }
            }.navigationTitle("恢复预览")
                .toolbar { Button(done ? "完成" : "取消") { dismiss() } }
                .confirmationDialog("按上面的差异合并备份？",isPresented:$confirm,titleVisibility:.visible) {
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
    var body: some View {
        List {
            Section("家庭同步") {
                Text(model.remoteStatusText).font(.footnote)
                LabeledContent("上次云同步",value:last > 0 ? Date(timeIntervalSince1970:last).formatted() : "暂无")
                LabeledContent("手机家庭账单",value:"\(local) 笔")
                if let remote {
                    LabeledContent("NAS 上次返回",value:"\(remote) 笔")
                    Label(remote == local ? "账单数量一致" : "相差 \(abs(local-remote)) 笔",systemImage:remote == local ? "checkmark.circle" : "exclamationmark.triangle")
                }
                LabeledContent("待核对",value:String(model.pendingUploads))
                Button(checking ? "正在核对…" : "立即同步并检查") {
                    checking = true
                    Task { await model.refreshFromCloud(); refresh(); checking = false }
                }.disabled(checking)
                Text("仅比较有效家庭流水数量，不含个人账单和未确认重复项。数量相同不代表内容完全一致。配置云同步后，前台约每 15 秒重试。").font(.caption).foregroundStyle(.secondary)
            }
            Section("自动快照") {
                Picker("保留最近使用日",selection:$keep) { Text("7 天").tag(7); Text("30 天").tag(30) }
                Text("启动或回到前台时，每个使用日最多保存一份日常快照。升级首次启动时会在迁移前另存一份。同步密钥沿用钥匙串，不写入偏好副本。").font(.footnote)
                Button("立即创建独立快照") {
                    do { try DatabaseManager.shared.checkpoint(force:true); failure = ""; refresh() }
                    catch { failure = error.localizedDescription }
                }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            Section("本机快照 · \(copies.count)") {
                ForEach(copies,id:\.self) { url in
                    NavigationLink { SnapshotInfo(url:url) } label: {
                        let value = (try? url.resourceValues(forKeys:[.creationDateKey]))?.creationDate
                        LabeledContent(url.lastPathComponent.contains("-daily-") ? "日常" : "独立快照",value:value?.formatted() ?? "查看")
                    }
                }
            }
        }.navigationTitle("数据安全中心").task(id:model.dataRevision) { refresh() }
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
    @State private var valid = false
    @State private var restorePrefs = false
    var body: some View {
        Form {
            Text(info)
            if valid {
                ShareLink(item:url,label:{Label("导出数据库副本",systemImage:"square.and.arrow.up")})
                Text("包含个人账单，请妥善保管。数据库无法打开时可从启动恢复页选择快照。正常使用时可通过 JSON 预览并合并账本。").font(.footnote)
                if FileManager.default.fileExists(atPath:url.appendingPathExtension("prefs").path) {
                    Button("恢复这份快照的偏好设置") { restorePrefs = true }
                }
            }
        }.navigationTitle("快照详情").task {
            do {
                let n = try DatabaseManager.inspectSnapshot(url)
                info = "完整性检查通过 · \(n.0) 笔未删除账单 · \(n.1) 个账户"
                valid = true
            } catch { info = error.localizedDescription }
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
}\n