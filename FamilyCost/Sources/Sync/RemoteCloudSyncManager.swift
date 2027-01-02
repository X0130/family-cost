import CryptoKit
import Foundation
import Security

enum SyncTransportMode: String, CaseIterable, Identifiable {
    case offline = "仅本机"
    case hybrid = "双模（推荐）"
    case nasCloud = "仅 NAS"
    case localWifi = "仅同 Wi-Fi"

    var id: String { rawValue }
    var usesNAS: Bool { self == .nasCloud || self == .hybrid }
    var usesLocalWifi: Bool { self == .localWifi || self == .hybrid }

    static func parse(_ raw: String?) -> SyncTransportMode {
        #if FAMILY_TESTFLIGHT
        guard let raw else { return .offline }
        #else
        guard let raw else { return .hybrid }
        #endif
        if let exact = SyncTransportMode(rawValue: raw) { return exact }
        if raw.contains("仅 NAS") { return .nasCloud }
        if raw.contains("Wi-Fi") && raw.contains("仅") { return .localWifi }
        return .hybrid
    }
}

enum RemoteSyncProvider: String, CaseIterable, Identifiable {
    case customHTTP = "自建 NAS"
    case supabase = "Supabase"

    var id: String { rawValue }

    static func parse(_ raw: String?) -> RemoteSyncProvider {
        guard let raw else { return .customHTTP }
        if let exact = RemoteSyncProvider(rawValue: raw) { return exact }
        return raw.lowercased().contains("supabase") ? .supabase : .customHTTP
    }
}

/// Persists cloud sync configuration in iOS Keychain so IPA updates and reinstalls
/// with the same Apple ID never force the user to re-enter NAS URL / API Key / Family Code.
private enum KeychainSyncConfigStore {
    #if FAMILY_TESTFLIGHT
    private static let service = "com.x0130.familycost.sync.config.v1"
    #else
    private static let service = "com.familycost.sync.config.v1"
    #endif
    private static let account = "default"

    struct Payload: Codable {
        let syncMode: String
        let provider: String
        let endpointURL: String
        let apiKey: String
        let familyCode: String
        let memberName: String
    }

    static func save(_ payload: Payload) {
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    static func load() -> Payload? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return nil
        }
        return payload
    }
}

struct RemoteSyncConfig {
    var syncMode: SyncTransportMode = SyncTransportMode.parse(nil)
    var provider: RemoteSyncProvider
    var endpointURL: String
    var apiKey: String
    var familyCode: String

    var isConfigured: Bool {
        let urlOK = !endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let codeOK = !familyCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if provider == .supabase {
            return urlOK && codeOK && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return urlOK && codeOK
    }

    func needsReviewRetry(nasFailed:Bool, lanConnected:Bool) -> Bool {
        syncMode.usesNAS && isConfigured && nasFailed && !(syncMode.usesLocalWifi && lanConnected)
    }
}

// Only these descriptions reach the ledger. Never display a server response,
// a private endpoint, or a database error containing a bill.
enum FamilySyncIssue: Error, Equatable {
    case timeout, connection, access, endpoint, busy, format, incomplete, other

    static func classify(_ error: Error) -> Self {
        if let known = error as? Self { return known }
        if error is DecodingError { return .format }
        let e = error as NSError
        if e.domain == NSURLErrorDomain {
            switch e.code {
            case NSURLErrorTimedOut: return .timeout
            case NSURLErrorBadURL, NSURLErrorUnsupportedURL: return .endpoint
            default: return .connection
            }
        }
        if e.domain == "FamilyCost.RemoteSync" {
            switch e.code {
            case 401, 403: return .access
            case 404: return .endpoint
            case 408: return .timeout
            case 429, 500...599: return .busy
            default: return .other
            }
        }
        return .other
    }

    var title: String {
        switch self {
        case .timeout: return "家庭同步超时"
        case .connection: return "暂时连不上家庭同步服务"
        case .access: return "家庭同步验证失败"
        case .endpoint: return "请检查家庭同步地址"
        case .busy: return "家庭同步服务暂不可用"
        case .format: return "无法读取家庭同步数据"
        case .incomplete: return "部分小荷包通知未同步"
        case .other: return "家庭账单同步未完成"
        }
    }
}

enum ForegroundSyncPace: Equatable {
    case paused, standard, ledger, inbox

