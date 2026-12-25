import Foundation
import NetworkExtension

// tun 网卡读写循环
final class TunLoop {
    weak var provider: NEPacketTunnelProvider?
    let tcpTable = TCPTable()
    let udp = UDPHandler()
    var running = false

    func start() {
        tcpTable.tun = self
        udp.tun = self
        running = true
        readLoop()
        // 定时清理
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.tcpTable.periodicCleanup()
        }
    }

    func stop() {
        running = false
    }

    func readLoop() {
        guard running, let provider = provider else { return }
        provider.packetFlow.readPackets { [weak self] packets, protocols in
            guard let self = self, self.running else { return }
            for pkt in packets {
                self.processPacket(pkt)
            }
            self.readLoop()
        }
    }

    func processPacket(_ pkt: Data) {
        CaptureShare.appendPacket(pkt)
        let arr = [UInt8](pkt)
        guard arr.count >= 20, arr[0] >> 4 == 4 else { return }  // 只处理 IPv4
        guard let hdr = IPv4Header.parse(arr) else { return }
        let ihl = Int(hdr.ihl) * 4
        guard arr.count >= ihl else { return }
        let totalLen = Int(hdr.totalLength)
        guard totalLen <= arr.count else { return }
        let payload = Array(arr[ihl..<totalLen])
        if hdr.proto == 6 {
            // TCP
            guard let tcp = TCPHeader.parse(arr, off: ihl) else { return }
            let doff = Int(tcp.dataOffset) * 4
            guard payload.count >= doff else { return }
            let tcpPayload = Array(payload[doff...])
            tcpTable.handlePacket(hdr: hdr, tcp: tcp, payload: tcpPayload, packetData: pkt)
        } else if hdr.proto == 17 {
            // UDP
            guard payload.count >= 8 else { return }
            let srcPort = uint16(payload, 0)
            let dstPort = uint16(payload, 2)
            let udpPayload = Array(payload[8...])
            udp.handlePacket(hdr: hdr, srcPort: srcPort, dstPort: dstPort, payload: udpPayload, packetData: pkt)
        }
    }

    func writePacket(_ data: Data) {
        provider?.packetFlow.writePackets([data], withProtocols: [NSNumber(value: AF_INET)])
    }
}
