import Foundation
import MultipeerConnectivity

extension Notification.Name {
    static let familyCostDataDidChange = Notification.Name("FamilyCostDataDidChange")
    static let familyCostSyncStatusDidChange = Notification.Name("FamilyCostSyncStatusDidChange")
}

/// Automatic encrypted peer-to-peer sync over same Wi-Fi / LAN / Bluetooth.
/// Reuses DatabaseManager's sanitized FamilySyncPacket and field-level revision merge.
final class MultipeerSyncManager: NSObject {
    static let shared = MultipeerSyncManager()
    #if FAMILY_TESTFLIGHT
    private static let serviceType = "famcost-tf"
    #else
    private static let serviceType = "famcost-sync"
    #endif

    private let peerID: MCPeerID
    private let session: MCSession
    private let advertiser: MCNearbyServiceAdvertiser
    private let browser: MCNearbyServiceBrowser

    private(set) var connectedPeerNames: [String] = []
    private(set) var lastEventText: String = "等待同一 Wi-Fi 下的配偶手机..."
    private(set) var isRunning: Bool = false

    private override init() {
        let displayName = "iPhone-\(DatabaseManager.shared.currentMemberId.prefix(4))"
        self.peerID = MCPeerID(displayName: displayName)
        self.session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        self.advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: nil, serviceType: Self.serviceType)
        self.browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
        super.init()
        self.session.delegate = self
        self.advertiser.delegate = self
        self.browser.delegate = self
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        notifyStatus(connectedPeerNames.isEmpty ? "正在自动搜索同一 Wi-Fi / 局域网内的配偶手机..." : "局域网已连接（\(connectedPeerNames.count) 台）")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
        connectedPeerNames = []
        notifyStatus("局域网同步已关闭")
    }

    func restartDiscovery() {
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        isRunning = true
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        notifyStatus("正在重新搜索同一 Wi-Fi 下的配偶手机...")
    }

    /// Broadcasts privacy-sanitized family ledger packet to connected spouse iPhone(s).
    @discardableResult
    func broadcastFamilySnapshot() -> Bool {
        guard isRunning, !session.connectedPeers.isEmpty else { return false }
        guard let packet = try? DatabaseManager.shared.makeSanitizedFamilySyncPacket(),
              let data = try? JSONEncoder().encode(packet) else {
            return false
        }
        do {
            try session.send(data, toPeers: session.connectedPeers, with: .reliable)
            notifyStatus("局域网已同步（\(Self.shortTime()) · \(connectedPeerNames.count) 台在线）")
            return true
        } catch {
            notifyStatus("局域网同步发送失败：\(error.localizedDescription)")
            return false
        }
    }

    private func notifyStatus(_ text: String) {
        lastEventText = text
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .familyCostSyncStatusDidChange, object: nil)
        }
    }

    private static func shortTime() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}

extension MultipeerSyncManager: MCNearbyServiceAdvertiserDelegate {
    func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        invitationHandler(isRunning, isRunning ? session : nil)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        notifyStatus("局域网广播失败，请在系统设置允许「本地网络」权限")
    }
}

extension MultipeerSyncManager: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        guard isRunning, !session.connectedPeers.contains(peerID) else { return }
        browser.invitePeer(peerID, to: session, withContext: nil, timeout: 15)
        notifyStatus("发现同一 Wi-Fi 设备「\(peerID.displayName)」，正在建立加密连接...")
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        notifyStatus("局域网搜索失败，请在系统设置允许「本地网络」权限")
    }
}

extension MultipeerSyncManager: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        connectedPeerNames = session.connectedPeers.map(\.displayName)
        switch state {
        case .connected:
            notifyStatus("同 Wi-Fi 已连接配偶设备（\(connectedPeerNames.count) 台）")
            _ = broadcastFamilySnapshot()
        case .connecting:
            notifyStatus("正在连接 \(peerID.displayName)...")
        case .notConnected:
            if isRunning {
                notifyStatus(connectedPeerNames.isEmpty ? "等待配偶连入同一 Wi-Fi 自动重连..." : "同 Wi-Fi 已连接（\(connectedPeerNames.count) 台）")
            }
        @unknown default:
            break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard isRunning, session.connectedPeers.contains(peerID), let packet = try? JSONDecoder().decode(FamilySyncPacket.self, from: data) else { return }
        do {
            let mergedCount = try DatabaseManager.shared.applyFamilySyncPacket(packet)
            DispatchQueue.main.async {
                if mergedCount > 0 {
                    self.lastEventText = "同 Wi-Fi 已同步 \(packet.senderName) 的 \(mergedCount) 条更新（\(Self.shortTime())）"
                } else {
                    self.lastEventText = "同 Wi-Fi 已与 \(packet.senderName) 校验一致（\(Self.shortTime())）"
                }
                NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
                NotificationCenter.default.post(name: .familyCostSyncStatusDidChange, object: nil)
            }
        } catch {
            notifyStatus("接收局域网同步失败：\(error.localizedDescription)")
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
