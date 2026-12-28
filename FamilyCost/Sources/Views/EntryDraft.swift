import Foundation
import CryptoKit

struct EntryDraft: Codable, Equatable {
    var family: Bool
    var type: TransactionType
    var amount, category, account, target, fee, note, merchant, tag, refund, sentence: String
    var date: Date
    var attachment: Data?
    var fixedCategory, fixedAccount: Bool
    var processed: String?

    private static func url(_ key:String) throws -> URL {
        let files = FileManager.default
        let base = try files.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        var folder = base.appendingPathComponent("EntryDrafts",isDirectory:true)
        try files.createDirectory(at:folder,withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let name = SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
        return folder.appendingPathComponent(name)
    }
    func write(_ key:String) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to:Self.url(key),options:[.atomic,.completeFileProtection])
    }
    static func read(_ key:String) throws -> EntryDraft? {
        let path = try url(key)
        guard FileManager.default.fileExists(atPath:path.path) else { return nil }
        return try PropertyListDecoder().decode(EntryDraft.self,from:Data(contentsOf:path))
    }
    static func clear(_ key:String) throws {
        let path = try url(key)
        if FileManager.default.fileExists(atPath:path.path) { try FileManager.default.removeItem(at:path) }
    }
}
