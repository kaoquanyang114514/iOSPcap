import Foundation
import Network

// 一条 TCP 连接（App <-> 真实服务器）的用户态状态机
final class TCPFlow {
    let srcIP: UInt32, srcPort: UInt16      // App 侧（tun 地址）
    let dstIP: UInt32, dstPort: UInt16      // 真实服务器
    let flowKey: String
    var theirSeq: UInt32                     // 期望的下一个 App seq
    var theirWindow: UInt16 = 65535
    var ourSeq: UInt32                       // 我们发给 App 的下一个 seq
    var ourUnacked: UInt32                   // 最早未被 App 确认的 seq
    var state: String = "synReceived"
    var nw: NWConnection?
    var nwReady = false
    var pendingToServer = Data()             // App 发来、尚未连上真实服务器前缓存
    var serverOut = Data()                   // 真实服务器发来、待发给 App
    var lastActivity = Date()
    var record: CaptureRecord?
    var httpParsed = false
    var sentBytes = 0
    var closed = false
    var retransmitCount = 0
    weak var table: TCPTable?

    init(srcIP: UInt32, srcPort: UInt16, dstIP: UInt32, dstPort: UInt16, theirSeq: UInt32, table: TCPTable?) {
        self.srcIP = srcIP; self.srcPort = srcPort
        self.dstIP = dstIP; self.dstPort = dstPort
        self.theirSeq = theirSeq
        self.ourSeq = UInt32.random(in: 1...0x7FFFFFFF)
        self.ourUnacked = self.ourSeq
        self.flowKey = "\(srcIP):\(srcPort)->\(dstIP):\(dstPort)"
        self.table = table
    }

    // App -> 服务器 方向的包处理
    func handlePacket(flags: UInt8, seq: UInt32, ack: UInt32, window: UInt16, payload: [UInt8], ipID: inout UInt16) {
        lastActivity = Date()
        theirWindow = window

        if flags & TCPHeader.SYN != 0 {
            // 重传 SYN：重发 SYN-ACK
            sendSYNACK(ipID: &ipID)
            return
        }
        if flags & TCPHeader.RST != 0 {
            closed = true
            nw?.cancel()
            recordError("app RST")
            return
        }
        if flags & TCPHeader.FIN != 0 {
            theirSeq = theirSeq &+ 1
            sendAck(ipID: &ipID)
            if !closed {
                closed = true
                state = "finFromApp"
                nw?.send(content: nil, completion: .contentProcessed { [weak self] _ in
                    self?.nw?.cancel()
                })
                recordError("app FIN")
            }
            return
        }
        if flags & TCPHeader.ACK == 0 { return }

        // 重复数据（重传）：重新 ACK
        if seq != theirSeq {
            if seq &+ UInt32(payload.count) <= theirSeq {
                sendAck(ipID: &ipID)
                return
            }
            // 乱序且超前：直接丢（简化处理）
            return
        }

        if state == "synReceived" { state = "established" }

        if payload.count > 0 {
            theirSeq = theirSeq &+ UInt32(payload.count)
            sendAck(ipID: &ipID)
            let data = Data(payload)
            sentBytes += data.count
            record?.reqSize = (record?.reqSize ?? 0) + data.count
            feedServer(data: data)
        }

        // App 确认了我们的数据：推进 unacked
        let acked = ack &- ourUnacked
        if acked > 0 && acked <= UInt32(serverOut.count) {
            serverOut.removeFirst(Int(acked))
            ourUnacked = ack
            retransmitCount = 0
            pumpServerData(ipID: &ipID)
        }
    }

    // 把 App 的数据发给真实服务器
    func feedServer(data: Data) {
        if nw == nil { connectToServer() }
        if nwReady, let nw = nw {
            nw.send(content: data, completion: .contentProcessed { [weak self] err in
                if let err = err { self?.recordError("send: \(err)") }
            })
        } else {
            pendingToServer.append(data)
        }
    }

