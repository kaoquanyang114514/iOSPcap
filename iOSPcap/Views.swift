import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            HomeView().tabItem { Label("首页", systemImage: "shield.lefthalf.filled") }
            RequestsView().tabItem { Label("请求", systemImage: "list.bullet") }
            DnsView().tabItem { Label("DNS", systemImage: "globe") }
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}

// MARK: - 首页
struct HomeView: View {
    @ObservedObject var vpn = VPNManager.shared
    @State var totalRecords = 0
    @State var httpCount = 0
    @State var tlsCount = 0
    @State var dnsCount = 0
    @State var timer: Timer.TimerPublisher = Timer.publish(every: 1, on: .main, in: .common)

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                // VPN 开关
                VStack(spacing: 12) {
                    Toggle(isOn: Binding(get: { vpn.vpnEnabled }, set: { on in
                        if on { vpn.startVPN() } else { vpn.stopVPN() }
                    })) {
                        Text("抓包 VPN").font(.title3.bold())
                    }
                    .toggleStyle(.switch)
                    .padding(.horizontal, 30)
                    Text(vpn.statusText).font(.caption).foregroundColor(.secondary)
                }
                .padding(.top, 30)

                // 统计卡片
                HStack(spacing: 12) {
                    statCard("总计", "\(totalRecords)", color: .blue)
                    statCard("HTTP", "\(httpCount)", color: .green)
                    statCard("TLS", "\(tlsCount)", color: .orange)
                    statCard("DNS", "\(dnsCount)", color: .purple)
                }
                .padding(.horizontal)

                Spacer()
            }
            .navigationBarTitle("iOS 抓包", displayMode: .inline)
            .onAppear {
                vpn.checkStatus()
                refreshStats()
                timer = Timer.publish(every: 1, on: .main, in: .common)
                _ = timer.connect()
            }
            .onReceive(timer) { _ in
                refreshStats()
            }
        }
    }

    func statCard(_ title: String, _ value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title2.bold()).foregroundColor(color)
            Text(title).font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    func refreshStats() {
        DispatchQueue.global().async {
            let recs = CaptureShare.readRecords(limit: 5000)
            DispatchQueue.main.async {
                totalRecords = recs.count
                httpCount = recs.filter { $0.kind == "http" }.count
                tlsCount = recs.filter { $0.kind == "tls" }.count
                dnsCount = recs.filter { $0.kind == "dns" }.count
            }
        }
    }
}

// MARK: - 请求列表
struct RequestsView: View {
    @State var records: [CaptureRecord] = []
    @State var searchText = ""
    @State var filterKind = "全部"
    @State var timer = Timer.publish(every: 1, on: .main, in: .common)

    var filtered: [CaptureRecord] {
        var rs = records
        if filterKind != "全部" { rs = rs.filter { $0.kind == filterKind } }
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            rs = rs.filter {
                ($0.host ?? "").lowercased().contains(q) ||
                ($0.url ?? "").lowercased().contains(q) ||
                ($0.sni ?? "").lowercased().contains(q) ||
                ($0.dnsQuestion ?? "").lowercased().contains(q)
            }
        }
        return rs
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 过滤条
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["全部", "http", "tls", "dns", "udp"], id: \.self) { k in
                            Text(k)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(filterKind == k ? Color.blue : Color(.secondarySystemBackground))
                                .foregroundColor(filterKind == k ? .white : .primary)
                                .cornerRadius(14)
                                .onTapGesture { filterKind = k }
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical, 6)

                if records.isEmpty {
                    Spacer()
                    Text("暂无数据\n开启 VPN 后使用任意联网 App").multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                    Spacer()
                } else {
                    List(filtered.reversed(), id: \.id) { rec in
                        NavigationLink(destination: RequestDetailView(record: rec)) {
                            recordRow(rec)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(text: $searchText, prompt: "搜索 host / url / sni")
            .navigationBarTitle("请求", displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") {
                        CaptureShare.clearRecords()
                        records = []
                    }
                }
            }
            .onAppear {
                records = CaptureShare.readRecords(limit: 2000)
                timer = Timer.publish(every: 1, on: .main, in: .common)
                _ = timer.connect()
            }
            .onReceive(timer) { _ in
                records = CaptureShare.readRecords(limit: 2000)
            }
        }
    }

    func recordRow(_ r: CaptureRecord) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(kindBadge(r.kind))
                    .font(.caption2.bold())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(colorFor(r.kind).opacity(0.2))
                    .foregroundColor(colorFor(r.kind))
                    .cornerRadius(4)
                Text(r.host ?? r.dnsQuestion ?? "(未知)")
                    .font(.subheadline).fontWeight(.medium)
                    .lineLimit(1)
                Spacer()
                if let st = r.status {
                    Text("\(st)").font(.caption).foregroundColor(st < 400 ? .green : .red)
                }
            }
            if let url = r.url { Text(url).font(.caption).foregroundColor(.secondary).lineLimit(1) }
            if let q = r.dnsQuestion { Text(q).font(.caption).foregroundColor(.secondary) }
            HStack(spacing: 8) {
                if let rs = r.reqSize { Text("↑\(formatSize(rs))").font(.caption2).foregroundColor(.secondary) }
                if let rs = r.resSize { Text("↓\(formatSize(rs))").font(.caption2).foregroundColor(.secondary) }
                if let ms = r.durationMs { Text(String(format: "%.0fms", ms)).font(.caption2).foregroundColor(.secondary) }
                if let sni = r.sni { Text("SNI: \(sni)").font(.caption2).foregroundColor(.orange).lineLimit(1) }
            }
        }
        .padding(.vertical, 2)
    }

    func kindBadge(_ k: String) -> String {
        switch k {
        case "http": return "HTTP"
        case "tls": return "TLS"
        case "dns": return "DNS"
        case "udp": return "UDP"
        default: return k.uppercased()
        }
    }

    func colorFor(_ k: String) -> Color {
        switch k {
        case "http": return .green
        case "tls": return .orange
        case "dns": return .purple
        case "udp": return .blue
        default: return .gray
        }
    }

    func formatSize(_ n: Int) -> String {
        n > 1048576 ? String(format: "%.1fMB", Double(n)/1048576) :
        n > 1024 ? String(format: "%.1fKB", Double(n)/1024) : "\(n)B"
    }
}

