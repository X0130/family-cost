import SwiftUI

// Like card order and archiving, display colors are a per-device preference.
struct WalletColor: Identifiable {
    let id: String
    let title: String
    let rgb: Int
    var color: Color {
        Color(red:Double(rgb >> 16) / 255,green:Double((rgb >> 8) & 255) / 255,blue:Double(rgb & 255) / 255)
    }
    static let palette: [Self] = [
        .init(id:"",title:"自动",rgb:0x535967),
        .init(id:"ocean",title:"海蓝",rgb:0x1558A1),
        .init(id:"denim",title:"靛蓝",rgb:0x404294),
        .init(id:"iris",title:"鸢尾紫",rgb:0x7341A1),
        .init(id:"berry",title:"莓果",rgb:0x9C356E),
        .init(id:"rose",title:"玫红",rgb:0xAE2950),
        .init(id:"red",title:"酒红",rgb:0xA02E35),
        .init(id:"orange",title:"柿橙",rgb:0xA4431D),
        .init(id:"amber",title:"琥珀",rgb:0x885A0F),
        .init(id:"cocoa",title:"可可",rgb:0x774C3D),
        .init(id:"olive",title:"橄榄绿",rgb:0x516629),
        .init(id:"pine",title:"松绿",rgb:0x1E6644),
        .init(id:"jade",title:"翡翠",rgb:0x007059),
        .init(id:"teal",title:"青碧",rgb:0x066671),
        .init(id:"sky",title:"湖蓝",rgb:0x126789),
        .init(id:"slate",title:"岩灰",rgb:0x485870),
        .init(id:"ink",title:"墨黑",rgb:0x242633)
    ]
    static func preference(_ accountID:String) -> String {
        UserDefaults.standard.string(forKey:"wallet.tint." + accountID) ?? ""
    }
    static func selected(_ accountID:String) -> Color? {
        let key = preference(accountID)
        return key.isEmpty ? nil : palette.first(where:{ $0.id == key })?.color
    }
    static func save(_ key:String, for accountID:String) {
        let defaults = UserDefaults.standard
        guard key != preference(accountID) else { return }
        if key.isEmpty { defaults.removeObject(forKey:"wallet.tint." + accountID) }
        else { defaults.set(key,forKey:"wallet.tint." + accountID) }
        defaults.set(defaults.integer(forKey:"wallet.tint.revision") + 1,forKey:"wallet.tint.revision")
    }
}

struct WalletColorPicker: View {
    @Binding var selection: String
    var body: some View {
        let current = WalletColor.palette.first(where:{ $0.id == selection })
        Section {
            DisclosureGroup {
                swatches
            } label: {
                LabeledContent("图标颜色") {
                    if let current, !current.id.isEmpty {
                        Circle().fill(current.color).frame(width:16,height:16).accessibilityHidden(true)
                    }
                    Text(current?.title ?? "自动")
                }
                .accessibilityHint("仅在本机显示")
            }
        }
    }

    private var swatches: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:44,maximum:56),spacing:4)],spacing:4) {
            ForEach(WalletColor.palette) { option in
                let chosen = selection == option.id
                Button {
                    selection = option.id
                } label: {
                    ZStack {
                        Circle().fill(option.color).frame(width:32,height:32)
                        if option.id.isEmpty {
                            Text("自动").font(.caption2.weight(.medium)).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.6).frame(width:30)
                        } else if chosen {
                            Image(systemName:"checkmark").font(.body.bold()).foregroundStyle(.white)
                        }
                        if chosen { Circle().strokeBorder(Color.primary,lineWidth:2).frame(width:40,height:40) }
                    }.frame(width:44,height:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}
