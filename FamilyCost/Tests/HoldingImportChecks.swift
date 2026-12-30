import AppKit

private func syntheticScreenshot(_ pairs:[(String,String)]) throws -> Data {
    let width = 1120, height = 1600
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,
                                        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                        colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
          let context = NSGraphicsContext(bitmapImageRep:bitmap) else { throw LedgerError("Test image unavailable") }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor(calibratedWhite:0.14,alpha:1).setFill()
    NSBezierPath(rect:NSRect(x:0,y:0,width:CGFloat(width),height:CGFloat(height))).fill()
    func draw(_ text:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ primary:Bool) {
        let font = NSFont.monospacedDigitSystemFont(ofSize:size,weight:primary ? .semibold : .regular)
        let color = primary ? NSColor.white : NSColor.lightGray
        (text as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:font,.foregroundColor:color])
    }
    for (index,pair) in pairs.enumerated() {
        let y = CGFloat(1450-index*290)
        draw(pair.0,146,y,42,true)
        draw(pair.1,728,y,42,true)
        draw("1,200.00 USDT",720,y-62,30,false)
        draw("-250.99 USDT (-4.34%)",535,y-125,30,false)
    }
    context.flushGraphics()
    guard let png = bitmap.representation(using:.png,properties:[:]) else { throw LedgerError("PNG unavailable") }
    return png
}

func verifyHoldingImport(_ items:[Holding]) throws {
    typealias Line = HoldingScan.Line
    func line(_ text:String,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat = 0.18) -> Line {
        Line(text:text,box:CGRect(x:x,y:y,width:w,height:0.018))
    }
    let lines = [line("BTC",0.13,0.8),line("0.00123456",0.72,0.799),line("2,003.67 USDT",0.64,0.77),
                 line("ETH",0.12,0.68),line("1.20000001",0.68,0.68),line("-10.23 USDT",0.64,0.64),
                 line("BNB 0.125",0.12,0.54,0.81),line("USDT",0.13,0.35),line("1,234.56780123",0.55,0.35),
                 line("OPG",0.14,0.2),line("0.20500012",0.71,0.2),line("0.05312345",0.7,0.17),line("USDT",0.9,0.17)]
    let result = HoldingScan.read(lines.reversed())
    precondition(result.map(\.kind) == InvestmentKind.coins)
    precondition(result.map(\.units) == ["0.00123456","1.20000001","0.125","1234.56780123","0.20500012"])
    for bad in ["0","-0.32","1.123456789","$50.00","10 USDT","24%","1,23","1:30","1.3.8"] {
        precondition(HoldingScan.read([line("BTC",0.17,0.6),line(bad,0.71,0.6)]).isEmpty)
    }
    precondition(HoldingScan.read(lines + lines).isEmpty)
    precondition(HoldingScan.read([line("BTC",0.12,0.8),line("1250",0.62,0.77)]).isEmpty)
    let edits = result.compactMap { HoldingImportLine(match:$0,items:items).edit }
    let updated = try HoldingEdit.apply(edits,to:items)
    precondition(updated.map(\.id) == items.map(\.id) && updated.map(\.units) == result.map(\.units))
    precondition(updated.allSatisfy { $0.movements?.count == 1 })
    precondition(result.allSatisfy { HoldingImportLine(match:$0,items:updated).edit == nil })
    precondition((try? HoldingEdit.apply(edits,to:updated)) == nil)
    let newLine = HoldingImportLine(match:result[0],items:[])
    precondition(newLine.edit?.original == nil && newLine.edit?.item.kind == .bitcoin)
    var ambiguous = HoldingImportLine(match:result[0],items:items + [Holding(kind:.bitcoin,units:"1")])
    precondition(ambiguous.edit == nil)
    ambiguous.chosen = items[0].id
    precondition(ambiguous.edit != nil)
    let personal = LedgerHolding(item:updated[0],shared:false)
    let transfer = try HoldingEdit.move(personal.item,from:personal)
    let removed = try HoldingEdit.apply([transfer.local],to:updated)
    let shared = try HoldingEdit.apply([transfer.family],to:[])
    precondition(removed.count == updated.count - 1 && shared.count == 1 && shared[0].id != personal.item.id)
    precondition(shared[0].movements?.first?.before == "" && shared[0].units == personal.item.units)
    let back = try HoldingEdit.move(shared[0],from:LedgerHolding(item:shared[0],shared:true))
    let returned = try HoldingEdit.apply([back.local],to:removed)
    let family = try HoldingEdit.apply([back.family],to:shared)
    precondition(returned.count == updated.count && family.isEmpty && returned.last?.movements == shared[0].movements)
    print("PASS: aligned quantities, valuation exclusion, duplicates, idempotent import, stale edit rejection and private/shared moves")
    let pairs = [("BTC","0.12345678"),("ETH","0.24567891"),("BNB","0.76453219"),("USDT","12.43567891"),("OPG","0.16543278")]
    let png = try syntheticScreenshot(pairs)
    do {
        let scan = try HoldingVision.recognize(png)
        print("Vision synthetic balances: " + scan.map { $0.kind.rawValue + " " + $0.units }.joined(separator:", "))
        fflush(stdout)
        precondition(scan.map(\.units) == pairs.map { $0.1 } && scan.map(\.kind) == InvestmentKind.coins)
        print("PASS: Vision recognized all five synthetic screenshot balances with 8 decimal places")
    } catch {
        print("::warning::Vision unavailable on this hosted Mac: \(error.localizedDescription)")
    }
}
