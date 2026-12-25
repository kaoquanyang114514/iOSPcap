import Foundation

// 导出格式
enum Exporters {
    static func har(_ recs: [CaptureRecord]) -> String {
        var entries: [[String: Any]] = []
        for r in recs where r.kind == "http" {
            var entry: [String: Any] = [
                "startedDateTime": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: r.ts)),
                "time": (r.durationMs ?? 0),
            ]
            var request: [String: Any] = ["method": r.method ?? "GET", "url": r.url ?? ""]
            var headers: [[String: String]] = []
            for (k, v) in (r.reqHeaders ?? [:]) { headers.append(["name": k, "value": v]) }
            request["headers"] = headers
            request["bodySize"] = r.reqSize ?? 0
            if let b = r.reqBody { request["postData"] = ["text": b] }
            var response: [String: Any] = ["status": r.status ?? 0]
            var rh: [[String: String]] = []
            for (k, v) in (r.resHeaders ?? [:]) { rh.append(["name": k, "value": v]) }
            response["headers"] = rh
            response["bodySize"] = r.resSize ?? 0
            response["content"] = ["text": r.resBody ?? "", "size": r.resSize ?? 0]
            entry["request"] = request
            entry["response"] = response
            entries.append(entry)
        }
        let har: [String: Any] = ["log": ["version": "1.2", "creator": ["name": "iOSPcap"], "entries": entries]]
        guard let d = try? JSONSerialization.data(withJSONObject: har, options: [.prettyPrinted]) else { return "{}" }
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    static func curl(_ recs: [CaptureRecord]) -> String {
        var out = ""
        for r in recs where r.kind == "http" {
            var cmd = "curl -X \(r.method ?? 'GET') '\(r.url ?? "")'"
            for (k, v) in (r.reqHeaders ?? [:]) where k != "host" {
                cmd += " -H '\(k): \(v)'"
            }
            if let b = r.reqBody { cmd += " --data-raw '\(b)'" }
            out += cmd + "\n"
        }
        return out
    }

    static func json(_ recs: [CaptureRecord]) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(recs) else { return "[]" }
        return String(data: d, encoding: .utf8) ?? "[]"
    }

    // pcap 导出（从共享容器读原始包）
    static func pcap() -> Data {
        var out = Data()
        // 全局头
        var gh: [UInt8] = []
        gh.append(0xD4); gh.append(0xC3); gh.append(0xB2); gh.append(0xA1)  // little endian magic
        gh.append(2); gh.append(0); gh.append(4); gh.append(0)              // v2.4
        gh.append(0); gh.append(0); gh.append(0); gh.append(0)              // thiszone sigfigs
        gh.append(0xFF); gh.append(0xFF); gh.append(0xFF); gh.append(0xFF)  // snaplen
        gh.append(1); gh.append(0); gh.append(0); gh.append(0)              // Ethernet
        out.append(contentsOf: gh)
        for pkt in CaptureShare.readPackets() {
            // 包记录头: ts_sec, ts_usec, incl_len, orig_len
            let now = UInt32(Date().timeIntervalSince1970)
            var hdr: [UInt8] = []
            for shift in [24, 16, 8, 0] { hdr.append(UInt8(now >> UInt32(shift) & 255)) }
            for shift in [24, 16, 8, 0] { hdr.append(UInt8(0)) }
            let n = UInt32(pkt.count)
            for shift in [24, 16, 8, 0] { hdr.append(UInt8(n >> UInt32(shift) & 255)) }
            for shift in [24, 16, 8, 0] { hdr.append(UInt8(n >> UInt32(shift) & 255)) }
            out.append(contentsOf: hdr)
            // 以太网帧头 + IP（简化：直接补 14 字节伪以太网头）
            var eth: [UInt8] = Array(repeating: 0, count: 14)
            eth[12] = 0x08; eth[13] = 0x00  // IPv4
            out.append(contentsOf: eth)
            out.append(pkt)
        }
        return out
    }
}
