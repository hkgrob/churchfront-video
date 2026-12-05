# Tilt bounce fix: apply and test

## Apply
In the HCSwitcher source folder on the Mac:

    patch -p1 < tilt-bounce.patch
    swift test --filter StageTests     # includes the new testTiltNotYetSeen
    ./build.sh debug

(Or copy the four files in files/ over Sources/CueVideo/ and Tests/CueVideoTests/.)

## What changed (tilt only; pan is untouched)
1. Tilt allows for picture delay. The preview is ~0.45 s behind, so the camera kept tilting
   after the eyes had already reached the line, overshot, came back, overshot again.
   It now subtracts the tilt it has already sent but can't see yet.
2. Tilt stops once the eyes cross the line, instead of chasing to a narrow inner band.
3. Up/down "walking" feed-forward is off. It was mostly the camera's own tilt read back
   out of step, which pushed the tilt further past the line.
4. Gentler tilt pull: 0.6 instead of the shared 1.2.
5. The learned tilt response can't drop below 0.6 (short tilt moves made it look slow,
   which scaled every tilt command up).
6. Slightly wider vertical dead zone: 0.06 shoulders and waist, 0.05 full (was 0.05 / 0.04).

## Tuning knobs (config.json "trackTuning", or Claude's set_tracking_tuning)
    "trackTuning": { "tiltCorrection": 0.6, "tiltPredict": 1, "tiltSettle": 0.6,
                     "tiltMotion": 0, "tiltMinGain": 0.6 }
Dead zone per shot: "framing": { "waist": { "deadY": 0.06 } }

## At the booth (not live)
1. Track someone standing still at the pulpit, waist shot. The tilt should make one move
   and stop, with no up-down-up.
2. Have them look down at notes and back up. At most one small move each way.
3. Try a close (shoulders) shot. Bounce was worst when zoomed in.
4. Still bouncing: lower tiltCorrection to 0.4, then raise deadY to 0.08.
5. Slow or never quite reaching the line: raise tiltCorrection to 0.8, or try tiltPredict 0.7.
6. Send ~/Library/Logs/CueVideo/tracking.csv if it still misbehaves. The new columns
   tilting, err_y_seen and tilt_gain show what the tilt was doing.
