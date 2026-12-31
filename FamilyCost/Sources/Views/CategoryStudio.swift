import SwiftUI

enum CategoryPrefs {
    static let store = UserDefaults.standard
    static func list(_ key: String) -> [String] { store.stringArray(forKey: "fc15_" + key) ?? [] }
    static func save(_ list: [String], _ key: String) { store.set(list, forKey:"fc15_" + key) }
    static func pinKey(_ family: Bool) -> String { family ? "familyPins" : "personalPins" }
    static func limitKey(_ family: Bool, _ id: String) -> String { "fc15_limit_" + (family ? "f_" : "p_") + id }
    static func limit(_ family: Bool, _ id: String) -> Int { store.integer(forKey:limitKey(family,id)) }
    static var colors: [Color] { [.teal,.orange,.pink,.blue,.indigo,.green,.purple,.red,.brown] }
    static func ordered(_ input: [BillCategory], family: Bool? = nil, includeHidden: Bool = false) -> [BillCategory] {
        let pins = family.map { list(pinKey($0)) } ?? []
        let order = pins + list("order")
        let hidden = Set(list("hidden"))
        return input.filter { includeHidden || !hidden.contains($0.id) }.sorted {
            (order.firstIndex(of:$0.id) ?? Int.max) < (order.firstIndex(of:$1.id) ?? Int.max)
        }
    }
    static func replace(_ from: String, with to: String) {
        for group in ["familyPins","personalPins","order"] {
            var seen = Set<String>()
            save(list(group).map { $0 == from ? to : $0 }.filter { seen.insert($0).inserted }, group)
        }
        save(list("hidden").filter { $0 != from && $0 != to }, "hidden")
        for family in [true,false] {
            let newKey = limitKey(family,to)
            if limit(family,to) == 0 { store.set(limit(family,from),forKey:newKey) }
            store.removeObject(forKey:limitKey(family,from))
        }
        if from.hasPrefix("fc1.") { store.set(CategoryCatalog.ids.filter { $0 != from },forKey:CategoryCatalog.key) }
        else { save(list("hidden") + [from],"hidden") }
    }
}

