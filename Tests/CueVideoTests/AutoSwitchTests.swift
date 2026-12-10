import XCTest
@testable import CueVideo

final class AutoSwitchTests: XCTestCase {
    /// The meter ask matches the WING protocol document's example (port 0x3737, report id 2,
    /// channel 2), sent as one message.
    func testWingMeterRequest() {
        let b = WingMeters.requestBytes(port: 0x3737, id: [0, 0, 0, 2], channels: [2])
        XCTAssertEqual(b, [0xdf, 0xd3, 0xd3, 0x37, 0x37, 0xd4, 0x00, 0x00, 0x00, 0x02, 0xdc, 0xa0, 0x01, 0xde, 0xdf, 0xd1])
        // A 0xdf inside the data is escaped.
        let e = WingMeters.requestBytes(port: 0xdf01, id: [0, 0, 0, 1], channels: [1])
        XCTAssertEqual(Array(e[3...5]), [0xdf, 0xde, 0x01])
    }

    /// Asking for a channel name and reading the answer, as in the WING protocol document.
    func testOSCNames() {
        XCTAssertEqual(WingMeters.oscString("/ch/1/name"), Array("/ch/1/name".utf8) + [0, 0])
        let reply = WingMeters.oscString("/ch/12/name") + WingMeters.oscString(",s") + WingMeters.oscString("Pastor HH")
        let r = WingMeters.oscReply(reply)
        XCTAssertEqual(r?.0, "/ch/12/name")
        XCTAssertEqual(r?.1, "Pastor HH")
    }

    /// A hand held to the mouth counts; an arm hanging or a hand on the chest doesn't.
    func testMicHeld() {
        let eye = CGPoint(x: 0.5, y: 0.3)
        let sc = 0.1
        XCTAssertTrue(AutoTracker.micHeld(eye: eye, wrists: [CGPoint(x: 0.52, y: 0.38)], scale: sc))
        XCTAssertFalse(AutoTracker.micHeld(eye: eye, wrists: [CGPoint(x: 0.55, y: 0.67)], scale: sc))   // hanging, hip height
        XCTAssertFalse(AutoTracker.micHeld(eye: eye, wrists: [CGPoint(x: 0.5, y: 0.5)], scale: sc))     // on the chest
        XCTAssertFalse(AutoTracker.micHeld(eye: eye, wrists: [CGPoint(x: 0.75, y: 0.35)], scale: sc))   // out to the side
        XCTAssertFalse(AutoTracker.micHeld(eye: eye, wrists: [CGPoint(x: 0.52, y: 0.38)], scale: nil))
    }

    /// The controller stick ignores drift near the middle, is gentle just past it and full at the edge.
    func testGamepadShape() {
        XCTAssertEqual(Gamepad.shape(0.1), 0)
        XCTAssertEqual(Gamepad.shape(-0.14), 0)
        XCTAssertEqual(Gamepad.shape(1), 1, accuracy: 1e-9)
        XCTAssertEqual(Gamepad.shape(-1), -1, accuracy: 1e-9)
        XCTAssertLessThan(Gamepad.shape(0.5), 0.5)
        XCTAssertGreaterThan(Gamepad.shape(0.5), 0)
    }
}
