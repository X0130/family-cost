import SwiftUI

struct WidgetOptions: View {
    let style: String
    let title: String
    @EnvironmentObject private var model: AppViewModel
    @AppStorage("fc161_widget_follows") private var follows = false
    @AppStorage("fc15_localOnly") private var local = false
    @AppStorage("fc_hide_amounts") private var hideAmounts = false
    @AppStorage("fc_faceid_lock_enabled_v1") private var appLock = false
    @AppStorage private var choice: String
    @AppStorage private var masked: Bool

    init(style:String,title:String) {
        self.style = style
        self.title = title
        _choice = AppStorage(wrappedValue:"家庭","fc18_book_" + style)
        _masked = AppStorage(wrappedValue:style == "Assets","fc18_hide_" + style)
    }

    private var ledger: String {
        if local { return "我的" }
        if style == "Today" && follows { return "跟随" }
        return choice
    }

    var body: some View {
        DisclosureGroup {
            if !local {
                Picker("账本", selection: Binding(get: { ledger }, set: { value in
                    choice = value
                    if style == "Today" { follows = value == "跟随" }
                    WidgetSnapshot.refresh(scope: model.scope)
                })) {
                    Text("家庭").tag("家庭")
                    Text("我的").tag("我的")
                    Text("跟随应用").tag("跟随")
                }
            }
            Toggle("隐藏金额", isOn: $masked)
                .onChange(of: masked) { WidgetSnapshot.refresh(scope: model.scope) }
            if !masked {
                Text(appLock || hideAmounts
                     ? "应用锁或全局隐藏金额已生效。关闭保护后，金额会显示在桌面，请注意隐私。"
                     : "所选账本的金额会显示在桌面，请注意隐私。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } label: {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    Text(ledger == "跟随" ? "跟随应用" : ledger)
                    if masked || hideAmounts || appLock {
                        Image(systemName: "eye.slash").accessibilityLabel("金额已隐藏")
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
    }
}