    // The existing relay exchanges a whole family snapshot. Limit the burst to
    // the first few checks when a member opens the ledger or review list.
    func seconds(after checks:Int) -> Int? {
        switch self {
        case .paused: return nil
        case .standard: return 15
        case .ledger, .inbox: return checks < 10 ? 3 : 6
        }
    }
}

/// Cellular-friendly (4G/5G/Wi-Fi) HTTPS sync manager for two-phone family accounting.
/// Works with free Apple ID signing (no paid iCloud/CloudKit entitlement required) and runs inside AppIntents.
actor RemoteCloudSyncManager {
    static let shared = RemoteCloudSyncManager()

    private static let kSyncMode = "remote_sync_transport_mode"
    private static let kProvider = "remote_sync_provider"
    private static let kEndpoint = "remote_sync_endpoint"
    private static let kApiKey = "remote_sync_api_key"
    private static let kFamilyCode = "remote_sync_family_code"

    private let defaults: UserDefaults
    private let session: URLSession
    private var isSyncing = false
    private var pendingSync = [CheckedContinuation<Void,Never>]()
    private var retryTask: Task<Void,Never>?
    private var failures = 0
    private var retryAfter = Date.distantPast
    private var lastLANBroadcast = Date.distantPast

    private func retryDelay(_ error: Error) -> Int? {
        let e = error as NSError
        let temporary = (e.domain == NSURLErrorDomain && [-1001,-1003,-1004,-1005,-1006,-1009].contains(e.code)) ||
            (e.domain == "FamilyCost.RemoteSync" && [408,429,500,502,503,504].contains(e.code))
        guard temporary || (error as? FamilySyncIssue) == .incomplete else { return nil }
        let delay = [5,15,45,90][min(failures,3)]
        failures = min(failures + 1,3)
        retryAfter = Date().addingTimeInterval(TimeInterval(delay))
        return delay
    }

    private(set) var lastStatusText: String = "未配置云同步地址（配置后支持双方 4G/5G 实时同步）"
    private(set) var isConnected: Bool = false
    private(set) var lastIssue: FamilySyncIssue?

    private init() {
        self.defaults = DatabaseManager.settings
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        cfg.allowsCellularAccess = true
        self.session = URLSession(configuration: cfg)
    }

    nonisolated func loadConfig() -> RemoteSyncConfig {
        let store = DatabaseManager.settings
        var endpoint = store.string(forKey: Self.kEndpoint) ?? ""
        var apiKey = store.string(forKey: Self.kApiKey) ?? ""
        var familyCode = store.string(forKey: Self.kFamilyCode) ?? ""
        var syncMode = SyncTransportMode.parse(store.string(forKey: Self.kSyncMode))
        var provider = RemoteSyncProvider.parse(store.string(forKey: Self.kProvider))

        // Auto-restore from iOS Keychain if UserDefaults was cleared by a fresh install / update
        if endpoint.isEmpty && familyCode.isEmpty, let saved = KeychainSyncConfigStore.load() {
            syncMode = SyncTransportMode.parse(saved.syncMode)
            provider = RemoteSyncProvider.parse(saved.provider)
            endpoint = saved.endpointURL
            apiKey = saved.apiKey
            familyCode = saved.familyCode
            store.set(syncMode.rawValue, forKey: Self.kSyncMode)
            store.set(provider.rawValue, forKey: Self.kProvider)
            store.set(endpoint, forKey: Self.kEndpoint)
            store.set(apiKey, forKey: Self.kApiKey)
            store.set(familyCode, forKey: Self.kFamilyCode)
            if !saved.memberName.isEmpty && DatabaseManager.shared.currentMemberName == "我" {
                DatabaseManager.shared.currentMemberName = saved.memberName
            }
        }

        return RemoteSyncConfig(
            syncMode: syncMode,
            provider: provider,
            endpointURL: endpoint,
            apiKey: apiKey,
            familyCode: familyCode
        )
    }

    func saveConfig(_ config: RemoteSyncConfig) {
        let cleanEndpoint = config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCode = config.familyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        defaults.set(config.syncMode.rawValue, forKey: Self.kSyncMode)
        defaults.set(config.provider.rawValue, forKey: Self.kProvider)
        defaults.set(cleanEndpoint, forKey: Self.kEndpoint)
        defaults.set(cleanKey, forKey: Self.kApiKey)
        defaults.set(cleanCode, forKey: Self.kFamilyCode)

        KeychainSyncConfigStore.save(
            KeychainSyncConfigStore.Payload(
                syncMode: config.syncMode.rawValue,
                provider: config.provider.rawValue,
                endpointURL: cleanEndpoint,
                apiKey: cleanKey,
                familyCode: cleanCode,
                memberName: DatabaseManager.shared.currentMemberName
            )
        )
        applyTransportLifecycle(for: config.syncMode)
    }

    nonisolated func applyTransportLifecycle(for mode: SyncTransportMode) {
        if mode.usesLocalWifi {
            MultipeerSyncManager.shared.start()
        } else {
            MultipeerSyncManager.shared.stop()
        }
    }

    static func generateFamilyCode() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let part1 = String((0..<4).map { _ in chars.randomElement()! })
        let part2 = String((0..<4).map { _ in chars.randomElement()! })
        return "FAM-\(part1)-\(part2)"
    }

