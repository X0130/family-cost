import SwiftUI

struct WidgetOptions: View {
    let style: String
    let title: String
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc161_widget_follows") private var follows = false
    @AppStorage("fc15_localOnly") private var local = false
    @AppStorage private var choice: String
    @AppStorage private var masked: Bool

    init(style:String,title:String) {
        self.style = style
        self.title = title
        _choice = AppStorage(wrappedValue:"家庭","fc18_book_" + style)
        _masked = AppStorage(wrappedValue:style == "Assets","fc18_hide_" + style)
    }
    var body: some View {
        DisclosureGroup(title) {
            if !local {
                Picker("账本",selection:Binding(get:{ style == "Today" && follows ? "跟随" : choice },set:{ value in
                    choice = value
                    if style == "Today" { follows = value == "跟随" }
                    WidgetSnapshot.refresh(scope:model.scope)
                })) {
                    ForEach(["家庭","我的","跟随"],id:\.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
            }
            Toggle("隐藏小组件金额",isOn:$masked).onChange(of:masked) { WidgetSnapshot.refresh(scope:model.scope) }
            if !masked { Text("所选账本金额会显示在桌面，请注意隐私。").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
