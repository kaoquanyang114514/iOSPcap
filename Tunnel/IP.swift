import Foundation

// IPv4 解析与构建
struct IPv4Header {
    var version: UInt8 = 4
    var ihl: UInt8 = 5
    var tos: UInt8 = 0
    var totalLength: UInt16 = 0
    var id: UInt16 = 0
    var flagsFrag: UInt16 = 0x4000
    var ttl: UInt8 = 64
    var protocol: UInt8 = 6   // 6=TCP 17=UDP
    var checksum: UInt16 = 0
    var srcIP: UInt32 = 0
    var dstIP: UInt32 = 0

    static func parse(_ data: [UInt8]) -> IPv4Header? {
        guard data.count >= 20 else { return nil }
        guard data[0] >> 4 == 4 else { return nil }
        var h = IPv4Header()
        h.ihl = data[0] & 0x0F
        h.tos = data[1]
        h.totalLength = UInt16(data[2]) << 8 | UInt16(data[3])
        h.id = UInt16(data[4]) << 8 | UInt16(data[5])
        h.flagsFrag = UInt16(data[6]) << 8 | UInt16(data[7])
        h.ttl = data[8]
        h.protocol = data[9]
        h.checksum = UInt16(data[10]) << 8 | UInt16(data[11])
        h.srcIP = uint32(data, 12)
        h.dstIP = uint32(data, 16)
        return h
    }
}

func uint32(_ d: [UInt8], _ off: Int) -> UInt32 {
    return UInt32(d[off]) << 24 | UInt32(d[off+1]) << 16 | UInt32(d[off+2]) << 8 | UInt32(d[off+3])
}
func uint16(_ d: [UInt8], _ off: Int) -> UInt16 {
    return UInt16(d[off]) << 8 | UInt16(d[off+1])
}

func ipString(_ ip: UInt32) -> String {
    return "\(ip >> 24 & 255).\(ip >> 16 & 255).\(ip >> 8 & 255).\(ip & 255)"
}

// 16 位反码校验和
func inetChecksum(_ data: [UInt8]) -> UInt16 {
    var sum: UInt32 = 0
    var i = 0
    while i + 1 < data.count {
        sum += UInt32(data[i]) << 8 | UInt32(data[i+1])
        i += 2
    }
    if i < data.count { sum += UInt32(data[i]) << 8 }
    while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
    return UInt16(~sum & 0xFFFF)
}

func ipChecksum(_ hdr: [UInt8]) -> UInt16 {
    return inetChecksum(hdr)
}

// TCP 校验和（伪头部 + 段）
func tcpChecksum(src: UInt32, dst: UInt32, segment: [UInt8]) -> UInt16 {
    var pseudo: [UInt8] = []
    pseudo.append(UInt8(src >> 24 & 255)); pseudo.append(UInt8(src >> 16 & 255))
    pseudo.append(UInt8(src >> 8 & 255)); pseudo.append(UInt8(src & 255))
    pseudo.append(UInt8(dst >> 24 & 255)); pseudo.append(UInt8(dst >> 16 & 255))
    pseudo.append(UInt8(dst >> 8 & 255)); pseudo.append(UInt8(dst & 255))
    pseudo.append(0); pseudo.append(6)
    let len = segment.count
    pseudo.append(UInt8(len >> 8)); pseudo.append(UInt8(len & 255))
    return inetChecksum(pseudo + segment)
}

func udpChecksum(src: UInt32, dst: UInt32, segment: [UInt8]) -> UInt16 {
    var pseudo: [UInt8] = []
    pseudo.append(UInt8(src >> 24 & 255)); pseudo.append(UInt8(src >> 16 & 255))
    pseudo.append(UInt8(src >> 8 & 255)); pseudo.append(UInt8(src & 255))
    pseudo.append(UInt8(dst >> 24 & 255)); pseudo.append(UInt8(dst >> 16 & 255))
    pseudo.append(UInt8(dst >> 8 & 255)); pseudo.append(UInt8(dst & 255))
    pseudo.append(0); pseudo.append(17)
    let len = segment.count
    pseudo.append(UInt8(len >> 8)); pseudo.append(UInt8(len & 255))
    var sum: UInt32 = 0
    for w in stride(from: 0, to: pseudo.count, by: 2) {
        sum += UInt32(pseudo[w]) << 8 | UInt32(pseudo[w+1])
    }
    var i = 0
    while i + 1 < segment.count {
        sum += UInt32(segment[i]) << 8 | UInt32(segment[i+1]); i += 2
    }
    if i < segment.count { sum += UInt32(segment[i]) << 8 }
    while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
    let c = UInt16(~sum & 0xFFFF)
    return c == 0 ? 0xFFFF : c
}