    /// Syncs family state across the user's chosen transport(s): Local Wi-Fi LAN, NAS HTTPS, or Hybrid.
    nonisolated func lastFamilyCount() -> Int? {
        let config = loadConfig()
        guard config.isConfigured, config.provider == .customHTTP, config.syncMode.usesNAS,
              UserDefaults.standard.string(forKey:"fc15_remote_room") == Self.countRoom(config.familyCode) else { return nil }
        return UserDefaults.standard.object(forKey:"fc15_remote_count") as? Int
    }
    private static func countRoom(_ code: String) -> String {
        SHA256.hash(data: Data(code.uppercased().utf8)).map { String(format:"%02x",$0) }.joined()
    }
    func syncNow(reason: String = "自动同步", foregroundPoll:Bool = false) async {
        let config = loadConfig()
        if foregroundPoll {
            guard !isSyncing, Date() >= retryAfter,
                  config.syncMode.usesNAS, config.isConfigured else { return }
        }
        applyTransportLifecycle(for: config.syncMode)

        if config.syncMode == .offline {
            retryTask?.cancel()
            retryTask = nil
            await publishStatus(connected:false, text:"仅保存在本机，未开启家庭同步")
            return
        }
        var lanSynced = false
        if config.syncMode.usesLocalWifi && (!foregroundPoll || Date().timeIntervalSince(lastLANBroadcast) >= 15) {
            lastLANBroadcast = Date()
            lanSynced = MultipeerSyncManager.shared.broadcastFamilySnapshot()
        }

        if !config.syncMode.usesNAS {
            let connected = !MultipeerSyncManager.shared.connectedPeerNames.isEmpty
            await publishStatus(connected: connected, text: MultipeerSyncManager.shared.lastEventText)
            return
        }

        guard config.isConfigured else {
            if config.syncMode == .hybrid {
                let connected = !MultipeerSyncManager.shared.connectedPeerNames.isEmpty
                let text = connected
                    ? MultipeerSyncManager.shared.lastEventText
                    : "同 Wi-Fi 自动同步已开启（如需外出 4G/5G 同步，可补充 NAS 配置）"
                await publishStatus(connected: connected || lanSynced, text: text)
            } else {
                await publishStatus(connected: false, text: "请先填写 NAS 云同步地址与家庭同步口令")
            }
            return
        }
        guard !isSyncing else {
            // The shortcut can be suspended as soon as perform() returns.
            // Wait for a fresh snapshot, coalescing writes made during this request.
            await withCheckedContinuation { pendingSync.append($0) }
            return
        }
        retryTask?.cancel()
        retryTask = nil
        isSyncing = true
        defer {
            isSyncing = false
            if !pendingSync.isEmpty {
                let waiting = pendingSync
                pendingSync.removeAll()
                Task {
                    await self.syncNow(reason: "补发同步期间的变更")
                    for request in waiting { request.resume() }
                }
            }
        }

        let roomHash = sha256Hex(config.familyCode.uppercased())

        do {
            switch config.provider {
            case .supabase:
                try await syncViaSupabase(config: config, roomHash: roomHash, reason: reason)
            case .customHTTP:
                try await syncViaCustomHTTP(config: config, roomHash: roomHash, reason: reason)
            }
        } catch {
            // Cancelling a view refresh is not evidence of a broken connection.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            let issue = FamilySyncIssue.classify(error)
            if let delay = retryDelay(error) {
                retryTask = Task {
                    do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                    let live = loadConfig()
                    guard !Task.isCancelled,live.syncMode.usesNAS,live.provider == config.provider,
                          live.endpointURL == config.endpointURL,live.familyCode == config.familyCode else { return }
                    // syncNow cancels any pending timer. Detach this expired
                    // timer first or URLSession inherits a cancelled task.
                    retryTask = nil
                    await syncNow(reason:"断线重试")
                }
                await publishStatus(connected:false,text:"\(issue.title)，\(delay) 秒后重试",issue:issue)
            } else {
                await publishStatus(connected:false,text:issue.title,issue:issue)
            }
        }
    }

    // MARK: - Supabase PostgREST Sync

    private struct SupabaseRoomRow: Codable {
        let room_hash: String
        let payload: FamilySyncPacket
        let updated_at: Int64
    }

