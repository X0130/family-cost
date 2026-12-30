import Foundation
import Vision
import ImageIO

enum HoldingVision {
    static func recognize(_ data:Data) throws -> [HoldingScan.Match] {
        let opts: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:4096
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,opts as CFDictionary) else {
            throw LedgerError("无法读取图片，请选择清晰的持仓截图")
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.004
        request.customWords = InvestmentKind.coins.map(\.rawValue)
        try VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> HoldingScan.Line? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return HoldingScan.Line(text:candidate.string,box:observation.boundingBox)
        }
        return HoldingScan.read(lines)
    }
}