    func connectToServer() {
        let host = NWEndpoint.Host(ipString(dstIP))
        let port = NWEndpoint.Port(rawValue: dstPort)!
        let params = NWParameters()
        params.prohibitedInterfaceTypes = [.loopback]
        let conn = NWConnection(host: host, port: port, using: params)
        nw = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.nwReady = true
                self.receiveLoop()
                if !self.pendingToServer.isEmpty {
                    let d = self.pendingToServer
                    self.pendingToServer = Data()
                    nw?.send(content: d, completion: .contentProcessed { _ in })
                }
            case .failed(let err):
                self.recordError("conn: \(err)")
                self.sendRSTToApp()
            case .cancelled:
                break
            default: break
            }
        }
        conn.start(queue: DispatchQueue(label: "flow." + flowKey))
    }

    func receiveLoop() {
        nw?.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, err in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.serverOut.append(data)
                self.record?.resSize = (self.record?.resSize ?? 0) + data.count
                var ipID: UInt16 = 0
                self.pumpServerData(ipID: &ipID)
                self.receiveLoop()
            } else if isComplete || err != nil {
                // 服务器关闭：发 FIN
                self.closed = true
                var ipID: UInt16 = 0
                self.sendFinToApp(ipID: &ipID)
            }
        }
    }

    // 把 serverOut 里的数据按窗口发给 App
    func pumpServerData(ipID: inout UInt16) {
        guard state == "established" || state == "finFromApp" else { return }
        guard !serverOut.isEmpty else { return }
        let window = Int(theirWindow)
        guard window > 0 else { return }
        let inFlight = ourSeq &- ourUnacked
        let canSend = window - Int(inFlight)
        guard canSend > 0 else { return }
        let mss = 1360
        var toSend = min(serverOut.count, canSend, mss)
        if toSend <= 0 { return }
        let chunk = serverOut.prefix(toSend)
        let seg = Array(chunk)
        sendTCPPacket(flags: TCPHeader.ACK | TCPHeader.PSH, payload: seg, ipID: &ipID)
        ourSeq = ourSeq &+ UInt32(toSend)
        serverOut.removeFirst(toSend)
        // 剩余的等 ACK 再发（pump 由 ACK 驱动）
    }

    func sendSYNACK(ipID: inout UInt16) {
        sendTCPPacket(flags: TCPHeader.SYN | TCPHeader.ACK, payload: [], ipID: &ipID)
        ourSeq = ourSeq &+ 1
        ourUnacked = ourSeq
    }

    func sendAck(ipID: inout UInt16) {
        sendTCPPacket(flags: TCPHeader.ACK, payload: [], ipID: &ipID)
    }

    func sendFinToApp(ipID: inout UInt16) {
        sendTCPPacket(flags: TCPHeader.FIN | TCPHeader.ACK, payload: [], ipID: &ipID)
        ourSeq = ourSeq &+ 1
    }

    func sendRSTToApp() {
        var ipID: UInt16 = 0
        sendTCPPacket(flags: TCPHeader.RST | TCPHeader.ACK, payload: [], ipID: &ipID)
    }

    func sendTCPPacket(flags: UInt8, payload: [UInt8], ipID: inout UInt16) {
        let pkt = buildTCPPacket(srcIP: dstIP, srcPort: dstPort, dstIP: srcIP, dstPort: srcPort,
                                 seq: ourSeq, ack: theirSeq, flags: flags, payload: payload,
                                 window: 65535, ipID: &ipID)
        table?.writePacket(pkt)
    }

    func recordError(_ msg: String) {
        if record?.error == nil { record?.error = msg }
        finishRecord()
    }

    func finishRecord() {
        guard var rec = record else { return }
        if rec.durationMs == nil {
            rec.durationMs = Date().timeIntervalSince1970 * 1000 - rec.ts * 1000
        }
        record = rec
        CaptureShare.appendRecord(rec)
        table?.recordsByID[flowKey] = nil
    }
}

// TCP 流表：key = "srcIP:srcPort->dstIP:dstPort"
final class TCPTable {
    var flows: [String: TCPFlow] = [:]
    var recordsByID: [String: CaptureRecord] = [:]
    let queue = DispatchQueue(label: "tcp.table")
    weak var tun: TunLoop?
    var onRecord: ((CaptureRecord) -> Void)?

    func handlePacket(hdr: IPv4Header, tcp: TCPHeader, payload: [UInt8], packetData: Data) {
        let key = "\(hdr.srcIP):\(tcp.srcPort)->\(hdr.dstIP):\(tcp.dstPort)"
        queue.async { [weak self] in
            guard let self = self, let tun = self.tun else { return }
            var ipID = hdr.id
            if let flow = self.flows[key] {
                flow.handlePacket(flags: tcp.flags, seq: tcp.seq, ack: tcp.ack, window: tcp.window,
                                  payload: payload, ipID: &ipID)
                // 清理死流
                if flow.closed && flow.serverOut.isEmpty {
                    let deadline = flow.lastActivity.addingTimeInterval(30)
                    if Date() > deadline {
                        self.flows[key] = nil
                    }
                }
                return
            }
            // 新连接：必须是 SYN
            guard tcp.flags & TCPHeader.SYN != 0 else { return }
            let flow = TCPFlow(srcIP: hdr.srcIP, srcPort: tcp.srcPort,
                               dstIP: hdr.dstIP, dstPort: tcp.dstPort,
                               theirSeq: tcp.seq &+ 1, table: self)
            self.flows[key] = flow
            // 建记录
            let rec = CaptureRecord(id: newRecordID(), ts: Date().timeIntervalSince1970, kind: "tcp",
                                    method: nil, url: nil, host: "\(ipString(hdr.dstIP)):\(tcp.dstPort)",
                                    status: nil, reqHeaders: nil, resHeaders: nil, reqBody: nil,
                                    resBody: nil, reqSize: 0, resSize: 0, sni: nil, dnsQuestion: nil,
                                    dnsAnswers: nil, src: ipString(hdr.srcIP), dst: "\(ipString(hdr.dstIP)):\(tcp.dstPort)",
                                    durationMs: nil, error: nil)
            flow.record = rec
            var ipID2: UInt16 = 0
            flow.handlePacket(flags: tcp.flags, seq: tcp.seq, ack: tcp.ack, window: tcp.window,
                              payload: payload, ipID: &ipID2)
            // 定时清理
            DispatchQueue.global().asyncAfter(deadline: .now() + 120) { [weak self] in
                self?.queue.async { self?.flows[key] = nil }
            }
        }
    }

    func writePacket(_ data: Data) {
        tun?.writePacket(data)
    }

    func periodicCleanup() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            for (k, flow) in self.flows {
                if now > flow.lastActivity.addingTimeInterval(120) {
                    self.flows[k] = nil
                }
            }
        }
    }
}
