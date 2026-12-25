import Foundation
import NetworkExtension

// 抓包 VPN 隧道提供者
class PacketTunnelProvider: NEPacketTunnelProvider {
    let tunLoop = TunLoop()
    let proxy = ProxyServer()

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        // 1. 配置 tun 网卡
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "198.18.0.1")
        settings.mtu = 1400
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: "0.0.0.0", subnetMask: "0.0.0.0")]
        settings.ipv4Settings = ipv4
        // DNS 走 tun 以便捕获
        let dns = NEDNSSettings(servers: ["198.18.0.53"])
        settings.dnsSettings = dns
        // HTTP/HTTPS 系统级代理 → 本地代理（主要捕获路径）
        let proxy = NEProxySettings()
        proxy.httpServer = NEProxyServer(address: "127.0.0.1", port: 8080)
        proxy.httpsServer = NEProxyServer(address: "127.0.0.1", port: 8080)
        proxy.matchDomains = [""]
        proxy.exceptionList = []
        proxy.excludeSimpleHostnames = false
        proxy.autoProxyConfigurationEnabled = false
        proxy.httpEnabled = true
        proxy.httpsEnabled = true
        settings.proxySettings = proxy

        setTunnelNetworkSettings(settings) { [weak self] err in
            guard let self = self else { return completionHandler(nil) }
            if let err = err {
                completionHandler(err)
                return
            }
            // 2. 启动本地代理 + tun 循环
            self.proxy.start(port: 8080)
            self.tunLoop.provider = self
            self.tunLoop.start()
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        tunLoop.stop()
        proxy.stop()
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: @escaping @Sendable (Data?) -> Void) {
        // App 发来消息（如 "ping"）
        let msg = String(data: messageData, encoding: .utf8) ?? ""
        if msg == "ping" {
            completionHandler("pong".data(using: .utf8))
        } else {
            completionHandler(nil)
        }
    }
}
