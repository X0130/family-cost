import SwiftUI
import PhotosUI
import ImageIO

struct MemberAvatar: View {
    let member: String
    let name: String
    var size: CGFloat = 32
    @AppStorage("fc_avatar_revision") private var version = 0

    var body: some View {
        let _ = version
        ZStack {
            Circle().fill(LedgerPalette.peach)
            if let data = UserDefaults.standard.data(forKey: "fc_avatar_" + member),
               let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(name.suffix(1))).font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(LedgerPalette.apricot)
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct ProfileButton: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage(LedgerAppearance.key) private var appearance = LedgerAppearance.system
    @State private var open = false
    @AppStorage("fc_alert_amount") private var threshold = 1000
    private var hasPending: Bool {
        guard model.scope != .personal else { return false }
        return (model.pendingUploads > 0 && model.remoteConfig.isConfigured) ||
            model.transactions(for:.family).contains {
                $0.type == .expense && $0.amountCents >= threshold*100 && $0.partnerAckBy.isEmpty &&
                $0.paidByMemberId != DatabaseManager.shared.currentMemberId
            }
    }
    var body: some View {
        Button { open = true } label: {
            MemberAvatar(member: DatabaseManager.shared.currentMemberId, name: model.memberName)
                .overlay(alignment: .bottomTrailing) {
                    if hasPending {
                        Circle().fill(.orange).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("我的与设置")
        .accessibilityHint("更改外观模式、管理账本或查看版本")
        .accessibilityValue(hasPending ? "有家庭事项待处理" : "")
        .sheet(isPresented: $open) {
            AutomationGuideView()
                .preferredColorScheme(appearance.scheme)
                .presentationDragIndicator(.visible)
        }
    }
}

struct FamilyHeader: View {
    @EnvironmentObject private var model: AppViewModel
    private let me = DatabaseManager.shared.currentMemberId
    var body: some View {
        Section {
            NavigationLink {
                FamilyProfiles()
            } label: {
                HStack(spacing: 14) {
                    MemberAvatar(member: me, name: model.memberName, size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.memberName).font(.title3.weight(.semibold))
                        Text(model.scope == .personal ? "头像与昵称" : "头像与家庭成员")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
        }
    }
}

struct FamilyProfiles: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var members: [String: String] = [:]
    @State private var nickname = ""
    private let me = DatabaseManager.shared.currentMemberId

    var body: some View {
        Form {
            Section {
                AvatarPicker(member: me, name: model.memberName)
                LabeledContent("昵称") {
                    TextField("家庭昵称", text: $nickname).multilineTextAlignment(.trailing)
                }
                Button("保存昵称") { model.updateMemberName(nickname) }
                    .disabled(nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || nickname == model.memberName)
            } footer: {
                Text("新昵称只用于之后的账单。头像照片仅保存在这台设备上。")
            }
            if model.scope != .personal {
                Section("家庭成员") {
                    ForEach(members.keys.sorted(), id: \.self) { id in
                        AvatarPicker(member: id, name: members[id] ?? "家人")
                    }
                    if members.isEmpty {
                        Text("家人同步第一笔家庭账单后会出现在这里。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(model.scope == .personal ? "头像与昵称" : "头像与家庭成员")
        .task {
            nickname = model.memberName
            guard model.scope != .personal else { return }
            do {
                members = try await Task.detached {
                    let rows = try DatabaseManager.shared.fetchTransactions(scope: .family)
                    return Dictionary(rows.map { ($0.paidByMemberId, $0.paidByName) }, uniquingKeysWith: { a, _ in a })
                }.value
                members.removeValue(forKey: me)
            } catch { model.problem = error.localizedDescription }
        }
    }
}

private struct AvatarPicker: View {
    let member: String
    let name: String
    @State private var item: PhotosPickerItem?
    @AppStorage("fc_avatar_revision") private var revision = 0
    @State private var failed = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                MemberAvatar(member: member, name: name, size: 48)
                Text(name)
            }.frame(maxWidth: .infinity, alignment: .leading)
            PhotosPicker("选照片", selection: $item, matching: .images)
                .buttonStyle(.borderless)
                .accessibilityLabel("为\(name)选择头像")
            if UserDefaults.standard.data(forKey: "fc_avatar_" + member) != nil {
                Button("重置") {
                    UserDefaults.standard.removeObject(forKey: "fc_avatar_" + member)
                    item = nil
                    revision += 1
                }.buttonStyle(.borderless)
                    .accessibilityLabel("重置\(name)的头像")
            }
        }
        .alert("无法读取照片，请换一张", isPresented: $failed) { Button("好") {} }
        .task(id: item) {
            guard let item else { return }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 240]
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
                  let jpeg = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.84) else {
                if !Task.isCancelled { failed = true }
                return
            }
            guard !Task.isCancelled else { return }
            UserDefaults.standard.set(jpeg, forKey: "fc_avatar_" + member)
            revision += 1
        }
    }
}

struct RecentlyDeleted: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var rows: [TransactionRecord] = []
    @State private var restoreAll = false
    var body: some View {
        List {
            Section {
                ForEach(rows) { tx in
                    VStack(alignment: .leading, spacing: 5) {
                        TransactionRow(tx: tx)
                        HStack {
                            Text("删除于 \(Date(timeIntervalSince1970: Double(tx.updatedAt)).formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("恢复") { model.restore(ids: [tx.id]) }.buttonStyle(.borderless)
                        }
                    }
                }
            } footer: {
                if !rows.isEmpty { Text("可恢复近 30 天在本机删除的账单。家庭账单恢复后会重新同步。") }
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView("没有可恢复的账单", systemImage: "trash",
                                       description: Text("这里保留近 30 天在本机删除的账单。"))
            }
        }
        .navigationTitle("最近删除")
        .toolbar { Button("全部恢复") { restoreAll = true }.disabled(rows.isEmpty) }
        .confirmationDialog("恢复全部 \(rows.count) 笔账单？", isPresented: $restoreAll, titleVisibility: .visible) {
            Button("恢复全部") { model.restore(ids: rows.map(\.id)) }
        } message: {
            Text("恢复的家庭账单会重新同步给家人。")
        }
        .task(id: model.dataRevision) {
            do { rows = try DatabaseManager.shared.recentDeletions().filter { model.scope.matches(family:$0.isFamilyBill) } }
            catch { model.problem = error.localizedDescription }
        }
    }
}

struct ChangeLog: View {
    let id: String
    @State private var events: [BillEvent] = []
    @EnvironmentObject private var model: AppViewModel
    var body: some View {
        List {
            Section {
                ForEach(events) { event in
                    LabeledContent(event.fields, value: Date(timeIntervalSince1970: Double(event.stamp)).formatted(date: .abbreviated, time: .shortened))
                }
                if events.isEmpty { Text("暂无修改记录").foregroundStyle(.secondary) }
            } footer: { Text("自此版本起，本机记录修改时间和字段，也包括同步带来的变更。") }
        }
        .navigationTitle("修改记录")
        .task(id: model.dataRevision) {
            do { events = try DatabaseManager.shared.events(for: id) }
            catch { model.problem = error.localizedDescription }
        }
    }
}