// 构建一个完整的 IPv4 包（TCP 或 UDP 段）
func buildIPv4Packet(proto: UInt8, srcIP: UInt32, dstIP: UInt32, payload: [UInt8], ipID: inout UInt16) -> Data {
    var totalLen = 20 + payload.count
    var hdr: [UInt8] = Array(repeating: 0, count: 20)
    hdr[0] = 0x45
    hdr[1] = 0
    hdr[2] = UInt8(totalLen >> 8); hdr[3] = UInt8(totalLen & 255)
    ipID = ipID &+ 1
    hdr[4] = UInt8(ipID >> 8); hdr[5] = UInt8(ipID & 255)
    hdr[6] = 0x40; hdr[7] = 0        // DF
    hdr[8] = 64                       // TTL
    hdr[9] = proto
    hdr[10] = 0; hdr[11] = 0          // 校验和后算
    hdr[12] = UInt8(srcIP >> 24 & 255); hdr[13] = UInt8(srcIP >> 16 & 255)
    hdr[14] = UInt8(srcIP >> 8 & 255); hdr[15] = UInt8(srcIP & 255)
    hdr[16] = UInt8(dstIP >> 24 & 255); hdr[17] = UInt8(dstIP >> 16 & 255)
    hdr[18] = UInt8(dstIP >> 8 & 255); hdr[19] = UInt8(dstIP & 255)
    let c = inetChecksum(hdr)
    hdr[10] = UInt8(c >> 8); hdr[11] = UInt8(c & 255)
    return Data(hdr + payload)
}

// TCP 头解析
struct TCPHeader {
    var srcPort: UInt16 = 0
    var dstPort: UInt16 = 0
    var seq: UInt32 = 0
    var ack: UInt32 = 0
    var dataOffset: UInt8 = 5    // 32-bit words
    var flags: UInt8 = 0
    var window: UInt16 = 0

    static let FIN: UInt8 = 0x01
    static let SYN: UInt8 = 0x02
    static let RST: UInt8 = 0x04
    static let PSH: UInt8 = 0x08
    static let ACK: UInt8 = 0x10

    static func parse(_ d: [UInt8], off: Int) -> TCPHeader? {
        guard d.count >= off + 20 else { return nil }
        var h = TCPHeader()
        h.srcPort = uint16(d, off)
        h.dstPort = uint16(d, off+2)
        h.seq = uint32(d, off+4)
        h.ack = uint32(d, off+8)
        h.dataOffset = (d[off+12] >> 4) & 0xF
        h.flags = d[off+13]
        h.window = uint16(d, off+14)
        return h
    }
}

// 构建 TCP 段（含 IP 头）
func buildTCPPacket(srcIP: UInt32, srcPort: UInt16, dstIP: UInt32, dstPort: UInt16,
                    seq: UInt32, ack: UInt32, flags: UInt8, payload: [UInt8],
                    window: UInt16, ipID: inout UInt16) -> Data {
    var seg: [UInt8] = Array(repeating: 0, count: 20 + payload.count)
    seg[0] = UInt8(srcPort >> 8); seg[1] = UInt8(srcPort & 255)
    seg[2] = UInt8(dstPort >> 8); seg[3] = UInt8(dstPort & 255)
    seg[4] = UInt8(seq >> 24 & 255); seg[5] = UInt8(seq >> 16 & 255)
    seg[6] = UInt8(seq >> 8 & 255); seg[7] = UInt8(seq & 255)
    seg[8] = UInt8(ack >> 24 & 255); seg[9] = UInt8(ack >> 16 & 255)
    seg[10] = UInt8(ack >> 8 & 255); seg[11] = UInt8(ack & 255)
    seg[12] = 0x50                    // dataOffset=5
    seg[13] = flags
    seg[14] = UInt8(window >> 8); seg[15] = UInt8(window & 255)
    // 校验和
    let c = tcpChecksum(src: srcIP, dst: dstIP, segment: seg)
    seg[16] = UInt8(c >> 8); seg[17] = UInt8(c & 255)
    seg[18] = 0; seg[19] = 0          // urgent
    for i in 0..<payload.count { seg[20+i] = payload[i] }
    return buildIPv4Packet(proto: 6, srcIP: srcIP, dstIP: dstIP, payload: seg, ipID: &ipID)
}

// 构建 UDP 包（含 IP 头）
func buildUDPPacket(srcIP: UInt32, srcPort: UInt16, dstIP: UInt32, dstPort: UInt16,
                    payload: [UInt8], ipID: inout UInt16) -> Data {
    var seg: [UInt8] = Array(repeating: 0, count: 8 + payload.count)
    seg[0] = UInt8(srcPort >> 8); seg[1] = UInt8(srcPort & 255)
    seg[2] = UInt8(dstPort >> 8); seg[3] = UInt8(dstPort & 255)
    let len = 8 + payload.count
    seg[4] = UInt8(len >> 8); seg[5] = UInt8(len & 255)
    seg[6] = 0; seg[7] = 0
    for i in 0..<payload.count { seg[8+i] = payload[i] }
    let c = udpChecksum(src: srcIP, dst: dstIP, segment: seg)
    seg[6] = UInt8(c >> 8); seg[7] = UInt8(c & 255)
    return buildIPv4Packet(proto: 17, srcIP: srcIP, dstIP: dstIP, payload: seg, ipID: &ipID)
}
