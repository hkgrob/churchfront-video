import Foundation
import Network

/// Live channel levels from a Behringer WING, over the network (no USB or audio needed).
///
/// Uses the WING's native protocol, as WING Edit does: a TCP link to port 2222 asks for meters
/// (its "channel 3"), and the console sends them back over UDP to a port on this Mac, about
/// every 50 ms, for 5 s after each ask, so the ask is renewed every 2 s. See "WING Remote
/// Protocols" (Patrick-Gilles Maillot), Channel 3: Metering.
final class WingMeters: ObservableObject {
    static let shared = WingMeters()

    /// Input level of each watched channel (counted from 1), in dBFS: the louder of left and right.
    @Published private(set) var levels: [Int: Double] = [:]
    /// Each channel's name as set on the WING (1 to 40), read over OSC, for picking a speaker's mic.
    @Published private(set) var names: [Int: String] = [:]
    /// When the last meter packet came in.
    @Published private(set) var lastPacket: Date?
    @Published private(set) var state = "Off"
    private func say(_ s: String) { if state != s { state = s } }

    private var host = ""
    private var channels: [Int] = []
    private var tcp: NWConnection?
    private var udp: NWListener?
    private var udpPort: UInt16?
    private var replies: [NWConnection] = []
    private var timer: Timer?
    private var retryAt = Date.distantPast
    private var osc: NWConnection?
    private var namesAt = Date.distantPast
    /// Report id this app's meter collection goes by (the console echoes it on each packet).
    private let reportID: UInt32 = 0x4356_0001

    private init() {}

    /// Watch these channels (1 to 40) on the WING at `host`. Cheap to call often: it only
    /// reconnects when the host or channels change, or the link dropped.
    func watch(host: String, channels: [Int]) {
        let chans = Array(Set(channels.filter { (1...40).contains($0) })).sorted()
        let h = host.trimmingCharacters(in: .whitespaces)
        if h != self.host || chans != self.channels {
            stop()
            self.host = h
            self.channels = chans
        }
        guard !h.isEmpty, !chans.isEmpty else { say(h.isEmpty ? "No WING address set" : "No mic channels set"); return }
        if tcp == nil, Date() >= retryAt { connect() }
        if Date().timeIntervalSince(namesAt) > 30 { fetchNames() }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.renew() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        osc?.cancel(); osc = nil
        namesAt = .distantPast
        tcp?.cancel(); tcp = nil
        udp?.cancel(); udp = nil; udpPort = nil
        for r in replies { r.cancel() }
        replies = []
        levels = [:]
        lastPacket = nil
        say("Off")
    }

