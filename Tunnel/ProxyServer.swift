import Foundation
import Network

// 本地 HTTP 代理（系统由 NEProxySettings 指到这里）
final class ProxyServer {
    var listener: NWListener?
    let queue = DispatchQueue(label: "proxy.server")
    var maxBody = 8 * 1024  // 最多捕获 8KB body

    func start(port: UInt16 = 8080) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!) else {
            print("proxy listen failed")
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        readRequest(conn: conn, buf: Data())
    }

    func readRequest(conn: NWConnection, buf: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self] data, _, isComplete, err in
            guard let self = self else { return }
            var buffer = buf
            if let data = data { buffer.append(data) }
            if err != nil || (isComplete && buffer.isEmpty) {
                conn.cancel()
                return
            }
            // 判断请求类型
            if buffer.count >= 4, buffer.starts(with: Array("CONNECT".utf8)) {
                self.handleConnect(conn: conn, buffer: buffer)
                return
            }
            if buffer.count > 8, let req = HTTPParse.request(Array(buffer.prefix(16 * 1024))), req.valid {
                self.handleHTTP(conn: conn, req: req, raw: buffer)
                return
            }
            // 未完整：继续读（上限 64KB）
            if buffer.count < 64 * 1024 && !isComplete {
                self.readRequest(conn: conn, buf: buffer)
            } else {
                conn.cancel()
            }
        }
    }

    // CONNECT host:port —— HTTPS 隧道
    func handleConnect(conn: NWConnection, buffer: Data) {
        let headStr = String(data: buffer.prefix(2048), encoding: .utf8) ?? ""
        guard let line = headStr.components(separatedBy: "\r\n").first else { conn.cancel(); return }
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { conn.cancel(); return }
        let target = String(parts[1])   // host:port
        let hostPort = target.split(separator: ":")
        let host = String(hostPort[0])
        let port = hostPort.count > 1 ? UInt16(hostPort[1]) ?? 443 : 443

        // 先读 ClientHello 拿 SNI（缓冲里可能已含）
        var sni: String? = nil
        if let helloIdx = buffer.range(of: Data([0x16, 0x03])) {
            let rest = Array(buffer[helloIdx.lowerBound...])
            sni = TLSInspect.sni(rest)
        }
        let rec = CaptureRecord(id: newRecordID(), ts: Date().timeIntervalSince1970, kind: "tls",
                                method: "CONNECT", url: "https://\(host)\(port == 443 ? "" : ":\(port)")",
                                host: host, status: 200, reqHeaders: nil, resHeaders: nil, reqBody: nil,
                                resBody: nil, reqSize: 0, resSize: 0, sni: sni, dnsQuestion: nil,
                                dnsAnswers: nil, src: nil, dst: "\(host):\(port)", durationMs: nil, error: nil)
        CaptureShare.appendRecord(rec)

        // 回应 CONNECT 已建立
        let ok = "HTTP/1.1 200 Connection Established\r\n\r\n"
        conn.send(content: ok.data(using: .utf8), completion: .contentProcessed { _ in })
        // 连接真实目标并双向转发
        let conn2 = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        conn2.start(queue: queue)
        // client -> server
        pipe(from: conn, to: conn2, isTLS: true)
        // server -> client
        pipe(from: conn2, to: conn, isTLS: true)
    }

    func pipe(from: NWConnection, to: NWConnection, isTLS: Bool) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, err in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { _ in })
                self.pipe(from: from, to: to, isTLS: isTLS)
            } else if complete || err != nil {
                from.cancel()
                to.cancel()
            }
        }
    }

    // 明文 HTTP：转发并捕获
    func handleHTTP(conn: NWConnection, req: HTTPRequest, raw: Data) {
        let host = req.headers["host"] ?? "unknown"
        let rec = CaptureRecord(id: newRecordID(), ts: Date().timeIntervalSince1970, kind: "http",
                                method: req.method, url: "http://\(host)\(req.path)", host: host,
                                status: nil, reqHeaders: req.headers,
                                resHeaders: nil, reqBody: bodyText(raw, from: req.bodyStart),
                                resBody: nil, reqSize: raw.count, resSize: 0, sni: nil,
                                dnsQuestion: nil, dnsAnswers: nil, src: nil, dst: host,
                                durationMs: nil, error: nil)
        let conn2 = NWConnection(host: NWEndpoint.Host(host), port: 80, using: .tcp)
        var respBuf = Data()
        var responded = false
        conn2.start(queue: queue)
        conn2.send(content: raw, completion: .contentProcessed { _ in })
        relayRest(from: conn2, to: conn, first: nil, complete: false, err: nil,
                  respBuf: &respBuf, responded: &responded, rec: rec)
    }

    func relayRest(from: NWConnection, to: NWConnection, first: Data?, complete: Bool, err: Error?,
                   respBuf: inout Data, responded: inout Bool, rec: CaptureRecord) {
        if let d = first, !d.isEmpty {
            respBuf.append(d)
            if !responded, respBuf.count > 20, let resp = HTTPParse.response(Array(respBuf.prefix(32 * 1024))), resp.valid {
                responded = true
                var rec2 = rec
                rec2.status = resp.status
                rec2.resHeaders = resp.headers
                rec2.resBody = bodyText(respBuf, from: resp.bodyStart)
                rec2.resSize = respBuf.count
                CaptureShare.appendRecord(rec2)
            }
            to.send(content: d, completion: .contentProcessed { _ in })
        }
        if complete || err != nil {
            from.cancel(); to.cancel()
            return
        }
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] d, _, c, e in
            self?.relayRest(from: from, to: to, first: d, complete: c, err: e,
                            respBuf: &respBuf, responded: &responded, rec: rec)
        }
    }

    func bodyText(_ raw: Data, from: Int) -> String? {
        guard from < raw.count else { return nil }
        let body = raw.subdata(in: from..<min(raw.count, from + maxBody))
        return String(data: body, encoding: .utf8) ?? ("<binary \(body.count) bytes>")
    }
}
