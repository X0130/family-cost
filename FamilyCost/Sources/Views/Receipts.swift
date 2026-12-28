import SwiftUI
import PhotosUI
import Vision
import CryptoKit
import ImageIO

enum LocalMedia {
    static func url(_ id: String, logo: Bool = false) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("LocalReceipts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent((logo ? "logo-" : "bill-") + key + ".jpg")
    }
    static func data(_ id: String, logo: Bool = false) -> Data? {
        guard let path = try? url(id, logo: logo) else { return nil }
        return try? Data(contentsOf: path)
    }
    static func save(_ data: Data?, id: String, logo: Bool = false) throws {
        let path = try url(id, logo: logo)
        if let data { try data.write(to: path, options: [.atomic, .completeFileProtection]) }
        else if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }
    static func shrink(_ raw: Data, size: Int) throws -> Data {
        let opts: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize:size, kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceCreateThumbnailWithTransform:true]
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary),
              let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.87) else { throw LedgerError("照片无法读取") }
        return data
    }
    static func receipt(_ raw: Data) throws -> [String] {
        let req = VNRecognizeTextRequest()
        req.recognitionLanguages = ["zh-Hans","en-US"]
        req.recognitionLevel = .accurate
        try VNImageRequestHandler(data: raw, options: [:]).perform([req])
        return req.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
    }
}

struct MerchantBadge: View {
    let tx: TransactionRecord
    @AppStorage("fc_icons_v13") private var enabled = true
    @AppStorage("fc_logo_revision") private var version = 0
    @State private var image: UIImage?
    var body: some View {
        let category = BillCategory.find(tx.categoryId)
        Group {
            if enabled, let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: category.symbol).font(.body.weight(.medium)).foregroundStyle(category.tint) }
        }.frame(width: 38, height: 38).background(category.tint.opacity(0.12)).clipShape(Circle())
        .task(id: "\(version)-\(enabled)-\(tx.merchant)") {
            image = nil
            guard enabled else { return }
            let name = tx.merchant
            let data = await Task.detached { LocalMedia.data(name, logo: true) }.value
            if !Task.isCancelled, let data { image = UIImage(data: data) }
        }
    }
}

struct PhotoInput: View {
    var label: String
    var size = 2000
    var receive: (Data) -> Void
    @State private var picked: PhotosPickerItem?
    @State private var camera = false
    @State private var error = ""
    var body: some View {
        HStack {
            PhotosPicker(selection: $picked, matching: .images) { Label(label, systemImage: "photo") }
            Spacer()
            if size > 200 && UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { camera = true } label: { Label("拍照", systemImage: "camera") }
            }
        }.buttonStyle(.borderless)
        .fullScreenCover(isPresented: $camera) {
            ReceiptCamera { image in
                camera = false
                if let image, let data = image.jpegData(compressionQuality: 0.95) { Task { await convert(data) } }
            }.ignoresSafeArea()
        }
        .task(id: picked) {
            guard let item = picked else { return }
            do {
                guard let raw = try await item.loadTransferable(type: Data.self) else { throw LedgerError("没有读到照片") }
                await convert(raw)
            } catch { self.error = error.localizedDescription }
            picked = nil
        }
        if !error.isEmpty { Text(error).foregroundStyle(.red) }
    }
    private func convert(_ raw: Data) async {
        do {
            let limit = size
            let data = try await Task.detached { try LocalMedia.shrink(raw, size: limit) }.value
            if !Task.isCancelled { error = ""; receive(data) }
        } catch { self.error = error.localizedDescription }
    }
}

private struct ReceiptCamera: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void
    func makeCoordinator() -> Delegate { Delegate(done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Delegate: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey:Any]) {
            done(info[.originalImage] as? UIImage)
        }
    }
}

struct BillMedia: View {
    let tx: TransactionRecord
    @AppStorage("fc_logo_revision") private var version = 0
    @State private var attachment: Data?
    @State private var failure = ""
    @State private var zoom = false
    @State private var scale: CGFloat = 1
    var body: some View {
        Section {
            DisclosureGroup("附件和商户图标" + (attachment == nil ? "" : " · 1 张")) {
                if let attachment, let image = UIImage(data: attachment) {
                    Button { zoom = true } label: { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 200) }
                        .buttonStyle(.borderless)
                        .sheet(isPresented: $zoom) {
                            NavigationStack {
                                ScrollView([.horizontal,.vertical]) {
                                    Image(uiImage: image).resizable().scaledToFit().frame(width: 320 * scale)
                                }
                                .toolbar {
                                    Button(scale == 1 ? "放大" : "缩小") { scale = scale == 1 ? 2.5 : 1 }
                                    Button("完成") { zoom = false }
                                }
                            }
                        }
                    Button("移除附件", role: .destructive) { write(nil, logo: false) }.buttonStyle(.borderless)
                } else { PhotoInput(label: "添加附件") { write($0, logo: false) } }
                PhotoInput(label: "设置商户图标", size: 128) { write($0, logo: true) }
                if LocalMedia.data(tx.merchant, logo: true) != nil {
                    Button("恢复分类图标") { write(nil, logo: true) }.buttonStyle(.borderless)
                }
                Text("同名商户共用图标。照片仅在本机，不随家庭同步或 JSON 备份。删除账单时保留照片供恢复。").font(.footnote).foregroundStyle(.secondary)
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
        }.task(id: tx.id) { attachment = LocalMedia.data(tx.id) }
    }
    private func write(_ data: Data?, logo: Bool) {
        do {
            try LocalMedia.save(data, id: logo ? tx.merchant : tx.id, logo: logo)
            if logo { version += 1 } else { attachment = data }
            failure = ""
        } catch { failure = error.localizedDescription }
    }
}

struct ScanPanel: View {
    @Binding var photo: Data?
    let fill: (String,String) -> Void
    @State private var lines = [String]()
    @State private var busy = false
    @State private var error = ""
    @State private var price = ""
    @State private var store = ""
    var body: some View {
        Section {
            PhotoInput(label: photo == nil ? "扫描小票或添加附件" : "更换附件") { photo = $0 }
            if photo != nil {
                if busy { ProgressView("本机识别中") }
                if !lines.isEmpty {
                    DisclosureGroup("核对小票 · \(lines.count) 行") {
                        TextField("商户", text: $store)
                        TextField("实付金额", text: $price).keyboardType(.decimalPad)
                        Button("填入商户和金额") { fill(store, price) }.disabled((MoneyFormat.parse(price) ?? 0) <= 0).buttonStyle(.borderless)
                        ForEach(lines.indices, id: \.self) { i in
                            let text = lines[i]
                            Button(text) {
                                if let amount = ReceiptTotals.price(text) { price = amount }
                                else { store = text }
                            }.font(.caption).buttonStyle(.borderless)
                        }
                    }
                }
                if !error.isEmpty { Text(error).font(.footnote) }
                Text("点识别行可选金额或商户，保存后附图仅留在本机。").font(.caption).foregroundStyle(.secondary)
                Button("不附照片", role: .destructive) { photo = nil }.buttonStyle(.borderless)
            }
        }.task(id: photo) {
            lines = []; error = ""; busy = false
            guard let data = photo else { return }
            busy = true
            do {
                let result = try await Task.detached { try LocalMedia.receipt(data) }.value
                guard !Task.isCancelled else { return }
                lines = result
                store = result.first ?? ""
                price = ReceiptTotals.total(result) ?? ""
                if result.isEmpty { error = "未识别出文字，可手动记账并保留照片。" }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { busy = false }
        }
    }
}
