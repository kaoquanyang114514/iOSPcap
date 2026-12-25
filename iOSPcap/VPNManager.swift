import Foundation
import NetworkExtension

// VPN 开关管理
final class VPNManager: ObservableObject {
    static let shared = VPNManager()
    @Published var vpnEnabled = false
    @Published var statusText = "未启动"

    let tunnelBundleID = "com.pcap.tunnel"

    func loadAndPrepare(completion: @escaping (Error?) -> Void) {
        NEVPNManager.shared().loadFromPreferences { err in
            if let err = err { completion(err); return }
            let manager = NEVPNManager.shared()
            if manager.`protocol` == nil || manager.`protocol`?.providerBundleIdentifier != self.tunnelBundleID {
                let proto = NEVPNProtocol()
                proto.providerBundleIdentifier = self.tunnelBundleID
                proto.serverAddress = "pcap.local"
                proto.providerConfiguration = ["mode": "capture" as NSObject]
                manager.`protocol` = proto
                manager.isEnabled = true
                manager.saveToPreferences { err2 in
                    completion(err2)
                }
            } else {
                completion(nil)
            }
        }
    }

    func startVPN() {
        loadAndPrepare { [weak self] err in
            DispatchQueue.main.async {
                if let err = err {
                    self?.statusText = "配置失败: \(err.localizedDescription)"
                    return
                }
                do {
                    try NEVPNManager.shared().connection.startVPNTunnel()
                    self?.vpnEnabled = true
                    self?.statusText = "抓包中…"
                } catch {
                    self?.statusText = "启动失败: \(error.localizedDescription)"
                }
            }
        }
    }

    func stopVPN() {
        NEVPNManager.shared().connection.stopVPNTunnel()
        vpnEnabled = false
        statusText = "已停止"
    }

    func checkStatus() {
        let status = NEVPNManager.shared().connection.status
        switch status {
        case .connected, .connecting:
            vpnEnabled = true
            statusText = "抓包中…"
        case .disconnected, .invalid:
            vpnEnabled = false
            statusText = "未启动"
        default:
            vpnEnabled = false
            statusText = "状态: \(status.rawValue)"
        }
    }
}
