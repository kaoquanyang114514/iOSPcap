import Foundation
import Network

// UDP：DNS 捕获 + 其他 UDP 透明转发
final class UDPHandler {
    weak var tun: TunLoop?
    var dnsSessions: [String: NWConnection] = [:]   // key: "srcIP:srcPort"
    var udpSessions: [String: (conn: NWConnection, dst: String, sport: UInt16, dport: UInt16)] = [:]
    let queue = DispatchQueue(label: "udp.handler")

    func handlePacket(hdr: IPv4Header, srcPort: UInt16, dstPort: UInt16, payload: [UInt8], packetData: Data) {
        queue.async { [weak self] in
            guard let self = self, let tun = self.tun else { return }
            if dstPort == 53 {
                self.handleDNS(hdr: hdr, srcPort: srcPort, dstPort: dstPort, payload: payload)
            } else {
                self.relayUDP(hdr: hdr, srcPort: srcPort, dstPort: dstPort, payload: payload)
            }
        }
    }

    // DNS：解析问题，转发到真实 DNS，回包
    func handleDNS(hdr: IPv4Header, srcPort: UInt16, dstPort: UInt16, payload: [UInt8]) {
        guard payload.count >= 12 else { return }
        let dnsID = uint16(payload, 0)
        let question = parseDNSQuestion(payload)
        let rec = CaptureRecord(id: newRecordID(), ts: Date().timeIntervalSince1970, kind: "dns",
                                method: nil, url: nil, host: question, status: nil, reqHeaders: nil,
                                resHeaders: nil, reqBody: nil, resBody: nil, reqSize: payload.count,
                                resSize: 0, sni: nil, dnsQuestion: question, dnsAnswers: nil,
                                src: ipString(hdr.srcIP), dst: "198.18.0.53", durationMs: nil, error: nil)
        CaptureShare.appendRecord(rec)
        let key = "\(hdr.srcIP):\(srcPort)"
        if dnsSessions[key] == nil {
            let conn = NWConnection(host: "223.5.5.5", port: 53, using: .udp)
            conn.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    // 就绪
                }
            }
            conn.start(queue: queue)
            dnsSessions[key] = conn
        }
        guard let conn = dnsSessions[key] else { return }
        conn.send(content: Data(payload), completion: .contentProcessed { _ in })
        conn.receiveMessage { [weak self] data, _, _, err in
            guard let self = self, let data = data, err == nil else { return }
            let answers = self.parseDNSAnswers(Array(data))
            if !answers.isEmpty {
                var rec2 = rec
                rec2.resSize = data.count
                rec2.dnsAnswers = answers
                CaptureShare.appendRecord(rec2)
            }
            // 回包给 App（伪造 198.18.0.53:53）
            var ipID: UInt16 = 0
            let fakeDNS = (UInt32(198) << 24) | (UInt32(18) << 16) | (UInt32(0) << 8) | UInt32(53)
            let pkt2 = buildUDPPacket(srcIP: fakeDNS, srcPort: 53, dstIP: hdr.srcIP, dstPort: srcPort,
                                      payload: Array(data), ipID: &ipID)
            self.tun?.writePacket(pkt2)
        }
    }

    // 其他 UDP：NWConnection 数据报转发
    func relayUDP(hdr: IPv4Header, srcPort: UInt16, dstPort: UInt16, payload: [UInt8]) {
        let key = "\(hdr.srcIP):\(srcPort)->\(hdr.dstIP):\(dstPort)"
        let rec = CaptureRecord(id: newRecordID(), ts: Date().timeIntervalSince1970, kind: "udp",
                                method: nil, url: nil, host: "\(ipString(hdr.dstIP)):\(dstPort)", status: nil,
                                reqHeaders: nil, resHeaders: nil, reqBody: nil, resBody: nil,
                                reqSize: payload.count, resSize: 0, sni: nil, dnsQuestion: nil,
                                dnsAnswers: nil, src: ipString(hdr.srcIP), dst: "\(ipString(hdr.dstIP)):\(dstPort)",
                                durationMs: nil, error: nil)
        if payload.count > 0 { CaptureShare.appendRecord(rec) }
        if udpSessions[key] == nil {
            let host = NWEndpoint.Host(ipString(hdr.dstIP))
            let port = NWEndpoint.Port(rawValue: dstPort)!
            let conn = NWConnection(host: host, port: port, using: .udp)
            conn.start(queue: queue)
            udpSessions[key] = (conn, ipString(hdr.dstIP), srcPort, dstPort)
            // 回包监听
            conn.receiveMessage { [weak self] data, _, _, _ in
                guard let self = self, let data = data else { return }
                var ipID: UInt16 = 0
                let pkt = buildUDPPacket(srcIP: hdr.dstIP, srcPort: dstPort, dstIP: hdr.srcIP, dstPort: srcPort,
                                         payload: Array(data), ipID: &ipID)
                self.tun?.writePacket(pkt)
                // 继续监听
                // （简化：一次一收，后续包由新的 receiveMessage 触发）
                self.continueReceive(key: key, conn: conn, hdr: hdr, srcPort: srcPort, dstPort: dstPort)
            }
        }
        udpSessions[key]?.conn.send(content: Data(payload), completion: .contentProcessed { _ in })
    }

    func continueReceive(key: String, conn: NWConnection, hdr: IPv4Header, srcPort: UInt16, dstPort: UInt16) {
        conn.receiveMessage { [weak self] data, _, _, _ in
            guard let self = self, let data = data else { return }
            var ipID: UInt16 = 0
            let pkt = buildUDPPacket(srcIP: hdr.dstIP, srcPort: dstPort, dstIP: hdr.srcIP, dstPort: srcPort,
                                     payload: Array(data), ipID: &ipID)
            self.tun?.writePacket(pkt)
            self.continueReceive(key: key, conn: conn, hdr: hdr, srcPort: srcPort, dstPort: dstPort)
        }
    }

    // DNS 报文问题段解析
    func parseDNSQuestion(_ d: [UInt8]) -> String {
        guard d.count > 12 else { return "" }
        var labels: [String] = []
        var i = 12
        while i < d.count {
            let len = Int(d[i])
            if len == 0 { break }
            if len & 0xC0 != 0 { break }  // 压缩指针（问题段一般没有）
            guard i + 1 + len <= d.count else { break }
            labels.append(String(bytes: d[(i+1)..<(i+1+len)], encoding: .utf8) ?? "?")
            i += 1 + len
        }
        return labels.joined(separator: ".")
    }

    // DNS 回答段解析（名称可能用压缩指针）
    func parseDNSAnswers(_ d: [UInt8]) -> [String] {
        guard d.count > 12 else { return [] }
        var answers: [String] = []
        var i = 12
        // 跳过 question
        while i < d.count {
            let len = Int(d[i])
            if len == 0 { i += 1; break }
            if len & 0xC0 != 0 { i += 2; break }
            i += 1 + len
        }
        i += 4  // qtype + qclass
        // answers
        var count = 0
        while i + 10 <= d.count && count < 32 {
            let name: String
            if d[i] & 0xC0 == 0xC0 {
                // 压缩指针 → 指向 question 里的名字
                let ptr = (Int(d[i]) & 0x3F) << 8 | Int(d[i+1])
                name = self.readName(d, at: ptr)
                i += 2
            } else {
                name = readName(d, at: i)
                while i < d.count {
                    let len = Int(d[i])
                    if len == 0 { i += 1; break }
                    if len & 0xC0 != 0 { i += 2; break }
                    i += 1 + len
                }
            }
            guard i + 10 <= d.count else { break }
            let rtype = uint16(d, i)
            let rdlen = Int(uint16(d, i+8))
            i += 10
            guard i + rdlen <= d.count else { break }
            if rtype == 1 && rdlen == 4 {  // A
                let ip = "\(d[i]).\(d[i+1]).\(d[i+2]).\(d[i+3])"
                answers.append("\(name) -> \(ip)")
            } else if rtype == 28 && rdlen == 16 {  // AAAA
                var parts: [String] = []
                for j in stride(from: 0, to: 16, by: 2) {
                    parts.append(String(format: "%02x%02x", d[i+j], d[i+j+1]))
                }
                answers.append("\(name) -> \(parts.joined(separator: ""))")
            }
            i += rdlen
            count += 1
        }
        return answers
    }

    func readName(_ d: [UInt8], at off: Int) -> String {
        var labels: [String] = []
        var i = off
        var hops = 0
        while i < d.count && hops < 16 {
            let len = Int(d[i])
            if len == 0 { break }
            if len & 0xC0 != 0 { break }
            guard i + 1 + len <= d.count else { break }
            labels.append(String(bytes: d[(i+1)..<(i+1+len)], encoding: .utf8) ?? "?")
            i += 1 + len
            hops += 1
        }
        return labels.joined(separator: ".")
    }
}
