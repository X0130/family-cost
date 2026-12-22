import Foundation
import MultipeerConnectivity

extension Notification.Name {
    static let familyCostDataDidChange = Notification.Name("FamilyCostDataDidChange")
    static let familyCostPeerStatusDidChange = Notification.Name("FamilyCostPeerStatusDidChange")
}

struct FamilySyncPacket: Codable {
    let senderMemberId: String
    let senderName: String
    let sharedAccounts: [Account]
    let familyTransactions: [TransactionRecord]
    let familyBudgetCents: Int
}

/// Zero-server, zero-entitlement peer-to-peer sync over Wi-Fi/Bluetooth.
/// Lets two iPhones verify shared family accounting immediately using a free Apple ID.
final class MultipeerSyncManager: NSObject {
    static let shared = MultipeerSyncManager()
    private static let serviceType = "famcost-sync"

    private let peerID: MCPeerID
    private let session: MCSession
    private let advertiser: MCNearbyServiceAdvertiser
    private let browser: MCNearbyServiceBrowser

    private(set) var connectedPeerNames: [String] = []
    private(set) var lastEventText: String = "等待连接配偶手机（需在同一 Wi-Fi 或开启蓝牙）"
    private var isStarted = false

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
        guard !isStarted else { return }
        isStarted = true
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        notifyStatus("正在搜索同一局域网内的配偶手机...")
    }

    func restartDiscovery() {
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        notifyStatus("正在重新搜索配偶手机...")
    }

    /// Broadcasts privacy-sanitized family transactions and shared accounts to connected spouse iPhone.
    func broadcastFamilySnapshot() {
        guard !session.connectedPeers.isEmpty else { return }
        guard let packet = try? DatabaseManager.shared.makeSanitizedFamilySyncPacket(),
              let data = try? JSONEncoder().encode(packet) else {
            return
        }
        do {
            try session.send(data, toPeers: session.connectedPeers, with: .reliable)
        } catch {
            notifyStatus("同步发送失败：\(error.localizedDescription)")
        }
    }

    private func notifyStatus(_ text: String) {
        lastEventText = text
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .familyCostPeerStatusDidChange, object: nil)
        }
    }
}

extension MultipeerSyncManager: MCNearbyServiceAdvertiserDelegate {
    func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        invitationHandler(true, session)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        notifyStatus("广播启动失败，请确认已允许本地网络权限")
    }
}

extension MultipeerSyncManager: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        if !session.connectedPeers.contains(peerID) {
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 15)
            notifyStatus("发现设备「\(peerID.displayName)」，正在建立加密连接...")
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        notifyStatus("搜索启动失败，请确认已允许本地网络权限")
    }
}

extension MultipeerSyncManager: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        connectedPeerNames = session.connectedPeers.map(\.displayName)
        switch state {
        case .connected:
            notifyStatus("已连接配偶设备（\(connectedPeerNames.count) 台）")
            broadcastFamilySnapshot()
        case .connecting:
            notifyStatus("正在连接 \(peerID.displayName)...")
        case .notConnected:
            notifyStatus(connectedPeerNames.isEmpty ? "配偶设备已断开，等待重连..." : "已连接 \(connectedPeerNames.count) 台设备")
        @unknown default:
            break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let packet = try? JSONDecoder().decode(FamilySyncPacket.self, from: data) else { return }
        do {
            let mergedCount = try DatabaseManager.shared.applyFamilySyncPacket(packet)
            DispatchQueue.main.async {
                if mergedCount > 0 {
                    self.lastEventText = "已同步来自 \(packet.senderName) 的 \(mergedCount) 条更新"
                } else {
                    self.lastEventText = "已与 \(packet.senderName) 完成校验，数据一致"
                }
                NotificationCenter.default.post(name: .familyCostDataDidChange, object: nil)
                NotificationCenter.default.post(name: .familyCostPeerStatusDidChange, object: nil)
            }
        } catch {
            notifyStatus("接收同步数据失败：\(error.localizedDescription)")
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