    private func syncViaSupabase(config: RemoteSyncConfig, roomHash: String, reason: String) async throws {
        let base = config.endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let getURL = URL(string: "\(base)/rest/v1/family_sync_rooms?room_hash=eq.\(roomHash)&select=room_hash,payload,updated_at") else {
            throw URLError(.badURL)
        }

        var getReq = URLRequest(url: getURL)
        getReq.httpMethod = "GET"
        getReq.setValue(config.apiKey, forHTTPHeaderField: "apikey")
        getReq.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")

        let (getData, getResp) = try await session.data(for: getReq)
        try validateHTTP(getResp)

        var incomingMerged = 0
        let rows = try JSONDecoder().decode([SupabaseRoomRow].self, from: getData)
        if
           let remote = rows.first {
            incomingMerged = try DatabaseManager.shared.applyFamilySyncPacket(remote.payload)
        }

        // A later upload failure must not hide notices already committed locally.
        await announceIncoming(incomingMerged)
        let mergedLocal = try DatabaseManager.shared.makeSanitizedFamilySyncPacket()
        let upsertRow = SupabaseRoomRow(
            room_hash: roomHash,
            payload: mergedLocal,
            updated_at: Int64(Date().timeIntervalSince1970)
        )

        guard let postURL = URL(string: "\(base)/rest/v1/family_sync_rooms?on_conflict=room_hash") else {
            throw URLError(.badURL)
        }
        var postReq = URLRequest(url: postURL)
        postReq.httpMethod = "POST"
        postReq.setValue(config.apiKey, forHTTPHeaderField: "apikey")
        postReq.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
        postReq.httpBody = try JSONEncoder().encode(upsertRow)

        let (_, postResp) = try await session.data(for: postReq)
        try validateHTTP(postResp)

        try DatabaseManager.shared.markDelivered(mergedLocal)
        await finishSync(incomingMerged: incomingMerged, reason: reason)
    }

    // MARK: - Custom HTTPS Sync Server (Cloudflare Worker / Node / Cloud Function)

    private func syncViaCustomHTTP(config: RemoteSyncConfig, roomHash: String, reason: String) async throws {
        let base = config.endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/v1/family/\(roomHash)") else {
            throw URLError(.badURL)
        }

        let localPacket = try DatabaseManager.shared.makeSanitizedFamilySyncPacket()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            req.setValue(config.apiKey, forHTTPHeaderField: "X-API-Key")
        }
        req.httpBody = try JSONEncoder().encode(localPacket)

        let (data, resp) = try await session.data(for: req)
        try validateHTTP(resp)

        var incomingMerged = 0
        do {
            let remoteMerged = try JSONDecoder().decode(FamilySyncPacket.self, from: data)
            incomingMerged = try DatabaseManager.shared.applyFamilySyncPacket(remoteMerged)
            await announceIncoming(incomingMerged)
            try DatabaseManager.shared.markDelivered(remoteMerged)
            guard PocketWire.acknowledged(localPacket.familyTransactions, by: remoteMerged.familyTransactions) else {
                throw FamilySyncIssue.incomplete
            }
            let count = remoteMerged.familyTransactions.filter { !$0.isDeleted && $0.duplicateOf == nil && !$0.unresolvedTransfer }.count
            UserDefaults.standard.set(count,forKey:"fc15_remote_count")
            UserDefaults.standard.set(roomHash,forKey:"fc15_remote_room")
        }

        await finishSync(incomingMerged: incomingMerged, reason: reason)
    }

    private func finishSync(incomingMerged: Int, reason: String) async {
        failures = 0
        retryAfter = .distantPast
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "fc_last_nas_success")
        let timeStr = Self.shortTimeString()
        let msg = incomingMerged > 0
            ? "已通过移动网络同步（\(timeStr) · 合并 \(incomingMerged) 条更新）"
            : "云端已同步（\(timeStr) · \(reason)）"
        await publishStatus(connected: true, text: msg)
    }

    private func announceIncoming(_ incomingMerged: Int) async {
        if incomingMerged > 0 {
            await MainActor.run {
                NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
            }
        }
    }

    private func publishStatus(connected: Bool, text: String, issue:FamilySyncIssue? = nil) async {
        isConnected = connected
        lastIssue = issue
        lastStatusText = text
        await MainActor.run {
            NotificationCenter.default.post(name: .familyCostSyncStatusDidChange, object: nil)
        }
    }

    private func validateHTTP(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "FamilyCost.RemoteSync", code: http.statusCode)
        }
    }

    private func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func shortTimeString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}
