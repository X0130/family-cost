import CoreGraphics
import Foundation

// Minimal TransactionType shim matching Models.swift for standalone parser verification
enum TransactionType: String {
    case expense, income, transfer, refund
}

// Re-import real PaymentLayoutParser & BankTextParser via swiftc multi-file compilation
@main
struct ParserSelfVerify {
    static func main() {
        // 1. Standard WeChat Pay screenshot
        let wx = [
            OCRLine(text: "支付成功", box: CGRect(x: 0.35, y: 0.80, width: 0.30, height: 0.035)),
            OCRLine(text: "山姆会员商店", box: CGRect(x: 0.30, y: 0.72, width: 0.40, height: 0.030)),
            OCRLine(text: "¥328.50", box: CGRect(x: 0.25, y: 0.62, width: 0.50, height: 0.068)),
            OCRLine(text: "支付方式", box: CGRect(x: 0.08, y: 0.44, width: 0.22, height: 0.025)),
            OCRLine(text: "微信亲属卡", box: CGRect(x: 0.65, y: 0.44, width: 0.27, height: 0.025))
        ]
        guard let r1 = PaymentLayoutParser.parse(wx), r1.amountCents == 32850, r1.merchant == "山姆会员商店", r1.paymentMethod == "微信亲属卡" else {
            fputs("FAIL: standard WeChat Pay parse\n", stderr); exit(1)
        }
        var pocketReceipt = wx
        pocketReceipt[4] = OCRLine(text:"支付宝小荷包",box:wx[4].box)
        let pocket = PaymentLayoutParser.parse(pocketReceipt)
        precondition(pocket?.channel == .alipay && pocket?.paymentMethod == "支付宝小荷包")

        // 2. Non-standard Meituan takeaway order (must pick 实付款 46.80, not discount, and extract item note)
        let takeaway = [
            OCRLine(text: "老乡鸡(软件园店)", box: CGRect(x: 0.18, y: 0.82, width: 0.60, height: 0.030)),
            OCRLine(text: "肥西老母鸡汤", box: CGRect(x: 0.10, y: 0.66, width: 0.40, height: 0.025)),
            OCRLine(text: "满减优惠 -¥11.20", box: CGRect(x: 0.10, y: 0.52, width: 0.50, height: 0.025)),
            OCRLine(text: "配送费 ¥3.00", box: CGRect(x: 0.10, y: 0.45, width: 0.40, height: 0.025)),
            OCRLine(text: "实付款", box: CGRect(x: 0.10, y: 0.34, width: 0.20, height: 0.030)),
            OCRLine(text: "¥46.80", box: CGRect(x: 0.70, y: 0.34, width: 0.22, height: 0.038))
        ]
        guard let r2 = PaymentLayoutParser.parse(takeaway), r2.amountCents == 4680, r2.suggestedNote.contains("肥西老母鸡汤") else {
            fputs("FAIL: takeaway fallback parse\n", stderr); exit(1)
        }

        // 3. Accidental chat screenshot must be ignored
        let chat = [
            OCRLine(text: "家庭群 (3)", box: CGRect(x: 0.30, y: 0.85, width: 0.40, height: 0.03)),
            OCRLine(text: "晚上回家吃什么", box: CGRect(x: 0.10, y: 0.60, width: 0.50, height: 0.03))
        ]
        guard PaymentLayoutParser.parse(chat) == nil else {
            fputs("FAIL: accidental chat screenshot was not ignored\n", stderr); exit(1)
        }

        // 4. Zero-touch Bank SMS parsing
        let sms = "【工商银行】您尾号6019储蓄卡04月12日微信快捷支付支出人民币264.00元，交易对方：山姆会员商店。"
        guard let r4 = BankTextParser.parse(content: sms, sender: "95588"),
              r4.amountCents == 26400,
              r4.paymentMethod == "工商银行(6019)",
              r4.merchant == "山姆会员商店" else {
            fputs("FAIL: bank SMS parse\n", stderr); exit(1)
        }

        // 5. Verification code SMS must be ignored
        let otp = "【招商银行】您的动态密码验证码为882190，切勿泄露。"
        guard BankTextParser.parse(content: otp, sender: "95555") == nil else {
            fputs("FAIL: OTP SMS was not ignored\n", stderr); exit(1)
        }

        // 6. Real China Merchants Bank (95555) credit & debit SMS templates
        let cmbCredit = "您尾号8821的招行信用卡12日19:22消费人民币328.50元（山姆会员商店）。[招商银行]"
        guard let r6 = BankTextParser.parse(content: cmbCredit, sender: "95555"),
              r6.amountCents == 32850,
              r6.merchant == "山姆会员商店",
              r6.paymentMethod == "招商银行(8821)" else {
            fputs("FAIL: CMB credit card SMS parse\n", stderr); exit(1)
        }

        let cmbDebitIn = "您账户6019于04月12日19:22他行转入人民币5000.00，余额17345.67[招商银行]"
        guard let r7 = BankTextParser.parse(content: cmbDebitIn, sender: "95555"),
              r7.amountCents == 500000,
              r7.type == .income,
              r7.paymentMethod == "招商银行(6019)" else {
            fputs("FAIL: CMB debit transfer-in SMS parse\n", stderr); exit(1)
        }

        let cmbQuickPayNoYuan = "您账户8821于12月24日20:15快捷支付32.50，余额1234.56[招商银行]"
        guard let r8 = BankTextParser.parse(content: cmbQuickPayNoYuan, sender: "106980095555"),
              r8.amountCents == 3250,
              r8.paymentMethod == "招商银行(8821)" else {
            fputs("FAIL: CMB quick pay without yuan parse\n", stderr); exit(1)
        }

        let cmbWithdrawNoYuan = "您账户8821于12月24日20:15支取100.00，余额1134.56[招商银行]"
        guard let r9 = BankTextParser.parse(content: cmbWithdrawNoYuan, sender: "106980095555"),
              r9.amountCents == 10000,
              r9.paymentMethod == "招商银行(8821)" else {
            fputs("FAIL: CMB withdraw without yuan parse\n", stderr); exit(1)
        }

                // 10. Full masked card number 6225****8821 must extract 8821 (NOT BIN 6225!)
        let maskedBin = "【招商银行】您卡号6225****8821于2026年12月25日10:30快捷支付人民币88.50元，余额2345.67。"
        guard let r10 = BankTextParser.parse(content: maskedBin, sender: "95555"),
              r10.paymentMethod == "招商银行(8821)",
              r10.amountCents == 8850 else {
            fputs("FAIL: masked BIN 6225****8821 mis-parsed card number\n", stderr); exit(1)
        }

        // 11. Single-asterisk account *8821 with year 2026 must extract 8821 (NOT 2026!)
        let singleStar = "您账户*8821于2026年12月25日09:15银联快捷支付人民币45.00，余额980.00[招商银行]"
        guard let r11 = BankTextParser.parse(content: singleStar, sender: "95555"),
              r11.paymentMethod == "招商银行(8821)",
              r11.amountCents == 4500 else {
            fputs("FAIL: single asterisk *8821 parse\n", stderr); exit(1)
        }

        // 12. 尾号为*8821 format
        let tailStar = "您尾号为*8821的招行信用卡12月25日消费人民币120.00元（瑞幸咖啡）。[招商银行]"
        guard let r12 = BankTextParser.parse(content: tailStar, sender: "95555"),
              r12.paymentMethod == "招商银行(8821)",
              r12.merchant == "瑞幸咖啡",
              r12.amountCents == 12000 else {
            fputs("FAIL: tail star 尾号为*8821 parse\n", stderr); exit(1)
        }

        // 13. 尾号(8821) format
        let tailParen = "【招商银行】您尾号(8821)储蓄卡支出52.30元，当前余额1000.00元。"
        guard let r13 = BankTextParser.parse(content: tailParen, sender: "95555"),
              r13.paymentMethod == "招商银行(8821)",
              r13.amountCents == 5230 else {
            fputs("FAIL: tail paren 尾号(8821) parse\n", stderr); exit(1)
        }

        // 14. Account followed by year 2026年 must NOT mis-parse 2026 as card number
        let yearTrap = "您的招商银行账户2026年12月25日支出人民币50.00元，余额950.00元。"
        guard let r14 = BankTextParser.parse(content: yearTrap, sender: "95555"),
              r14.paymentMethod == "招商银行",
              r14.amountCents == 5000 else {
            fputs("FAIL: year 2026 mis-parsed as card number\n", stderr); exit(1)
        }

                // 15. GPT Case 01: 3-tier channel merchant "财付通-微信支付-示例停车平台"
        let case01 = "【招商银行】您账户1234于05月08日09:10在财付通-微信支付-示例停车平台快捷支付10.00元，余额65.67"
        guard let r15 = BankTextParser.parse(content: case01, sender: "95555"),
              r15.amountCents == 1000,
              r15.paymentMethod == "招商银行(1234)",
              r15.merchant == "示例停车平台",
              r15.type == .expense else {
            fputs("FAIL: Case 01 3-tier merchant parse\n", stderr); exit(1)
        }

        // 16. GPT Case 02: Comma-formatted amount 1,234.56 (must NOT pick balance 120.00)
        let case02 = "【招商银行】您账户1234于05月08日09:11快捷支付1,234.56，余额120.00"
        guard let r16 = BankTextParser.parse(content: case02, sender: "95555"),
              r16.amountCents == 123456,
              r16.paymentMethod == "招商银行(1234)" else {
            fputs("FAIL: Case 02 comma amount 1,234.56 parse\n", stderr); exit(1)
        }

        // 17. GPT Case 03: WeChat transfer refund 0.01 must be .refund (NOT .income or .transfer)
        let case03 = "【招商银行】您账户1234于05月08日09:12在财付通-微信支付-微信转账退款0.01元，余额120.01"
        guard let r17 = BankTextParser.parse(content: case03, sender: "95555"),
              r17.amountCents == 1,
              r17.type == .refund else {
            fputs("FAIL: Case 03 WeChat transfer refund parse\n", stderr); exit(1)
        }

        // 18. GPT Case 04: Payment OTP SMS must be strictly blocked as sensitive
        let case04 = "【示例银行】您账户1234支付10.00元的验证码为000000，请勿泄露"
        guard BankTextParser.isSensitiveOrOTP(case04), BankTextParser.parse(content: case04) == nil else {
            fputs("FAIL: Case 04 payment OTP SMS was not blocked\n", stderr); exit(1)
        }

        // 19. GPT Case 05: Failed payment & marketing promo must be blocked
        let case05a = "【示例银行】支付失败，未扣款，可用余额999.00元"
        let case05b = "【招商银行】周末用招行卡消费满100减20，快来参与！"
        guard BankTextParser.parse(content: case05a) == nil, BankTextParser.parse(content: case05b) == nil else {
            fputs("FAIL: Case 05 failed payment or marketing promo was not blocked\n", stderr); exit(1)
        }

        // 20. Reversed-and-refunded notice must NOT be mistakenly blocked as failed
        let refundKeep = "【招商银行】您尾号1234的信用卡交易已撤销并退回人民币35.00元。"
        guard let r20 = BankTextParser.parse(content: refundKeep), r20.type == .refund, r20.amountCents == 3500 else {
            fputs("FAIL: Case 20 reversed-and-refunded was dropped\n", stderr); exit(1)
        }

                // 21. User real CMB Alipay SMS: 在支付宝-**瑜快捷支付0.01元
        let realAli1 = "【招商银行】您账户9571于12月26日12:42在支付宝-**瑜快捷支付0.01元，余额65.66"
        guard let r21 = BankTextParser.parse(content: realAli1, sender: "95555"),
              r21.amountCents == 1,
              r21.paymentMethod == "招商银行(9571)",
              r21.merchant == "支付宝 · **瑜",
              r21.channel == .alipay,
              r21.suggestedNote == "通过支付宝付款",
              r21.externalEventId?.hasPrefix("sms-local:") == true else {
            fputs("FAIL: Real CMB Alipay **瑜 SMS parse\n", stderr); exit(1)
        }

        // 22. User real CMB Alipay transfer SMS: 在支付宝-支付宝-转账-**瑜快捷支付0.01元
        let realAli2 = "【招商银行】您账户9571于12月26日12:27在支付宝-支付宝-转账-**瑜快捷支付0.01元，余额65.67"
        guard let r22 = BankTextParser.parse(content: realAli2, sender: "95555"),
              r22.amountCents == 1,
              r22.paymentMethod == "招商银行(9571)",
              r22.merchant == "支付宝转账 · **瑜",
              r22.type == .expense,
              r22.externalEventId?.hasPrefix("sms-local:") == true, r21.externalEventId != r22.externalEventId else {
            fputs("FAIL: Real CMB Alipay transfer SMS parse\n", stderr); exit(1)
        }

        // 23. Two consecutive 0.01 WeChat transfers in the same minute with different balances must have distinct event IDs
        let realWx1 = "【招商银行】您账户9571于12月26日13:01在财付通-微信支付-微信转账快捷支付0.01元，余额65.64"
        let realWx2 = "【招商银行】您账户9571于12月26日13:01在财付通-微信支付-微信转账快捷支付0.01元，余额65.63"
        guard let r23a = BankTextParser.parse(content: realWx1, sender: "95555"),
              let r23b = BankTextParser.parse(content: realWx2, sender: "95555"),
              r23a.merchant == "微信转账",
              r23a.channel == .wechatPay,
              r23a.suggestedNote == "通过微信支付付款",
              r23a.externalEventId != r23b.externalEventId else {
            fputs("FAIL: Consecutive same-minute WeChat transfers distinct balance event IDs\n", stderr); exit(1)
        }

        func capture(_ lines:[String]) -> [OCRLine] {
            lines.enumerated().map { i, s in
                OCRLine(text:s,box:CGRect(x:0.1,y:0.95-Double(i)*0.035,width:0.4,height:0.02))
            }
        }
        let feed = capture(["支付消息","商户一","11：25","付款成功","￥ 2．00","查看详情","付款方式 余额宝",
                            "测试药房","11:19","付款成功","¥","35.90","付款方式 测试卡(0000)","你有最高10元红包待领取",
                            "支付宝小荷包","09:44","转入成功","¥1.00","查看详情","付款方式余额宝","转账"])
        guard CaptureParser.needsReview(feed),
              case let .payments(payments, missing) = CaptureParser.parse(Array(feed.reversed())),
              payments.count == 3, missing == 0, payments[1].bill.merchant == "测试药房",
              payments[1].bill.paymentMethod.contains("测试卡"), payments[0].clock == "11:25",
              payments.map({$0.bill.amountCents}) == [200,3590,100], payments[2].bill.type == .transfer,
              payments[2].bill.paymentMethod == "余额宝" else { fatalError("payment feed grouping") }
        let reference = ISO8601DateFormatter().date(from:"2025-01-01T09:30:00Z")!
        let datedFeed = capture(["支付消息","今天","便利店","09:01","付款成功","¥10.00",
            "昨天","小吃店","23:59","付款成功","¥12.00","早餐店","08:10","付款成功","¥4.00",
            "茶饮店12月30日15:05","付款成功","¥8.00","书店2024-12-2912:30","付款成功","¥36.00"])
        guard case let .payments(dated,0) = CaptureParser.parse(datedFeed,now:reference) else {
            fatalError("multi-day feed recognition")
        }
        let expectedTimes = ["2025-01-01T01:01:00Z","2024-12-31T15:59:00Z","2024-12-31T00:10:00Z",
                             "2024-12-30T07:05:00Z","2024-12-29T04:30:00Z"]
        precondition(dated.map { $0.bill.created } == expectedTimes.map { ISO8601DateFormatter().date(from:$0) })
        precondition(dated.map { $0.bill.merchant } == ["便利店","小吃店","早餐店","茶饮店","书店"])
        precondition(payments.allSatisfy { $0.bill.created == nil })
        let invalidDates = capture(["支付消息","店铺甲","2024-02-3014:10","付款成功","¥9.00",
                                    "店铺乙","今天22:01","付款成功","¥8.00"])
        guard case let .payments(dubious,0) = CaptureParser.parse(invalidDates,now:reference),
              dubious.count == 2, dubious.allSatisfy({ $0.bill.ambiguousPaymentTime && $0.bill.created == nil })
        else { fatalError("invalid and future dates must require review") }
        print("MULTI_DAY_CAPTURE_CHECKS_PASSED")
        let loan = capture(["我的贷款","最近应还（元）O最近还款日","1，234·562029.02.21","未还本金总计：99，999·00",
                            "场景消费贷","最近应还(元):1,234.56最近还款日:2029一02一21"])
        guard case let .loan(plan) = CaptureParser.parse(loan) else { fatalError("combined loan rows") }
        precondition(plan.cents == 123456, "next payment")
        precondition(plan.principal == 9999900, "reference balance")
        precondition(Calendar.current.component(.day,from:plan.due) == 21, "OCR date separators")
        let sample = capture(["最近应还(元):1,000.00最近还款日:2029-02-21","未还本金:47,000.20"])
        guard case let .loan(estimated) = CaptureParser.parse(sample) else { fatalError("period estimate") }
        precondition(estimated.periods(monthly:100000) == 47)
        precondition(estimated.periods(monthly:0) == nil)
        precondition(estimated.periods(monthly:1) == nil)
        precondition(estimated.periods(monthly:200000) == 24)
        let explicit = capture(["最近应还(元):1,000.00最近还款日:2029-02-21","未还本金:47,000.20","剩余期数：50期"])
        guard case let .loan(listed) = CaptureParser.parse(explicit) else { fatalError("stated periods") }
        precondition(listed.periods(monthly:100000) == 50)
        let original = capture(["最近应还(元):1,000.00最近还款日:2029-02-21","贷款总额:70,000.00"])
        guard case let .loan(initial) = CaptureParser.parse(original) else { fatalError("original balance") }
        precondition(initial.periods(monthly:100000) == nil)
        let dateOnly = capture(["最近应还(元):1,234.56最近还款日:2029一02一21"])
        guard case .loan = CaptureParser.parse(dateOnly) else { fatalError("Chinese dash separator") }
        let topOnly = capture(["最近应还（元）O最近还款日","1，234·562029.02.21","未还本金总计：99，999·00"])
        guard case .loan = CaptureParser.parse(topOnly) else { fatalError("side by side amount and date") }
        for (index, invalid) in [
            ["我的贷款","未还本金 99,999.00","最近还款日 2029-02-21"],
            ["我的贷款","最近应还(元):121.00","最近还款日 2029-02-30"],
            ["支付消息","测试","10:30","付款失败","¥22.00","红包10元"],
            ["支付消息","商店","10:30","付款成功","你有最高10元红包待领取"]
        ].enumerated() {
            guard case .unreadable = CaptureParser.parse(capture(invalid)) else { fatalError("unsafe draft \(index)") }
        }
        for action in ["转入成功","转出成功","转账成功"] {
            let single = capture(["支付宝小荷包",action,"¥3.50","付款方式 余额宝"])
            guard CaptureParser.needsReview(single), case let .payments(rows, _) = CaptureParser.parse(single),
                  rows.count == 1, rows[0].bill.type == .transfer, rows[0].clock == nil else {
                fatalError("single transfer must be reviewed")
            }
        }
        let dueOnly = capture(["应还款","¥28.00","付款方式 余额宝"])
        guard CaptureParser.needsReview(loan), CaptureParser.needsReview(dueOnly),
              case .unreadable = CaptureParser.parse(dueOnly) else { fatalError("never post a loan notice") }
        let chargeDetail = capture(["账单详情","-2.00","交易成功","付款方式余额宝 >","商品说明 2.0元充电_12345678_1-平台代收",
                                    "支付奖励立即领取4积分","收单机构测试支付公司","收款方全称 测试物业服务有限公司","更多","2026年度总结"])
        guard let captured = ScreenshotPolicy.automaticBill(chargeDetail), captured.merchant == "测试物业服务有限公司",
              captured.amountCents == 200, captured.type == .expense, captured.suggestedNote == "充电" else { fatalError("charge detail") }
        var splitCharge = chargeDetail
        splitCharge[7] = OCRLine(text:"收款方全称",box:CGRect(x:0.04,y:0.32,width:0.21,height:0.02))
        splitCharge.append(OCRLine(text:"甲方服务公司",box:CGRect(x:0.4,y:0.32,width:0.43,height:0.02)))
        precondition(ScreenshotPolicy.automaticBill(splitCharge)?.merchant == "甲方服务公司")
        precondition(ScreenshotPolicy.dailyIndex(["固定储蓄","日常消费","消费账户"]) == 1)
        precondition(ScreenshotPolicy.dailyIndex(["日常消费", "日常消费账户"]) == nil)
        precondition(ScreenshotPolicy.dailyIndex(["消费账户"]) == nil)
        precondition(ScreenshotPolicy.automaticBill(feed) == nil && ScreenshotPolicy.automaticBill(loan) == nil)
        precondition(ScreenshotPolicy.automaticBill(wx)?.merchant == "山姆会员商店")
        precondition(ScreenshotPolicy.automaticBill(takeaway)?.amountCents == 4680)
        for screen in [["付款失败","¥36.00","付款方式余额宝"],["待付款","订单金额¥80.00","立即支付"],
                       ["账单详情","付款方式余额宝","仅限 45 积分","2026年度总结"],["收款方全称","订单金额¥2.00"]] {
            precondition(ScreenshotPolicy.automaticBill(capture(screen)) == nil)
        }
        let spaced = capture(["支付成功","甲店","¥ 12.34","支付方式 余额宝"])
        precondition(ScreenshotPolicy.automaticBill(spaced)?.amountCents == 1234)
        let unpaid = capture(["待支付","¥ 12.34","付款方式 余额宝","商品说明 充电"])
        precondition(ScreenshotPolicy.automaticBill(unpaid) == nil)
        let orderNo = "2024021200000000000000001234"
        let familyDetail = ["00:36","账单详情","甲乙（甲乙）","2024-02-12 00:16","−18.00","交易成功",
                            "转账说明 转出到余额","账单分类 账户存取 >","创建时间 2024-02-12 00:16:52",
                            "订单号 " + orderNo,"账单备注 打车 >","收起","账单动态"]
        let parking = ["智能截图记账","昨天 23:42","-3.00","交易成功","转账说明 转出到余额",
                       "账单分类 账户存取 >","反馈与投诉","创建时间 2024-02-12","23:42:19",
                       "订单号 " + orderNo,"账单备注 停车 >","收起","账单动态"]
        guard let covered = ScreenshotPolicy.automaticBill(capture(parking)) else { fatalError("obscured receipt") }
        precondition(covered.payerLabel == PaymentOrder.unknownPayer && covered.amountCents == 300)
        precondition(covered.merchant == "停车" && covered.orderKey == PaymentOrder.key(orderNo,type:.expense))
        precondition(covered.created == ISO8601DateFormatter().date(from:"2024-02-12T15:42:19Z"))
        precondition(PaymentOrder.aliases(covered.payerLabel).isEmpty)
        let namedParking = ["账单详情","示例甲(示例乙)昨天 23:42"] + Array(parking.dropFirst(2))
        precondition(ScreenshotPolicy.automaticBill(capture(namedParking))?.payerLabel == "示例甲(示例乙)")
        for (index,change) in [(3,"交易失败"),(7,"创建时间 不清晰"),(9,"订单号 2024****"),(10,"账单备注 转账")] {
            var bad = parking
            bad[index] = change
            precondition(ScreenshotPolicy.automaticBill(capture(bad)) == nil)
        }
        print("Obscured parking receipt checks passed")
        let familyLines = capture(familyDetail)
        guard let payerBill = ScreenshotPolicy.automaticBill(familyLines),
              payerBill.amountCents == 1800, payerBill.type == .expense,
              payerBill.suggestedNote == "打车", payerBill.merchant == "打车",
              payerBill.created == ISO8601DateFormatter().date(from:"2024-02-11T16:16:52Z"),
              payerBill.orderKey == PaymentOrder.key(orderNo,type:.expense),
              !payerBill.orderKey.contains(orderNo),
              case let .payments(payerRows,_) = CaptureParser.parse(familyLines),
              payerRows.first?.bill.orderKey == payerBill.orderKey else { fatalError("household detail extraction") }
        let roster = ["mine":"本人甲","other":"甲乙"]
        precondition(PaymentOrder.member(payerBill.payerLabel,among:roster) == "other")
        precondition(PaymentOrder.member("昵称(甲乙)",among:roster) == "other")
        precondition(PaymentOrder.member("甲乙",among:["a":"甲乙","b":"甲乙"]) == nil)
        precondition(PaymentOrder.member("乙丙",among:roster) == nil)
        precondition(PaymentOrder.member("本人甲(甲乙)",among:roster) == nil)
        let normalOrder = capture(["支付宝","支付成功","某打车平台","-18.00","交易订单号",orderNo,"付款方式 余额宝"])
        let sameKey = ScreenshotPolicy.automaticBill(normalOrder)?.orderKey ?? ""
        precondition(!sameKey.isEmpty && sameKey == payerBill.orderKey)
        precondition(PaymentOrder.sharedID(sameKey) == PaymentOrder.sharedID(payerBill.orderKey))
        precondition(PaymentOrder.sharedID(sameKey) != PaymentOrder.sharedID(PaymentOrder.key(orderNo+"9",type:.expense)))
        for (i, bad) in [(4,"+18.00"),(5,"交易失败"),(6,"转账说明 转入余额"),(7,"账单分类 账户转账"),
                          (8,"创建时间 2024-02-30 00:16:52"),(9,"订单号20240212****1234"),(10,"账单备注 添加备注")] {
            var changed = familyDetail
            changed[i] = bad
            precondition(ScreenshotPolicy.automaticBill(capture(changed)) == nil, "unsafe member expense \(i)")
        }
        precondition(PaymentOrder.alipayKey(["商户订单号"+orderNo]) == "")
        precondition(PaymentOrder.alipayKey(["订单号"+orderNo,"订单号"+orderNo]) == "")
        precondition(PaymentOrder.key(orderNo,type:.transfer) == sameKey)
        precondition(PaymentOrder.key(orderNo,type:.refund) != sameKey)
        precondition(PaymentOrder.key(orderNo,type:.income) != sameKey)
        precondition(PaymentOrder.key(orderNo,type:.expense,channel:.wechatPay) != sameKey)
        precondition(!payerBill.priorTransfer.isEmpty && payerBill.priorTransfer != sameKey)
        precondition(payerBill.priorTransfer == PaymentOrder.priorTransferKey(orderNo))
        let split = capture(["账单详情","甲乙(甲乙)","2024-02-12 00:16","-18.00","交易成功",
                             "转账说明","转出到余额","账单分类","账户存取","创建时间","2024-02-12 00:16:52",
                             "订单号",orderNo,"账单备注","打车","收起"])
        precondition(ScreenshotPolicy.automaticBill(split)?.orderKey == sameKey)
        func shortcut(_ input:String) -> ParsedBill? {
            ScreenshotPolicy.automaticBill(ScreenshotPolicy.shortcutLines(Data(input.utf8)))
        }
        let shortcutOrder = shortcut(familyDetail.joined(separator:"\n"))
        precondition(shortcutOrder?.orderKey == sameKey && shortcutOrder?.amountCents == 1800)
        let shortcutCharge = shortcut("账单详情\r\n−2.00\r\n交易成功\r\n付款方式\r\n余额宝\r\n收款方全称\r\n测试物业服务有限公司")
        precondition(shortcutCharge?.amountCents == 200 && shortcutCharge?.merchant == "测试物业服务有限公司")
        let shortcutPay = shortcut("支付成功\n山姆会员商店\n￥\n328.50\n支付方式\n微信亲属卡")
        precondition(shortcutPay?.merchant == "山姆会员商店" && shortcutPay?.amountCents == 32850)
        let discount = ["支付成功","订单金额￥100","实付￥88（已优惠）"]
        precondition(shortcut(discount.joined(separator:"\n")) == nil)
        precondition(ScreenshotPolicy.automaticBill(capture(discount)) == nil)
        precondition(shortcut("支付成功\n订单金额￥100\n实际支付：\n￥88（已优惠）") == nil)
        precondition(shortcut("支付成功\n实付金额：\n￥88.00")?.amountCents == 8800)
        let integerText = "支付成功\n超市\n￥\n28\n付款方式\n余额宝"
        precondition(shortcut(integerText)?.amountCents == 2800)
        if let data = integerText.data(using:.utf16) {
            precondition(ScreenshotPolicy.automaticBill(ScreenshotPolicy.shortcutLines(data))?.amountCents == 2800)
        }
        for raw in ["支付失败\n¥2.00\n支付方式 余额宝", "支付成功\n验证码123456\n¥2.00",
                    "支付成功\n¥12.30\n订单金额¥24.00", "交易成功\n实付金额¥4.50\n总计￥100.00", "我的贷款\n最近应还\n2,999.00",
                    "支付消息\n支付成功\n¥2.00\n支付成功\n¥2.00", "支付成功\n¥2.00\n\u{0}"] {
            precondition(shortcut(raw) == nil)
        }
        precondition(ScreenshotPolicy.shortcutLines(Data(repeating:65,count:32769)).isEmpty)
        for state in ["退款失败","退款申请处理中","退款已受理","退款预计明天到账","退款未到账","退款成功，预计到账"] {
            precondition(BankTextParser.parse(content:"【银行】" + state + "，金额18.00元，余额88.00元") == nil)
            precondition(shortcut("账单详情\n" + state + "\n￥18.00") == nil)
        }
        let credited = BankTextParser.parse(content:"【银行】尾号1234退款已到账18.00元，余额88.00元")
        precondition(credited?.type == .refund && credited?.amountCents == 1800)
        precondition(shortcut("账单详情\n退款已到账\n￥18.00")?.type == .refund)
        let partialRefund = BankTextParser.parse(content:"原消费100元，退款已到账18元，余额200元")
        precondition(partialRefund?.type == .refund && partialRefund?.amountCents == 1800)
        precondition(BankTextParser.needsRefundReview("退款已到账18元，退款已到账12元"))
        precondition(BankTextParser.parse(content:"原消费100元，退款已到账，余额100元") == nil)
        let prior = shortcut("支付成功\n测试门店\n￥18.00\n付款时间\n2024-12-31 23:59:52\n创建时间2024-12-30 14:01:52")
        precondition(prior?.created == ISO8601DateFormatter().date(from:"2024-12-31T15:59:52Z"))
        let splitTime = shortcut("支付成功\n门店\n￥18.00\n交易时间：2024年12月31日\n23:59")
        precondition(splitTime?.created == ISO8601DateFormatter().date(from:"2024-12-31T15:59:00Z"))
        for invalid in ["2024-02-30 12:00","2099-01-01 12:00","2024-11-11","2024-11-11 18:30\n付款时间2024-11-12 18:30"] {
            precondition(shortcut("支付成功\n门店\n￥18.00\n付款时间" + invalid) == nil)
        }
        let refundDetail = ["账单详情","退款成功","便利店","实付￥100.00","退款金额￥18.00"]
        for detail in [refundDetail, ["账单详情","退款已到账","退款金额","￥18.00","实付￥100.00"],
                       ["账单详情","退款成功","实际退款金额：18.00元","原付款￥100.00"]] {
            let image = capture(detail)
            let credit = ScreenshotPolicy.automaticBill(image)
            precondition(credit?.type == .refund && credit?.amountCents == 1800)
            guard case let .payments(items,_) = CaptureParser.parse(image),
                  items.count == 1, items[0].bill.amountCents == 1800 else { fatalError("Incorrect refund in review") }
        }
        precondition(shortcut(refundDetail.joined(separator:"\n")) == nil)
        for detail in [refundDetail + ["退款金额￥5.00"], ["账单详情","退款成功","实付￥100.00"],
                       ["账单详情","退款成功","退款金额不清","￥100.00"]] {
            let image = capture(detail)
            precondition(ScreenshotPolicy.automaticBill(image) == nil)
            precondition(PaymentLayoutParser.parse(image)?.ambiguousRefundAmount == true)
        }
        let unclearDate = capture(["支付成功","便利店","￥18.00","付款时间2024-12-3X 23:59"])
        guard case let .payments(unclearItems,_) = CaptureParser.parse(unclearDate),
              unclearItems.first?.bill.ambiguousPaymentTime == true else { fatalError("Lost date warning") }
        precondition(ScreenshotPolicy.automaticBill(unclearDate) == nil)
        print("PAYMENT_DATE_AND_REFUND_CHECKS_PASSED")
        print("SHORTCUT_TEXT_CHECKS_PASSED")
        print("FAMILY_ORDER_CHECKS_PASSED")
        print("SCREENSHOT_RECEIPT_CHECKS_PASSED")
        #if POCKET_TESTS
        let detailLines = PocketStatement.screenshot(familyLines).rows
        precondition(detailLines.count == 1 && detailLines[0].type == .expense && detailLines[0].merchant == "打车")
        precondition(detailLines[0].member == payerBill.payerLabel && detailLines[0].date == payerBill.created)
        precondition(detailLines[0].order == PocketStatement.orderKey(orderNo,type:.expense) && detailLines[0].order == sameKey)
        let filtered = PocketStatement.screenshot(feed)
        let mixed = capture(["支付消息","甲店","11:25","付款成功","¥12.50","付款方式支付宝小荷包(家用)",
                             "个人","11:19","付款成功","¥14.90","付款方式余额宝"])
        let screened = PocketStatement.screenshot(mixed)
        precondition(screened.rows.count == 1 && screened.rows[0].cents == 1250 && screened.ignored == 1)
        precondition(filtered.rows.count == 1 && filtered.rows[0].incoming && filtered.rows[0].type == .transfer)
        let list = capture(["支付宝小荷包","收支明细","今日余额¥123.00","2025年2月2日","早餐店-12.50","09:06","转入+1,000.00","11:20","原路退款+3.01","12:15"])
        let pocketList = PocketStatement.screenshot(list)
        precondition(pocketList.rows.map(\.cents) == [1250,100000,301])
        precondition(pocketList.rows.map(\.type) == [.expense,.transfer,.refund])
        precondition(PocketStatement.calendar.component(.day,from:pocketList.rows[0].date) == 2)
        precondition(PocketStatement.calendar.component(.month,from:pocketList.rows[2].date) == 2)
        precondition(PocketStatement.screenshot(capture(["账单明细","餐饮-23.00","08:44"])).rows.isEmpty)
        let exampleCSV = """
        支付宝交易明细
        交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额（元）,收/付款方式,交易状态,交易订单号,商家订单号,备注
        2025-02-02 10:11:04,餐饮,"甲,乙",abc,咖啡,支出,22.00,支付宝小荷包(家用),交易成功,111222333444,,
        2025-02-02 10:11:04,餐饮,个人,abc,小荷包,支出,22.00,余额宝,交易成功,111222333445,,
        2025-02-02 10:11:04,餐饮,失败,abc,咖啡,支出,22.00,支付宝小荷包,交易关闭,111222333446,,
        2025-02-02 11:15:00,转账,支付宝小荷包,abc,转入,支出,55.00,余额宝,交易成功,111222333447,,
        2025-02-02 11:30:00,退款,甲店,abc,退款,收入,3.00,小荷包,退款成功,111222333448,,
        """
        let csv = PocketStatement.csv(exampleCSV)!
        precondition(csv.rows.count == 3 && csv.rows[0].merchant == "甲,乙" && csv.ignored == 2)
        precondition(csv.rows[1].type == .transfer && csv.rows[1].incoming && csv.rows[2].type == .refund)
        let partialCSV = """
        交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额（元）,收/付款方式,交易状态,交易订单号,商家订单号,备注
        2025-02-02 10:00:00,购物,甲店,abc,文具,支出,100.00,小荷包,已部分退款,111222333450,,
        2025-02-02 13:00:00,退款,甲店,abc,退款,收入,18.00,小荷包,退款成功,111222333451,,
        2025-02-02 14:00:00,退款,甲店,abc,退款,收入,18.00,小荷包,退款处理中,111222333452,,
        """
        let partial = PocketStatement.csv(partialCSV)
        precondition(partial?.rows.map(\.type) == [.expense,.refund] && partial?.rows.map(\.cents) == [10000,1800])
        let knownOrder = csv.rows[0].order
        precondition(knownOrder.hasPrefix("order:") && !knownOrder.contains("111222333444"))
        var lookup = PocketIndex()
        func key(_ order:String,_ seconds:Double) -> PocketKey {
            PocketKey(id:"a",order:order,cents:2200,type:.expense,date:csv.rows[0].date.addingTimeInterval(seconds),merchant:"店铺",pocket:true)
        }
        lookup.add(key(knownOrder,0))
        precondition(lookup.match(key(knownOrder,1000)).exact)
        precondition(lookup.match(key("another",0)).clear)
        precondition(!lookup.match(key("",-45)).clear && lookup.match(key("",160)).clear)
        var priorIndex = PocketIndex()
        priorIndex.add(PocketKey(id:"transfer",order:payerBill.priorTransfer,cents:1800,type:.transfer,
                                 date:csv.rows[0].date,merchant:"小荷包",pocket:true))
        let sameExpense = PocketKey(id:"expense",order:sameKey,cents:1800,type:.expense,date:csv.rows[0].date,
                                    merchant:"打车",pocket:true,priorTransfer:payerBill.priorTransfer)
        precondition(priorIndex.match(sameExpense).exact && priorIndex.match(sameExpense).existingID == "transfer")
        print("ORDER_RECONCILIATION_CHECKS_PASSED")
        let hiddenOrder = exampleCSV.replacingOccurrences(of:"111222333444",with:"111***444")
        precondition(PocketStatement.csv(hiddenOrder)?.rows.first?.order == "")
        precondition(PocketStatement.csv("交易时间,金额,交易对方\n2025-03-04,5,小荷包") == nil)
        let personalList = capture(["18:00","账单明细","支付宝小荷包","-12.50","09:32","个人午餐-52.00","10:00"])
        precondition(PocketStatement.screenshot(personalList).rows.isEmpty)
        precondition(PocketStatement.screenshot(capture(["18:00","小荷包明细","午餐-20.00","12:30"])).rows.count == 1)
        let uncertain = PocketMatch(possible:["existing"])
        precondition(uncertain.retainedChoice(false,previous:PocketMatch()) == false)
        precondition(PocketMatch().retainedChoice(false,previous:uncertain) == false)
        precondition(uncertain.retainedChoice(true,previous:PocketMatch()) == nil)
        print("POCKET_IMPORT_CHECKS_PASSED")
        #endif
        print("CAPTURE_DRAFT_CHECKS_PASSED")
        print("ALL_24_SWIFT_PARSER_CHECKS_PASSED")
    }
}
