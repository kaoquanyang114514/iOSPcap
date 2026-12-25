import Foundation

// HTTP/1.x 解析
struct HTTPRequest {
    var method: String = ""
    var path: String = ""
    var version: String = "HTTP/1.1"
    var headers: [String: String] = [:]
    var bodyStart: Int = 0      // 数据中的 body 起始偏移
    var valid = false
}

struct HTTPResponse {
    var status: Int = 0
    var reason: String = ""
    var version: String = "HTTP/1.1"
    var headers: [String: String] = [:]
    var bodyStart: Int = 0
    var valid = false
}

enum HTTPParse {
    // 解析请求（从原始字节）
    static func request(_ data: [UInt8]) -> HTTPRequest? {
        guard data.count > 20 else { return nil }
        // 找 \r\n\r\n
        guard let headerEnd = findCRLF(data) else { return nil }
        let headStr = String(bytes: data[0..<headerEnd], encoding: .utf8) ?? ""
        let lines = headStr.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        var r = HTTPRequest()
        r.method = String(first[0])
        r.path = String(first[1])
        if first.count >= 3 { r.version = String(first[2]) }
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let k = String(line[..<idx]).trimmingCharacters(in: CharacterSet.whitespaces)
                let v = String(line[line.index(after: idx)...]).trimmingCharacters(in: CharacterSet.whitespaces)
                r.headers[k.lowercased()] = v
            }
        }
        r.bodyStart = headerEnd + 4
        r.valid = true
        return r
    }

    // 解析响应
    static func response(_ data: [UInt8]) -> HTTPResponse? {
        guard data.count > 20 else { return nil }
        guard let headerEnd = findCRLF(data) else { return nil }
        let headStr = String(bytes: data[0..<headerEnd], encoding: .utf8) ?? ""
        let lines = headStr.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, let status = Int(first[1]) else { return nil }
        var r = HTTPResponse()
        r.status = status
        if first.count >= 3 { r.reason = String(first[2]) }
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let k = String(line[..<idx]).trimmingCharacters(in: CharacterSet.whitespaces)
                let v = String(line[line.index(after: idx)...]).trimmingCharacters(in: CharacterSet.whitespaces)
                r.headers[k.lowercased()] = v
            }
        }
        r.bodyStart = headerEnd + 4
        r.valid = true
        return r
    }

    static func findCRLF(_ d: [UInt8]) -> Int? {
        guard d.count >= 4 else { return nil }
        var i = 0
        while i + 3 < d.count {
            if d[i] == 13 && d[i+1] == 10 && d[i+2] == 13 && d[i+3] == 10 { return i }
            i += 1
        }
        return nil
    }

    // chunked 解码
    static func dechunk(_ body: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i < body.count {
            // 行：chunk size (hex)，可能有扩展
            var j = i
            while j < body.count && body[j] != 13 { j += 1 }
            guard j + 1 < body.count, body[j+1] == 10 else { break }
            let sizeStr = String(bytes: body[i..<j], encoding: .utf8) ?? ""
            let sizeHex = sizeStr.split(separator: ";").first.map(String.init) ?? sizeStr
            guard let size = Int(sizeHex.trimmingCharacters(in: CharacterSet.whitespaces), radix: 16) else { break }
            i = j + 2
            if size == 0 { break }
            guard i + size <= body.count else { break }
            out.append(contentsOf: body[i..<(i+size)])
            i += size
            // 跳过 \r\n
            if i + 1 < body.count && body[i] == 13 && body[i+1] == 10 { i += 2 }
        }
        return out
    }
}

// TLS ClientHello 解析（只取 SNI）
enum TLSInspect {
    static func sni(_ data: [UInt8]) -> String? {
        guard data.count > 43 else { return nil }
        // TLS record: type(1)=0x16 version(2) len(2)
        guard data[0] == 0x16 else { return nil }
        let recordLen = Int(data[3]) << 8 | Int(data[4])
        guard data.count >= 5 + recordLen else { return nil }
        var i = 5
        // handshake: type(1)=0x01 len(3)
        guard data[i] == 0x01 else { return nil }
        let hsLen = Int(data[i+1]) << 16 | Int(data[i+2]) << 8 | Int(data[i+3])
        i += 4
        guard data.count >= i + hsLen else { return nil }
        // client version(2) random(32) session_id_len(1) ...
        i += 2 + 32
        guard i < data.count else { return nil }
        let sidLen = Int(data[i]); i += 1 + sidLen
        guard i + 2 <= data.count else { return nil }
        let cipherLen = Int(data[i]) << 8 | Int(data[i+1]); i += 2 + cipherLen
        guard i + 1 <= data.count else { return nil }
        let compLen = Int(data[i]); i += 1 + compLen
        guard i + 2 <= data.count else { return nil }
        let extLen = Int(data[i]) << 8 | Int(data[i+1]); i += 2
        let extEnd = i + extLen
        // 找 server_name 扩展 (type 0)
        while i + 4 <= extEnd && i + 4 <= data.count {
            let extType = Int(data[i]) << 8 | Int(data[i+1])
            let extSize = Int(data[i+2]) << 8 | Int(data[i+3])
            i += 4
            if extType == 0 {
                // server_name list: list_len(2) type(1)=0 len(2) hostname
                guard i + 5 <= data.count else { break }
                let sniLen = Int(data[i+3]) << 8 | Int(data[i+4])
                guard i + 5 + sniLen <= data.count else { break }
                return String(bytes: data[(i+5)..<(i+5+sniLen)], encoding: .utf8)
            }
            i += extSize
        }
        return nil
    }
}
