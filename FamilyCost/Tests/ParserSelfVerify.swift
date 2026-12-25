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

        print("ALL_14_SWIFT_PARSER_CHECKS_PASSED")
    }
}
