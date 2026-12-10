import AppKit
import SwiftUI
import GameController
import CueATEM

/// An Xbox (or any MFi / DualShock / DualSense) controller, wired over USB or on Bluetooth.
/// macOS 15 (Sequoia) and later know wired Xbox controllers; Bluetooth ones work on 14 too.
///
///   Left stick        pan and tilt the camera on Next (gentle near the middle, fast at the edge)
///   Right trigger     zoom in (harder = faster)      Left trigger   zoom out
///   A                 Cut                             B              Fade
///   D-pad left/right  previous / next source onto Next
///   D-pad up/down     tracking shot closer / wider for the camera on Next
///   X                 start or stop auto tracking on the camera on Next
///   Y                 Auto switch on or off
///
/// As with the keyboard, it only acts in the Operator view while Churchfront Video is in front
/// and no dialog is showing, and only the camera on Next moves, never the one on Live.
final class Gamepad: ObservableObject {
    static let shared = Gamepad()

    /// The controller's name while one is connected, for Setup.
    @Published private(set) var connected: String?

    private var timer: Timer?
    private var last = Snapshot()
    private var driving = false
    private var lastZoom = 0.0
    private var booth: Booth { Booth.shared }

    private struct Snapshot {
        var a = false, b = false, x = false, y = false
        var left = false, right = false, up = false, down = false
    }

    private init() {}

    func attach() {
        let c = NotificationCenter.default
        c.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        c.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        GCController.startWirelessControllerDiscovery {}
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    private var pad: GCExtendedGamepad? { GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad }

    private func refresh() {
        let name = GCController.controllers().first(where: { $0.extendedGamepad != nil }).map { $0.vendorName ?? "Game controller" }
        if connected != name { connected = name }
        if name == nil { release() }
    }

    /// Stops anything the stick or triggers have going.
    private func release() {
        if driving { booth.ptz.stopDrive(); driving = false }
        if lastZoom != 0 { booth.ptz.zoom(0); lastZoom = 0 }
    }

    /// The same rule as the keyboard: Operator view, our main window in front, no sheet.
    private var allowed: Bool {
        guard NSApp.isActive, booth.view == .operate, let w = NSApp.keyWindow,
              w.title == Booth.mainWindowTitle, w.attachedSheet == nil else { return false }
        return true
    }

    /// A stick axis with the drift taken out and a curve that gives fine control near the middle.
    static func shape(_ v: Float, dead: Double = 0.15) -> Double {
        let a = abs(Double(v))
        guard a > dead else { return 0 }
        let t = min(1, (a - dead) / (1 - dead))
        return (v < 0 ? -1 : 1) * t * t
    }

    private func tick() {
        guard let p = pad else { return }
        guard allowed else { release(); last = read(p); return }
        let now = read(p)
        defer { last = now }
        let atem = booth.atem, me = booth.me, ptz = booth.ptz
        let cam = booth.cameraOnNext

        // Pan, tilt and zoom: only the camera on Next.
        if let cam, cam.id != ptz.selected { ptz.selected = cam.id }
        let x = Self.shape(p.leftThumbstick.xAxis.value), y = Self.shape(p.leftThumbstick.yAxis.value)
        if cam != nil, x != 0 || y != 0 {
            ptz.drive(x: x, y: y); driving = true
        } else if driving {
            ptz.stopDrive(); driving = false
        }
        let zRaw = Double(p.rightTrigger.value) - Double(p.leftTrigger.value)
        let z = cam == nil || abs(zRaw) < 0.08 ? 0 : (zRaw * 10).rounded() / 10
        if z != lastZoom { ptz.zoom(z); lastZoom = z }

        // Buttons act once, as they go down.
        if now.a && !last.a { atem.cut(me: me) }
        if now.b && !last.b { atem.auto(me: me) }
        if now.y && !last.y { AutoSwitch.shared.toggle() }
        if now.x && !last.x, let cam {
            let t = AutoTracker.shared
            if t.isTracking(cam.id) { t.stop(cam.id) } else { t.start(cam) }
        }
        if (now.left && !last.left) || (now.right && !last.right) {
            let src = booth.store.volunteerSources(atem.state)
            if !src.isEmpty {
                let at = src.firstIndex { $0.input == atem.state.preview[me] }
                let step = now.right && !last.right ? 1 : -1
                let i = at.map { ($0 + step + src.count) % src.count } ?? 0
                atem.setPreview(src[i].input, me: me)
            }
        }
        if (now.up && !last.up) || (now.down && !last.down), let cam {
            let t = AutoTracker.shared
            let sizes = ShotSize.allCases        // shoulders, waist, full: closest first
            let cur = t.sessions[cam.id]?.size ?? t.chosenSize[cam.id] ?? .waist
            let i = sizes.firstIndex(of: cur) ?? 1
            let j = max(0, min(sizes.count - 1, i + (now.up && !last.up ? -1 : 1)))
            t.setSize(cam.id, sizes[j])
        }
    }

    private func read(_ p: GCExtendedGamepad) -> Snapshot {
        Snapshot(a: p.buttonA.isPressed, b: p.buttonB.isPressed, x: p.buttonX.isPressed, y: p.buttonY.isPressed,
                 left: p.dpad.left.isPressed, right: p.dpad.right.isPressed,
                 up: p.dpad.up.isPressed, down: p.dpad.down.isPressed)
    }
}

/// Setup card: whether a controller is connected, and what each control does.
struct GamepadSetup: View {
    @ObservedObject var pad = Gamepad.shared

    var body: some View {
        Card(title: "Game controller", help: "Plug an Xbox controller in over USB (macOS 15 or later) or pair one on Bluetooth. It works in the Operator view while Churchfront Video is in front, and only moves the camera on Next.") {
            Text(pad.connected.map { "Connected: \($0)" } ?? "No controller connected")
                .font(.sans(12)).foregroundStyle(pad.connected == nil ? T.inkSubtle : T.success)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Self.map, id: \.0) { row in
                    HStack(alignment: .top) {
                        Text(row.0).font(.sans(12)).frame(width: 140, alignment: .leading)
                        Text(row.1).font(.sans(12)).foregroundStyle(T.inkMuted)
                    }
                }
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
    }

    static let map: [(String, String)] = [
        ("Left stick", "Pan and tilt the camera on Next"),
        ("Right / left trigger", "Zoom in / out"),
        ("A", "Cut"),
        ("B", "Fade"),
        ("D-pad left / right", "Previous / next source onto Next"),
        ("D-pad up / down", "Tracking shot closer / wider"),
        ("X", "Start or stop auto tracking on the camera on Next"),
        ("Y", "Auto switch on or off"),
    ]
}
