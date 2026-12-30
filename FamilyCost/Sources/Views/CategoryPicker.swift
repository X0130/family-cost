import SwiftUI

struct CategoryButton: View {
    let kind: TransactionType
    let value: String
    var recent: [TransactionRecord] = []
    let pick: (String) -> Void
    @State private var open = false
    var body: some View {
        let item = BillCategory.find(value)
        Button { open = true } label: {
            HStack {
                Text("分类").foregroundStyle(.primary)
                Spacer()
                Text(item.name).multilineTextAlignment(.trailing)
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.tertiary).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) {
            CategoryPicker(kind: kind, current: value, recent: recent, pick: pick)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
        }
    }
}

struct CategoryPicker: View {
    @Environment(\.ledgerAccent) private var accent
    @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 72
    let kind: TransactionType
    var current = ""
    var recent: [TransactionRecord] = []
    var createOnly = false
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var adding = false
    @State private var name = ""
    @State private var icon = 0
    @State private var parent = ""
    @State private var issue = ""

    private var type: TransactionType { kind == .refund ? .expense : kind }
    private var roots: [BillCategory] { BillCategory.roots.filter { $0.type == type } }
    private var custom: [BillCategory] { CategoryPrefs.ordered(CategoryCatalog.custom.filter { $0.type == type }) }

    var body: some View {
        NavigationStack {
            Group {
                if adding { form }
                else { catalog.searchable(text:$query, prompt:"搜索分类或分组") }
            }
            .navigationTitle(adding ? "新增分类" : "选择" + type.displayName + "分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(adding && !createOnly ? "返回" : "取消") {
                        if adding && !createOnly { adding = false } else { dismiss() }
                    }.tint(.primary)
                }
                ToolbarItem(placement:.confirmationAction) {
                    if adding { Button(createOnly ? "添加" : "添加并选用", action: create).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) }
                    else { Button { startAdding() } label: { Label("新增分类",systemImage:"plus") } }
                }
            }
            .onAppear { if createOnly && !adding { startAdding() } }
        }
    }

    private var catalog: some View {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let user = custom
        let matches = CategoryPrefs.ordered(roots + BillCategory.children + user).filter { cat in
            cat.type == type && (cat.name.localizedCaseInsensitiveContains(text) ||
                BillCategory.find(cat.groupID).name.localizedCaseInsensitiveContains(text))
        }
        return ScrollView {
            LazyVStack(alignment: .leading,spacing: 18) {
                if text.isEmpty {
                    let common = CategoryPrefs.ordered(BillCategory.common(for:type,recent:recent))
                    if !common.isEmpty { grid("常用", common) }
                    if !user.isEmpty { grid("自定义", user) }
                    ForEach(CategoryPrefs.ordered(roots,includeHidden:true)) { root in
                        let items = CategoryPrefs.ordered([root] + BillCategory.children.filter { $0.parentID == root.id })
                        if !items.isEmpty { grid(root.name,items) }
                    }
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text: text)
                } else { grid("搜索结果", matches) }
            }.padding()
        }.background(Color(.systemGroupedBackground))
    }

    private func grid(_ title: String, _ items: [BillCategory]) -> some View {
        VStack(alignment:.leading,spacing:10) {
            if items.count != 1 || items.first?.name != title {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum: max(68, columnWidth)), spacing: 8)],spacing:4) {
                ForEach(items) { item in
                    let chosen = item.id == current
                    Button { pick(item.id); dismiss() } label: {
                        VStack(spacing:6) {
                            Image(systemName:item.symbol).font(.title3).foregroundStyle(chosen ? accent : Color.secondary)
                            Text(item.name).font(.caption.weight(chosen ? .semibold : .regular))
                                .multilineTextAlignment(.center)
                        }.padding(.horizontal,3).padding(.vertical,6).frame(maxWidth:.infinity,minHeight:64)
                            .foregroundStyle(.primary)
                            .background(chosen ? accent.opacity(0.11) : Color.clear,in:RoundedRectangle(cornerRadius:12))
                            .overlay {
                                if chosen { RoundedRectangle(cornerRadius:12).strokeBorder(accent,lineWidth:1.5) }
                            }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(item.name).accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField("分类名称",text:$name)
                Picker("所属分组",selection:$parent) {
                    ForEach(roots) { group in Label(group.name,systemImage:group.symbol).tag(group.id) }
                }.pickerStyle(.menu)
            } footer: {
                Text("名称最多 16 个字符。家庭账单会共享分类名称和图标。")
            }
            Section("图标") {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:44))],spacing:10) {
                    ForEach(CategoryCatalog.symbols.indices,id:\.self) { i in
                        Button { icon = i } label: {
                            Image(systemName:CategoryCatalog.symbols[i]).frame(width:44,height:44)
                                .foregroundStyle(icon == i ? accent : Color.primary)
                                .background(icon == i ? accent.opacity(0.12) : Color.clear, in:Circle())
                                .overlay { if icon == i { Circle().strokeBorder(accent,lineWidth:1.5) } }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(icon == i ? .isSelected : [])
                    }
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
        }
    }
    private func startAdding() {
        name = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let selected = BillCategory.find(current).groupID
        parent = roots.first { $0.id == selected }?.id ?? (type == .income ? "other_income" : "other_expense")
        issue = ""; adding = true
    }
    private func create() {
        do {
            let item = try CategoryCatalog.add(name,parent:parent,symbol:icon)
            pick(item.id)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct HomeScopeMenu: View {
    @EnvironmentObject private var model: AppViewModel
    private func icon(_ scope: ViewScope) -> String {
        switch scope {
        case .family: return "house.fill"
        case .personal: return "person.fill"
        case .all: return "square.stack.3d.up.fill"
        }
    }
    var body: some View {
        Menu {
            Picker("切换账本",selection:Binding(get:{ model.scope },set:{ next in withAnimation(.snappy(duration:0.22)) { model.scope = next } })) {
                ForEach([ViewScope.family,.personal,.all]) { scope in
                    Label(scope == .all ? "全部账本" : scope.rawValue,systemImage:icon(scope)).tag(scope)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing:4) {
                Image(systemName:icon(model.scope)).font(.footnote)
                Text(model.scope.rawValue).font(.subheadline.weight(.semibold))
                Image(systemName:"chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }.padding(.horizontal,5).lineLimit(1).minimumScaleFactor(0.8).frame(minHeight:44).contentShape(Capsule())
        }.tint(.primary).accessibilityLabel("切换账本，当前" + model.scope.rawValue)
    }
}