    /// Asks the WING for every channel's name over OSC (UDP 2223, "/ch/N/name"). Answers come
    /// back on the same link; names that never come back are left out.
    func fetchNames() {
        guard !host.isEmpty else { return }
        namesAt = Date()
        osc?.cancel()
        let c = NWConnection(host: NWEndpoint.Host(host), port: 2223, using: .udp)
        osc = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self, self.osc === c, case .ready = st else { return }
            for ch in 1...40 { c.send(content: Data(Self.oscString("/ch/\(ch)/name")), completion: .idempotent) }
            self.receiveNames(c)
        }
        c.start(queue: .main)
    }

    private func receiveNames(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, err in
            guard let self, self.osc === c else { return }
            if let data, let reply = Self.oscReply([UInt8](data)),
               reply.0.hasPrefix("/ch/"), reply.0.hasSuffix("/name"),
               let ch = Int(reply.0.dropFirst(4).dropLast(5)) {
                var n = self.names
                n[ch] = reply.1.trimmingCharacters(in: .whitespaces)
                if n != self.names { self.names = n }
            }
            if err == nil { self.receiveNames(c) }
        }
    }

    /// An OSC string: the text, a zero, padded with zeros to a multiple of 4 bytes.
    static func oscString(_ s: String) -> [UInt8] {
        var b = Array(s.utf8) + [0]
        while b.count % 4 != 0 { b.append(0) }
        return b
    }

    /// The address and first string argument of an OSC reply ("/ch/1/name", ",s", "Pastor").
    static func oscReply(_ b: [UInt8]) -> (String, String)? {
        func string(at i: Int) -> (String, Int)? {
            guard i < b.count, let end = b[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: b[i..<end], as: UTF8.self)
            return (s, (end + 4) / 4 * 4)
        }
        guard let a = string(at: 0), let t = string(at: a.1), t.0.hasPrefix(","),
              t.0.dropFirst().first == "s", let v = string(at: t.1) else { return nil }
        return (a.0, v.0)
    }

    /// True when meter packets are coming in.
    var live: Bool { lastPacket.map { Date().timeIntervalSince($0) < 2 } ?? false }

    private func connect() {
        say("Connecting to \(host)…")
        // The UDP port the console sends meters to.
        guard let listener = try? NWListener(using: .udp, on: .any) else { say("Couldn't open a port for meters"); return }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            self.replies.append(c)
            if self.replies.count > 4 { self.replies.removeFirst().cancel() }
            c.start(queue: .main)
            self.receive(c)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] st in
            guard let self, let listener, case .ready = st, let p = listener.port?.rawValue else { return }
            self.udpPort = p
            self.request()
        }
        udp = listener
        listener.start(queue: .main)

        let c = NWConnection(host: NWEndpoint.Host(host), port: 2222, using: .tcp)
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            switch st {
            case .ready:
                self.say("Connected to \(self.host)")
                c.send(content: Data([0xdf, 0xd1]), completion: .idempotent)
                self.request()
                self.drain(c)
            case .failed, .cancelled:
                if self.tcp === c { self.dropped() }
            case .waiting:
                if self.tcp === c { self.dropped() }
            default: break
            }
        }
        tcp = c
        c.start(queue: .main)
    }

    private func dropped() {
        tcp?.cancel(); tcp = nil
        udp?.cancel(); udp = nil; udpPort = nil
        say("Can't reach the WING at \(host)")
        retryAt = Date().addingTimeInterval(5)
    }

    /// The console sends other data on the TCP link now and then; read it and let it go.
    private func drain(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, done, err in
            guard let self, self.tcp === c else { return }
            if done || err != nil { self.dropped(); return }
            self.drain(c)
        }
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, err in
            guard let self else { return }
            if let data { self.parse(data) }
            if err == nil { self.receive(c) }
        }
    }

    /// Bytes inside a channel's data: 0xdf (the channel escape) is sent as 0xdf 0xde.
    private static func escaped(_ bytes: [UInt8]) -> [UInt8] {
        bytes.flatMap { $0 == 0xdf ? [0xdf, 0xde] : [$0] }
    }

    private var idBytes: [UInt8] { [UInt8(reportID >> 24 & 0xff), UInt8(reportID >> 16 & 0xff), UInt8(reportID >> 8 & 0xff), UInt8(reportID & 0xff)] }

    /// Asks for the channels' meters: the UDP port, the report id, then one channel token per channel.
    static func requestBytes(port: UInt16, id: [UInt8], channels: [Int]) -> [UInt8] {
        var b: [UInt8] = [0xdf, 0xd3, 0xd3] + escaped([UInt8(port >> 8), UInt8(port & 0xff)])
        b += [0xd4] + escaped(id) + [0xdc]
        for ch in channels { b += [0xa0, UInt8(ch - 1)] }
        b += [0xde, 0xdf, 0xd1]
        return b
    }

    private func request() {
        guard let c = tcp, let port = udpPort, !channels.isEmpty else { return }
        c.send(content: Data(Self.requestBytes(port: port, id: idBytes, channels: channels)), completion: .idempotent)
    }

    /// Meters stop 5 s after the last ask; renew them (and reconnect if the link dropped).
    private func renew() {
        if tcp == nil {
            if Date() >= retryAt, !host.isEmpty, !channels.isEmpty { connect() }
            return
        }
        guard let c = tcp, let port = udpPort else { return }
        let b: [UInt8] = [0xdf, 0xd3, 0xd3] + Self.escaped([UInt8(port >> 8), UInt8(port & 0xff)]) + [0xd4] + Self.escaped(idBytes) + [0xdf, 0xd1]
        c.send(content: Data(b), completion: .idempotent)
        if !live, lastPacket != nil { say("Connected, but no meters coming back") }
    }

    /// A meter packet: the 4-byte report id, then 8 signed big-endian words per channel, in the
    /// order asked (input left, input right, output left, output right, gate key, gate gain,
    /// dyn key, dyn gain), levels in 1/256 dB.
    private func parse(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 4 + 16 * channels.count, Array(b[0..<4]) == idBytes else { return }
        func word(_ i: Int) -> Double { Double(Int16(bitPattern: UInt16(b[4 + i * 2]) << 8 | UInt16(b[5 + i * 2]))) / 256 }
        var out: [Int: Double] = [:]
        for (n, ch) in channels.enumerated() { out[ch] = max(word(n * 8), word(n * 8 + 1)) }
        levels = out
        lastPacket = Date()
        say("Receiving meters from \(host)")
    }
}