// MARK: - 请求详情
struct RequestDetailView: View {
    let record: CaptureRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                section("基本信息") {
                    kv("类型", record.kind)
                    if let m = record.method { kv("方法", m) }
                    if let u = record.url { kv("URL", u) }
                    if let h = record.host { kv("Host", h) }
                    if let s = record.status { kv("状态", "\(s)") }
                    if let sni = record.sni { kv("SNI", sni) }
                    if let q = record.dnsQuestion { kv("域名", q) }
                    if let ans = record.dnsAnswers, !ans.isEmpty {
                        ForEach(ans, id: \.self) { kv("回答", $0) }
                    }
                    if let src = record.src { kv("来源", src) }
                    if let dst = record.dst { kv("目标", dst) }
                    if let ms = record.durationMs { kv("耗时", String(format: "%.0f ms", ms)) }
                    if let e = record.error { kv("错误", e).foregroundColor(.red) }
                }
                if let h = record.reqHeaders, !h.isEmpty {
                    section("请求头") {
                        ForEach(h.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                            kv(k, v)
                        }
                    }
                }
                if let b = record.reqBody, !b.isEmpty {
                    section("请求体") {
                        Text(b).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if let h = record.resHeaders, !h.isEmpty {
                    section("响应头") {
                        ForEach(h.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                            kv(k, v)
                        }
                    }
                }
                if let b = record.resBody, !b.isEmpty {
                    section("响应体") {
                        Text(b).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding()
        }
        .navigationTitle(record.host ?? record.kind)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("复制") {
                    UIPasteboard.general.string = detailText()
                }
            }
        }
    }

    func detailText() -> String {
        var s = ""
        if let u = record.url { s += "\(record.method ?? "GET") \(u)\n" }
        if let h = record.reqHeaders { s += "请求头: \(h)\n" }
        if let b = record.reqBody { s += "请求体: \(b)\n" }
        if let st = record.status { s += "状态: \(st)\n" }
        if let h = record.resHeaders { s += "响应头: \(h)\n" }
        if let b = record.resBody { s += "响应体: \(b)\n" }
        return s
    }

    func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(10)
    }

    func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.caption).foregroundColor(.secondary).frame(width: 70, alignment: .leading)
            Text(v).font(.caption).textSelection(.enabled)
        }
    }
}

// MARK: - DNS 页
struct DnsView: View {
    @State var records: [CaptureRecord] = []
    @State var timer = Timer.publish(every: 1, on: .main, in: .common)

    var body: some View {
        NavigationView {
            List {
                ForEach(records.reversed(), id: \.id) { rec in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rec.dnsQuestion ?? "?").font(.subheadline).fontWeight(.medium)
                        if let ans = rec.dnsAnswers, !ans.isEmpty {
                            ForEach(ans, id: \.self) { a in
                                Text("  → \(a)").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationBarTitle("DNS", displayMode: .inline)
            .onAppear { records = CaptureShare.readRecords(limit: 1000).filter { $0.kind == "dns" } }
            .onReceive(timer) { _ in records = CaptureShare.readRecords(limit: 1000).filter { $0.kind == "dns" } }
        }
    }
}

// MARK: - 设置
struct SettingsView: View {
    @State var showExport = false
    @State var exportText = ""

    var body: some View {
        NavigationView {
            List {
                Section("数据") {
                    Button("导出 HAR") { export("har") }
                    Button("导出 cURL 列表") { export("curl") }
                    Button("导出 JSON") { export("json") }
                }
                Section("说明") {
                    LabeledContent("版本", value: "1.0")
                    LabeledContent("模式", value: "HTTP 透明捕获 + TLS SNI + DNS")
                    Text("HTTPS 内容默认不解密（仅记录域名与流量）。明文 HTTP 可查看完整请求响应。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationBarTitle("设置", displayMode: .inline)
            .sheet(isPresented: $showExport) {
                ActivityView(text: exportText)
            }
        }
    }

    func export(_ fmt: String) {
        let recs = CaptureShare.readRecords(limit: 5000)
        switch fmt {
        case "har": exportText = Exporters.har(recs)
        case "curl": exportText = Exporters.curl(recs)
        default: exportText = Exporters.json(recs)
        }
        showExport = true
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
