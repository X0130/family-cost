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
        let badge = LedgerPalette.category(category)
        Group {
            if enabled, let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: category.symbol).font(.body.weight(.medium)).foregroundStyle(badge.ink) }
        }.frame(width: 38, height: 38).background(badge.fill).clipShape(Circle())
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
    @Environment(\.dynamicTypeSize) private var typeSize
    var label: String
    var size = 2000
    var receive: (Data) -> Void
    @State private var picked: PhotosPickerItem?
    @State private var camera = false
    @State private var error = ""
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            PhotosPicker(selection: $picked, matching: .images) {
                Label(label, systemImage: "photo").frame(minHeight: 44)
            }
            if size > 200 && UIImagePickerController.isSourceTypeAvailable(.camera) {
                if !typeSize.isAccessibilitySize { Spacer() }
                Button { camera = true } label: { Label("拍照", systemImage: "camera").frame(minHeight: 44) }
            }
        }.buttonStyle(.borderless).tint(.primary)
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

private struct ReceiptPreview: View {
    let image: UIImage
    @State private var zoom = false
    @State private var scale: CGFloat = 1

    var body: some View {
        Button { scale = 1; zoom = true } label: {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 160)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看附件")
        .sheet(isPresented: $zoom) {
            NavigationStack {
                GeometryReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: proxy.size.width * scale)
                            .frame(minHeight: proxy.size.height)
                            .accessibilityLabel("账单附件")
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(scale == 1 ? "放大" : "缩小") { scale = scale == 1 ? 2.5 : 1 }.tint(.primary)
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { zoom = false } }
                }
            }
        }
    }
}

struct BillMedia: View {
    let tx: TransactionRecord
    @AppStorage("fc_logo_revision") private var version = 0
    @State private var attachment: Data?
    @State private var failure = ""
    var body: some View {
        Section {
            DisclosureGroup("附件和商户图标" + (attachment == nil ? "" : " · 1 张")) {
                if let attachment, let image = UIImage(data: attachment) {
                    ReceiptPreview(image: image)
                    Button("移除附件", role: .destructive) { write(nil, logo: false) }.buttonStyle(.borderless)
                } else { PhotoInput(label: "添加附件") { write($0, logo: false) } }
                PhotoInput(label: "设置商户图标", size: 128) { write($0, logo: true) }
                if LocalMedia.data(tx.merchant, logo: true) != nil {
                    Button("恢复分类图标") { write(nil, logo: true) }.buttonStyle(.borderless)
                }
                Text("同名商户共用图标。照片只存本机，不同步给家人，也不含在 JSON 备份中。删除账单后仍保留照片供恢复。")
                    .font(.footnote).foregroundStyle(.secondary)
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
            if let photo, let image = UIImage(data: photo) { ReceiptPreview(image: image) }
            PhotoInput(label: photo == nil ? "从相册选取" : "更换照片") { photo = $0 }
            if busy { ProgressView("正在识别小票…") }
            if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("照片只存本机，不同步给家人。")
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
        if photo != nil && !lines.isEmpty {
            Section("核对小票") {
                LabeledContent("商户") {
                    TextField("商户名称", text: $store, axis: .vertical)
                        .lineLimit(1...3).multilineTextAlignment(.trailing)
                }
                LabeledContent("实付金额") {
                    TextField("0.00", text: $price).keyboardType(.decimalPad)
                        .font(.headline.monospacedDigit()).multilineTextAlignment(.trailing)
                }
                Button("填入商户和金额") { fill(store, price) }
                    .disabled((MoneyFormat.parse(price) ?? 0) <= 0)
                DisclosureGroup("识别原文") {
                    Text("点选一行可替换商户或金额。").font(.footnote).foregroundStyle(.secondary)
                    ForEach(lines.indices, id: \.self) { index in
                        let text = lines[index]
                        let amount = ReceiptTotals.price(text)
                        Button {
                            if let amount { price = amount } else { store = text }
                        } label: {
                            Text(text).font(.subheadline).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(amount == nil ? "填入商户" : "填入实付金额")
                    }
                }
            }
        }
        if photo != nil {
            Section { Button("移除照片", role: .destructive) { photo = nil } }
        }
    }
}