struct CategoryStudio: View {
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc15_revision") private var rev = 0
    @State private var choice = true
    private var family: Bool { model.scope == .all ? choice : model.scope == .family }
    @State private var income = false
    @State private var query = ""
    @State private var add = false
    @State private var picked: BillCategory?
    var body: some View {
        let _ = rev
        let list = CategoryPrefs.ordered(BillCategory.all, includeHidden: true)
        let rows = list.filter { $0.type == (income ? .income : .expense) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
        let pinned = CategoryPrefs.list(CategoryPrefs.pinKey(family))
        let hidden = CategoryPrefs.list("hidden")
        List {
            VStack(spacing: 10) {
                Picker("收支",selection:$income) { Text("支出").tag(false); Text("收入").tag(true) }.pickerStyle(.segmented)
                if model.scope == .all {
                    Picker("常用与预算",selection:$choice) { Text("家庭").tag(true); Text("我的").tag(false) }.pickerStyle(.segmented)
                }
            }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            if !income && query.isEmpty {
                NavigationLink { MonthlyBudgetEditor(personal: !family) } label: {
                    Label(family ? "家庭月预算" : "个人月预算", systemImage:"calendar")
                }
            }
            Section {
                if rows.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
                }
                ForEach(rows) { item in
                    let customColor = CategoryPrefs.store.integer(forKey: "fc15_color_" + item.id)
                    Button { picked = item } label: {
                        HStack(spacing: 10) {
                            Image(systemName:item.symbol)
                                .foregroundStyle((1...CategoryPrefs.colors.count).contains(customColor) ? item.tint : Color.secondary)
                                .frame(width: 26).accessibilityHidden(true)
                            Text(item.name).foregroundStyle(.primary)
                            if hidden.contains(item.id) { Image(systemName:"eye.slash").foregroundStyle(.secondary).accessibilityLabel("已隐藏") }
                            Spacer()
                            if CategoryPrefs.limit(family,item.id) > 0 { Image(systemName:"chart.pie").foregroundStyle(.secondary).accessibilityLabel("已设预算") }
                            if pinned.contains(item.id) { Image(systemName:"pin.fill").foregroundStyle(.secondary).accessibilityLabel("已置顶") }
                            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.onMove { offsets, index in
                    var ids = rows.map(\.id)
                    ids.move(fromOffsets: offsets, toOffset:index)
                    let keys = Set(ids)
                    CategoryPrefs.save(ids + list.map(\.id).filter { !keys.contains($0) },"order")
                    let pinKey = CategoryPrefs.pinKey(family)
                    CategoryPrefs.save(ids.filter { pinned.contains($0) } + pinned.filter { !keys.contains($0) },pinKey)
                    rev += 1
                }.moveDisabled(!query.isEmpty)
            }
        }
        .listSectionSpacing(12)
        .searchable(text:$query,prompt:"搜索分类")
        .navigationTitle("分类与预算")
        .toolbar { EditButton(); Button { add = true } label: { Label("新增分类", systemImage: "plus") } }
        .sheet(isPresented:$add) { CategoryPicker(kind:income ? .income : .expense, createOnly: true) { _ in rev += 1 } }
        .sheet(item:$picked) { item in CategoryOptions(item:item,family:family) }
    }
}

private struct CategoryOptions: View {
    let item: BillCategory
    let family: Bool
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fc15_revision") private var rev = 0
    @State private var name = ""
    @State private var symbol = 0
    @State private var color = 0
    @State private var budget = ""
    @State private var target = ""
    @State private var confirm = false
    @State private var merging = false
    @State private var initialized = false
    @State private var errorText = ""
    private var custom: Bool { item.id.hasPrefix("fc1.") }
    private var fallback: String { item.type == .income ? "other_income" : "other_expense" }
    private func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { CategoryPrefs.list(key).contains(item.id) }, set: { enabled in
            var list = CategoryPrefs.list(key).filter { $0 != item.id }
            if enabled { list.insert(item.id,at:0) }
            CategoryPrefs.save(list,key)
            rev += 1
        })
    }
    var body: some View {
        let _ = rev
        return NavigationStack {
            Form {
                Section(family ? "家庭账本" : "我的账本") {
                    Toggle("优先显示在常用分类",isOn:toggle(CategoryPrefs.pinKey(family)))
                    if item.type == .expense {
                        LabeledContent("每月预算（元）") {
                            TextField("不限", text: $budget).keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing).monospacedDigit()
                                .accessibilityHint("留空表示不限")
                        }
                    }
                }
                Section("两个账本共用") {
                    Toggle("从记账选项中隐藏",isOn:toggle("hidden"))
                    if custom {
                        LabeledContent("名称") {
                            TextField("分类名称", text: $name).multilineTextAlignment(.trailing)
                        }
                        Picker("图标",selection:$symbol) {
                            ForEach(CategoryCatalog.symbols.indices,id:\.self) { i in Image(systemName:CategoryCatalog.symbols[i]).tag(i) }
                        }
                    }
                    Picker("颜色",selection:$color) {
                        ForEach(0..<10,id:\.self) { i in Text(["默认","松绿","橙","粉","蓝","靛","绿","紫","红","棕"][i]).tag(i) }
                    }
                }
                Section {
                    Button("合并到其他分类") { merging = true }
                    if custom { Button("删除分类，账单移至「\(BillCategory.find(fallback).name)」",role:.destructive) { target = fallback; confirm = true } }
                } footer: { Text("合并会更改两个账本的历史账单、商户规则和固定支出，保留目标分类已有的预算。系统分类合并后会隐藏。") }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") {
                if custom && (name.trimmingCharacters(in:.whitespacesAndNewlines) != item.name || CategoryCatalog.symbols[symbol] != item.symbol) {
                    target = ""; confirm = true
                } else { save() }
            } }
            .onAppear {
                guard !initialized else { return }; initialized = true
                name = item.name
                symbol = CategoryCatalog.symbols.firstIndex(of:item.symbol) ?? 0
                color = UserDefaults.standard.integer(forKey:"fc15_color_" + item.id)
                let cents = CategoryPrefs.limit(family,item.id)
                if cents > 0 { budget = String(format:"%.2f",Double(cents)/100) }
            }
            .sheet(isPresented:$merging,onDismiss:{ if !target.isEmpty { confirm = true } }) {
                CategoryPicker(kind:item.type,current:item.id) { id in target = id == item.id ? "" : id }
            }
            .confirmationDialog(target.isEmpty ? "更新所有使用此分类的账单？" : "将「\(item.name)」全部移至「\(BillCategory.find(target).name)」？",isPresented:$confirm,titleVisibility:.visible) {
                Button("确认更新并同步家庭变更") { save() }
                Button("取消",role:.cancel) { target = "" }
            }
        }
    }
    private func save() {
        do {
            let value = budget.isEmpty ? 0 : MoneyFormat.parse(budget)
            guard let value else { throw LedgerError("请核对月预算") }
            var id = item.id
            if !target.isEmpty { id = target }
            else if custom {
                let clean = name.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
                guard CategoryCatalog.valid(clean), !BillCategory.all.contains(where: { $0.id != item.id && $0.type == item.type && CategoryCatalog.normalized($0.name) == CategoryCatalog.normalized(clean) }) else { throw LedgerError("请输入 1 至 16 个字符，名称不能重复") }
                id = "fc1.\(item.groupID).\(symbol)." + Data(clean.utf8).base64EncodedString()
            }
            if id != item.id {
                try DatabaseManager.shared.migrateCategory(item.id,to:id)
                CategoryCatalog.include([id])
                CategoryPrefs.replace(item.id,with:id)
                model.triggerRemoteSync(reason:"分类整理")
            }
            if target.isEmpty {
                UserDefaults.standard.set(value,forKey:CategoryPrefs.limitKey(family,id))
                UserDefaults.standard.set(color,forKey:"fc15_color_" + id)
            }
            rev += 1
            model.reload()
            dismiss()
        } catch { errorText = error.localizedDescription; target = "" }
    }
}
