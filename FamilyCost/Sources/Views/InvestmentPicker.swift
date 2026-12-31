import SwiftUI

struct InvestmentPicker: View {
    @Binding var selection: InvestmentKind
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let width:CGFloat = typeSize.isAccessibilitySize ? 180 : (typeSize >= .xxLarge ? 124 : 79)
        LazyVGrid(columns:[GridItem(.adaptive(minimum:width),spacing:8)],spacing:8) {
            ForEach(InvestmentKind.allCases,id:\.self) { kind in
                let selected = selection == kind
                Button { selection = kind } label: {
                    VStack(spacing:6) {
                        InvestmentIcon(kind:kind,size:24)
                        Text(kind.label).font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth:.infinity,minHeight:68)
                    .padding(.vertical,4)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius:14,style:.continuous).fill(.tint).opacity(0.08)
                        }
                    }
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius:14,style:.continuous).strokeBorder(.tint,lineWidth:1.5)
                        }
                    }
                    .overlay(alignment:.topTrailing) {
                        if selected {
                            Image(systemName:"checkmark.circle.fill").font(.system(size:14))
                                .foregroundStyle(.tint).padding(5).accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.label)
                .accessibilityIdentifier("holding.kind." + kind.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection,trigger:selection)
    }
}

struct InvestmentIcon: View {
    let kind: InvestmentKind
    let size: CGFloat

    private var fill: Color {
        switch kind {
        case .bitcoin: return Color(red:0.97,green:0.57,blue:0.09)
        case .ethereum: return Color(red:0.39,green:0.49,blue:0.90)
        case .bnb: return Color(red:0.94,green:0.71,blue:0.02)
        case .usdt: return Color(red:0.00,green:0.61,blue:0.57)
        case .opg: return Color(red:0.02,green:0.31,blue:0.39)
        case .gold: return LedgerPalette.peach
        case .other: return LedgerPalette.sage
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(fill)
            switch kind {
            case .gold: Image(systemName:"square.stack.3d.up.fill").foregroundStyle(LedgerPalette.apricot)
            case .bitcoin: Image(systemName:"bitcoinsign").rotationEffect(.degrees(12))
            case .opg:
                ForEach(0..<2,id:\.self) { i in
                    RoundedRectangle(cornerRadius:size * 0.10)
                        .stroke(Color(red:0.72,green:0.95,blue:1),lineWidth:size * 0.05)
                        .frame(width:size * 0.54,height:size * 0.54)
                        .rotationEffect(.degrees(Double(i)*45))
                }
                Circle().fill(.white).frame(width:size * 0.15,height:size * 0.15)
            case .other: Image(systemName:"chart.bar.fill").foregroundStyle(LedgerPalette.pine)
            case .ethereum, .bnb, .usdt:
                CoinGlyph(kind:kind)
                    .fill(kind == .ethereum ? AnyShapeStyle(LinearGradient(
                        stops:[.init(color:.white,location:0.5),.init(color:.white.opacity(0.65),location:0.5)],
                        startPoint:.leading,endPoint:.trailing)) : AnyShapeStyle(Color.white))
                    .frame(width:size,height:size)
            }
        }
        .foregroundStyle(.white)
        .font(.system(size:size * 0.57,weight:.semibold))
        .frame(width:size,height:size)
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.08),lineWidth:0.5) }
        .accessibilityHidden(true)
    }
}

// Draw the marks on a 24-point grid so every size works offline.
private struct CoinGlyph: Shape {
    let kind: InvestmentKind
    func path(in rect:CGRect) -> Path {
        var path = Path()
        func polygon(_ points: [(CGFloat,CGFloat)]) {
            path.addLines(points.map { CGPoint(x:$0.0 * rect.width / 24,y:$0.1 * rect.height / 24) })
            path.closeSubpath()
        }
        switch kind {
        case .ethereum:
            polygon([(12,2.5),(17.5,12),(12,15),(6.5,12)])
            polygon([(6.5,13.4),(12,16.4),(17.5,13.4),(12,21.5)])
        case .bnb:
            polygon([(6.6,9),(12,3.6),(17.4,9),(15.2,11.2),(12,8),(8.8,11.2)])
            polygon([(6.6,15),(8.8,12.8),(12,16),(15.2,12.8),(17.4,15),(12,20.4)])
            for x: CGFloat in [5.8,12,18.2] {
                polygon([(x,10),(x+2,12),(x,14),(x-2,12)])
            }
        case .usdt:
            polygon([(5,5.5),(19,5.5),(19,8.5),(13.6,8.5),(13.6,19.5),(10.4,19.5),(10.4,8.5),(5,8.5)])
            let ring = CGRect(x:rect.width * 0.16,y:rect.height * 0.44,width:rect.width * 0.68,height:rect.height * 0.13)
            path.addPath(Path(ellipseIn:ring).strokedPath(StrokeStyle(lineWidth:rect.width / 26)))
        default: break
        }
        return path
    }
}

#Preview("理财品种") {
    Form { InvestmentPicker(selection:.constant(.ethereum)) }
}
