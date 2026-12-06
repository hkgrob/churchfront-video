import Foundation
import Combine
import CueATEM

/// Auto switch: cuts (or fades) to whoever starts talking.
///
/// Each speaker in Setup pairs a person with the camera following them and their mic's WING
/// channel. While it's armed, someone whose mic stays above the talking level for `talkTime`
/// (sooner, `handTalkTime`, when their tracking camera sees a hand held up by the mouth) is put
/// on Live, as long as the person on Live has gone quiet and the shot has been up for `minHold`.
/// If both talk at once it stays where it is. Any switch it didn't make itself (Cut, Fade, a
/// source key, the hardware panel, Claude) turns it off, so a person always has the last word.
final class AutoSwitch: ObservableObject {
    static let shared = AutoSwitch()

    @Published private(set) var armed = false
    /// What it's doing, or why it isn't, in a few words for the button and Setup.
    @Published private(set) var status = "Off"
    private func say(_ s: String) { if status != s { status = s } }

    private struct Talk {
        var since: Date?
        var last = Date.distantPast
        var handSince: Date?
    }
    private var talk: [Int: Talk] = [:]          // by speaker index
    private var timer: Timer?
    private var lastSwitch = Date.distantPast
    private var expected: Int?                    // the input it last put on Live
    private var seenProgram: Int?
    /// How many Setup cards showing levels are on screen. The WING is only listened to while
    /// Auto switch is on or one of these is showing, so it costs no network otherwise.
    var setupShowing = 0

    private var booth: Booth { Booth.shared }
    private var cfg: AutoSwitchConfig { booth.store.config.autoSwitch }

    private init() {}

    /// Checks every 0.1 s. Watches the WING only while armed, or while Setup shows the levels.
    func attach() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func toggle() { armed ? disarm("Off") : arm() }

    func arm() {
        let speakers = resolved()
        guard speakers.count >= 2 else {
            say("Set up two or more speakers first (Setup, Tracking)")
            return
        }
        armed = true
        talk = [:]
        lastSwitch = Date()
        expected = nil
        seenProgram = booth.atem.state.program[booth.me]
        say("Listening")
        // Start each camera following its person, by their stage-scan name, if it isn't already.
        for sp in speakers where !AutoTracker.shared.isTracking(sp.camera.id) {
            if let n = sp.name, StageCast.shared.look(n) != nil { AutoTracker.shared.start(sp.camera, person: n) }
        }
    }

    func disarm(_ why: String) {
        armed = false
        say(why)
    }

    struct Speaker {
        let index: Int
        let name: String?
        let camera: PTZCamera
        let input: Int
        let channel: Int
    }

    /// The speakers whose camera and channel are both set and known.
    func resolved() -> [Speaker] {
        let cams = booth.ptz.cameras
        return (cfg.speakers ?? []).enumerated().compactMap { i, sp in
            guard let cn = sp.camera, let ch = sp.channel, (1...40).contains(ch),
                  let cam = cams.first(where: { $0.name.caseInsensitiveCompare(cn) == .orderedSame }),
                  let input = cam.atemInput else { return nil }
            let name = sp.name.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            return Speaker(index: i, name: name, camera: cam, input: input, channel: ch)
        }
    }

    private func tick() {
        let speakers = resolved()
        let meters = WingMeters.shared
        if speakers.isEmpty || (!armed && setupShowing == 0) { if meters.state != "Off" { meters.stop() }; return }
        meters.watch(host: cfg.wingHost ?? AutoSwitchConfig.defaultWingHost, channels: speakers.map(\.channel))
        let now = Date()
        let level = cfg.talkLevel ?? -40

        // Who's talking: above the level, held through the short gaps between words.
        for sp in speakers {
            var t = talk[sp.index] ?? Talk()
            if meters.live, let l = meters.levels[sp.channel], l > level {
                t.last = now
                if t.since == nil { t.since = now }
            } else if now.timeIntervalSince(t.last) > 0.5 {
                t.since = nil
            }
            // A hand held up by the mouth, seen by the camera following them for a moment.
            if let s = AutoTracker.shared.sessions[sp.camera.id], s.phase == .following,
               now.timeIntervalSince(s.lastSeen) < 0.5, s.target?.micUp == true {
                if t.handSince == nil { t.handSince = now }
            } else {
                t.handSince = nil
            }
            talk[sp.index] = t
        }

        guard armed else { return }
        let atem = booth.atem
        let me = booth.me
        guard let program = atem.state.program[me] else { say("No switcher"); return }

        // Someone else switched: hand it back to them.
        if program != seenProgram {
            seenProgram = program
            if program != expected {
                disarm("Off: switched by hand")
                return
            }
        }
        guard meters.live else { say(meters.state); return }
        if atem.state.inTransition[me] == true { return }

        let onAir = speakers.first { $0.input == program }
        let hold = cfg.minHold ?? 3
        if now.timeIntervalSince(lastSwitch) < hold { say("Holding \(onAir.map { label($0) } ?? "shot")"); return }
        // The person on Live is still talking (or only just stopped): stay with them.
        if let o = onAir, now.timeIntervalSince(talk[o.index]?.last ?? .distantPast) < (cfg.quietTime ?? 1.5) {
            say("On \(label(o))")
            return
        }
        let ready = speakers.filter { sp in
            guard sp.input != program, let t = talk[sp.index], let since = t.since else { return false }
            let hand = t.handSince.map { now.timeIntervalSince($0) > 0.25 } ?? false
            return now.timeIntervalSince(since) >= (hand ? (cfg.handTalkTime ?? 0.3) : (cfg.talkTime ?? 0.8))
        }
        // Two or more starting at once: wait until it's clear who has the floor.
        guard ready.count == 1, let next = ready.first else {
            say(ready.isEmpty ? (onAir.map { "On \(label($0))" } ?? "Listening") : "More than one talking: holding")
            return
        }
        take(next, me: me)
    }

    private func take(_ sp: Speaker, me: Int) {
        let atem = booth.atem
        expected = sp.input
        lastSwitch = Date()
        say("Switched to \(label(sp))")
        if cfg.fade == true {
            atem.setPreview(sp.input, me: me)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.armed, self.expected == sp.input else { return }
                atem.auto(me: me)
            }
        } else {
            atem.setProgram(sp.input, me: me)
        }
    }

    private func label(_ sp: Speaker) -> String { sp.name ?? sp.camera.name }

    /// The level and talking state of each speaker now, for Setup.
    func reading(_ index: Int) -> (level: Double?, talking: Bool, hand: Bool) {
        let sp = resolved().first { $0.index == index }
        let t = talk[index]
        return (sp.flatMap { WingMeters.shared.levels[$0.channel] }, t?.since != nil, t?.handSince != nil)
    }
}
