import SwiftUI

enum LedgerPalette {
    // Dynamic colors also resolve in sheets, where the system can elevate surfaces.
    private static func pair(_ day: UInt32, _ night: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red:CGFloat(rgb >> 16)/255, green:CGFloat((rgb >> 8) & 255)/255,
                           blue:CGFloat(rgb & 255)/255, alpha:1)
        })
    }

    static let paper = pair(0xF7F3EB,0x141412)
    static let panel = pair(0xFFFEFA,0x23231F)
    static let summary = pair(0xFFEFDA,0x34291E)
    static let pine = pair(0x176754,0x89D9B6)
    static let apricot = pair(0x97552B,0xFFC395)
    static let peach = pair(0xF7E6CE,0x493326)
    static let sage = pair(0xE3EEE6,0x2A4036)
    static let quiet = pair(0x6C665C,0xC4BEB0)
    static let neutral = pair(0xF1EDE5,0x37342E)
    static let command = pair(0xE9E4DB,0x3D3A34)
    static let outflow = pair(0x91411F,0xFFAC8B)
    static let balance = pair(0x445A78,0xAAC9FA)
    private static let up = pair(0xBD2636,0xFF8587)
    private static let down = pair(0x087441,0x69D89C)

    static func market<T: SignedNumeric & Comparable>(_ change:T) -> Color {
        change > 0 ? up : change < 0 ? down : .secondary
    }

    static func transaction(_ type:TransactionType) -> Color {
        switch type {
        case .expense: return outflow
        case .income, .refund: return pine
        case .transfer: return balance
        }
    }

    static func category(_ item:BillCategory) -> (ink:Color, fill:Color) {
        if item.type == .income || item.type == .refund { return (pine,sage) }
        switch item.parentID ?? item.id {
        case "dining","housing","shopping","entertainment","pet","pets": return (apricot,peach)
        case "groceries","medical","utilities": return (pine,sage)
        default: return (quiet,neutral)
        }
    }
}

// Decorative only. LedgerHomeView gives the amount the entire line if needed.
struct LedgerHouse: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let night = scheme == .dark
        Canvas { context, size in
            context.scaleBy(x:size.width/130,y:size.height/74)
            let leaf = night ? Color(red:0.38,green:0.48,blue:0.36) : Color(red:0.52,green:0.67,blue:0.52)
            let pine = night ? Color(red:0.24,green:0.39,blue:0.33) : Color(red:0.27,green:0.45,blue:0.38)
            let light = night ? Color(red:1,green:0.85,blue:0.52) : Color(red:0.95,green:0.66,blue:0.29)
            let roof = Color(red:0.73,green:0.38,blue:0.23)
            let wall = night ? Color(red:0.73,green:0.61,blue:0.48) : Color(red:1,green:0.987,blue:0.94)
            func oval(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ color:Color) {
                context.fill(Path(ellipseIn:CGRect(x:x,y:y,width:w,height:h)),with:.color(color))
            }
            func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ color:Color) {
                context.fill(Path(CGRect(x:x,y:y,width:w,height:h)),with:.color(color))
            }
            func polygon(_ points:[CGPoint],_ color:Color) {
                var path = Path()
                path.addLines(points)
                path.closeSubpath()
                context.fill(path,with:.color(color))
            }
            oval(31,10,24,24,light)
            if night {
                oval(26,6,23,23,LedgerPalette.summary)
                oval(18,22,2,2,light)
                oval(63,7,3,3,light)
                oval(78,14,2,2,light)
            }
            oval(10,49,116,20,leaf.opacity(0.33))
            oval(88,12,26,46,leaf)
            oval(103,29,23,32,pine)
            box(100,34,2,29,pine)
            box(76,17,6,14,roof)
            polygon([.init(x:43,y:40),.init(x:60,y:20),.init(x:77,y:40),.init(x:77,y:60),.init(x:43,y:60)],wall)
            box(76,39,19,21,wall)
            box(76,39,19,21,roof.opacity(0.25))
            polygon([.init(x:38,y:41),.init(x:58,y:18),.init(x:82,y:18),.init(x:100,y:41),.init(x:75,y:41),.init(x:59,y:23),.init(x:43,y:41)],roof)
            oval(56,32,7,7,light)
            oval(55,45,9,9,pine)
            box(55,49,9,11,pine)
            box(80,45,5,8,light)
            box(87,45,5,8,light)
            oval(30,46,17,16,pine)
            oval(21,52,14,11,leaf)
            oval(92,50,16,12,pine)
            oval(109,54,19,10,leaf)
            polygon([.init(x:55,y:60),.init(x:64,y:60),.init(x:79,y:70),.init(x:63,y:70)],LedgerPalette.summary)
        }
        .frame(width:104,height:59)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
