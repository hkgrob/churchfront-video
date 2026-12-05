# Auto switch: set up and test (never while live)

1. Quit the app, then run `./build.sh` (and `swift test --filter AutoSwitchTests` if you like).
2. Setup > Tracking > Auto switch. The WING address defaults to 192.168.0.100.
   Add two speakers, each with a camera and the WING channel of their mic.
   If you give each one their name from the stage scan, turning Auto switch on starts
   their camera following them.
3. Check the status next to the WING address says "Receiving meters". Talk into each mic and
   watch its level: it goes green when it's over the talking level. Set the slider between
   an idle mic and someone talking (start at -40 dB).
4. Hold a mic up to your mouth on camera while that camera is tracking you: the hand icon
   should light up.
5. Put one speaker's camera on Live. Press AUTO SWITCH (under Black). Have the other person
   talk: about 1 s later (sooner with the mic held up) it cuts to them.
6. Check the safety rules: it doesn't switch while the person on Live is still talking, and
   holds each shot 3 s. When both talk at once it holds. Pressing Cut, Fade, a number key or
   the hardware panel turns it off.

Fine-tune in config.json under "autoSwitch": talkLevel, talkTime (0.8), handTalkTime (0.3),
minHold (3), quietTime (1.5), fade (false).
