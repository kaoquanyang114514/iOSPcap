import Foundation

// 捕获记录（App 与 Tunnel 扩展共用）
struct CaptureRecord: Codable {
    var id: String
    var ts: Double              // unix seconds
    var kind: String            // http | tls | dns | tcp | udp
    var method: String?
    var url: String?
    var host: String?
    var status: Int?
    var reqHeaders: [String: String]?
    var resHeaders: [String: String]?
    var reqBody: String?
    var resBody: String?
    var reqSize: Int?
    var resSize: Int?
    var sni: String?
    var dnsQuestion: String?
    var dnsAnswers: [String]?
    var src: String?
    var dst: String?
    var durationMs: Double?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case id, ts, kind, method, url, host, status
        case reqHeaders = "reqH", resHeaders = "resH"
        case reqBody = "reqB", resBody = "resB"
        case reqSize = "reqS", resSize = "resS"
        case sni, dnsQuestion = "q", dnsAnswers = "ans"
        case src, dst, durationMs = "ms", error
    }
}

// App Group 共享
enum CaptureShare {
    static let appGroup = "group.com.pcap.shared"
    static let recordsFile = "capture.jsonl"
    static let packetsFile = "packets.bin"      // 原始 IP 包环形缓冲（pcap 导出用）
    static let notifyName = "com.pcap.newdata"
    static let maxPackets = 8000

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static func recordsURL() -> URL? {
        containerURL?.appendingPathComponent(recordsFile)
    }

    static func packetsURL() -> URL? {
        containerURL?.appendingPathComponent(packetsFile)
    }

    static func appendRecord(_ r: CaptureRecord) {
        guard let url = recordsURL() else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        if let line = try? enc.encode(r) {
            let data = line + Data("\n".utf8)
            if let fh = FileHandle(forWritingAtPath: url.path) {
                fh.seekToEndOfFile()
                fh.write(data)
                try? fh.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    static func readRecords(limit: Int = 5000, offsetFromEnd: Int = 0) -> [CaptureRecord] {
        guard let url = recordsURL(), let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var lines = raw.split(separator: "\n").map(String.init)
        if offsetFromEnd > 0 && lines.count > offsetFromEnd { lines.removeLast(offsetFromEnd) }
        if lines.count > limit { lines = Array(lines.suffix(limit)) }
        let dec = JSONDecoder()
        return lines.compactMap { line in
            guard let d = line.data(using: .utf8) else { return nil }
            return try? dec.decode(CaptureRecord.self, from: d)
        }
    }

    static func clearRecords() {
        if let url = recordsURL() { try? "".write(to: url, atomically: true, encoding: .utf8) }
        if let url = packetsURL() { try? Data().write(to: url) }
    }

    static func appendPacket(_ pkt: Data) {
        guard let url = packetsURL() else { return }
        guard let fh = FileHandle(forWritingAtPath: url.path) else {
            try? Data().write(to: url)
            return
        }
        fh.seekToEndOfFile()
        // 记录格式: [u32 len][data]
        var len = UInt32(pkt.count).littleEndian
        fh.write(Data(bytes: &len, count: 4))
        fh.write(pkt)
        try? fh.close()
        // 环形裁剪
        if let sz = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, sz > maxPackets * 1600 {
            trimPackets(url: url, keep: maxPackets / 2)
        }
    }

    static func trimPackets(url: URL, keep: Int) {
        guard let raw = try? Data(contentsOf: url) else { return }
        var offset = 0
        var starts: [Int] = []
        while offset + 4 <= raw.count {
            let len = Int(raw[offset]) | Int(raw[offset+1]) << 8 | Int(raw[offset+2]) << 16 | Int(raw[offset+3]) << 24
            if len <= 0 || offset + 4 + len > raw.count { break }
            starts.append(offset)
            offset += 4 + len
        }
        let keepStarts = Array(starts.suffix(keep))
        guard let first = keepStarts.first else { return }
        let newData = raw.subdata(in: first..<raw.count)
        try? newData.write(to: url)
    }

    static func readPackets() -> [Data] {
        guard let url = packetsURL(), let raw = try? Data(contentsOf: url) else { return [] }
        var out: [Data] = []
        var offset = 0
        while offset + 4 <= raw.count {
            let len = Int(raw[offset]) | Int(raw[offset+1]) << 8 | Int(raw[offset+2]) << 16 | Int(raw[offset+3]) << 24
            if len <= 0 || offset + 4 + len > raw.count { break }
            out.append(raw.subdata(in: (offset+4)..<(offset+4+len)))
            offset += 4 + len
        }
        return out
    }
}

func newRecordID() -> String {
    return String(Int64(Date().timeIntervalSince1970 * 1000)) + "-" + String(Int.random(in: 1000...9999))
}
