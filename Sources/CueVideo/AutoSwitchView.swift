import SwiftUI
import CueATEM

/// Setup for auto switch (on the Tracking page): the WING, how loud counts as talking, and
/// each speaker's camera and mic channel, with their live level.
struct AutoSwitchSetup: View {
    @EnvironmentObject var store: ConfigStore
    @EnvironmentObject var ptz: PTZController
    @ObservedObject var meters = WingMeters.shared
    @ObservedObject var auto = AutoSwitch.shared

    var body: some View {
        let a = store.config.autoSwitch
        let speakers = a.speakers ?? []
        Card(title: "Auto switch", help: "Pair each speaker with the camera that follows them and their mic's channel on the WING. Turn on Auto switch under Fade and Cut: when someone talks for about a second (sooner if their camera sees a mic held up to their mouth), it cuts to their camera, once the person on Live has gone quiet. Each shot stays up at least 3 seconds; if two people talk at once it holds. Any switch made by hand turns it off. Give a speaker their name from the stage scan and turning it on starts their camera following them.") {
            row("WING address") {
                TextField(AutoSwitchConfig.defaultWingHost, text: Binding(
                    get: { a.wingHost ?? "" },
                    set: { v in store.update { $0.autoSwitch.wingHost = v.trimmingCharacters(in: .whitespaces).isEmpty ? nil : v } }))
                    .textFieldStyle(CueFieldStyle()).frame(width: 160)
                Text(meters.state).font(.sans(12)).foregroundStyle(meters.live ? T.success : T.inkSubtle).lineLimit(1)
            }
            row("Talking level") {
                Slider(value: Binding(get: { a.talkLevel ?? -40 }, set: { v in store.update { $0.autoSwitch.talkLevel = v.rounded() } }),
                       in: -70...(-10)).frame(width: 240)
                Text(String(format: "%.0f dB", a.talkLevel ?? -40)).font(.system(size: 12, design: .monospaced)).foregroundStyle(T.inkMuted)
                    .frame(width: 56, alignment: .leading)
                Text("Set it between a mic sitting idle and someone talking.").font(.sans(12)).foregroundStyle(T.inkSubtle)
            }
            row("Transition") {
                Toggle("", isOn: Binding(get: { a.fade ?? false }, set: { v in store.update { $0.autoSwitch.fade = v } }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                Text((a.fade ?? false) ? "Fade to the next speaker." : "Cut to the next speaker.").font(.sans(12)).foregroundStyle(T.inkSubtle)
            }
            ForEach(Array(speakers.enumerated()), id: \.offset) { i, sp in speakerRow(i, sp) }
            HStack(spacing: T.s3) {
                Button {
                    store.update { c in
                        var l = c.autoSwitch.speakers ?? []
                        let used = Set(l.compactMap(\.camera))
                        l.append(AutoSwitchSpeaker(name: nil, camera: (ptz.cameras.first { !used.contains($0.name) } ?? ptz.cameras.first)?.name,
                                                   channel: (l.compactMap(\.channel).max() ?? 0) + 1))
                        c.autoSwitch.speakers = l
                    }
                } label: { Label("Add speaker", systemImage: "plus") }
                Text(auto.armed ? "On: \(auto.status)" : auto.status).font(.sans(12)).foregroundStyle(auto.armed ? T.success : T.inkSubtle)
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .onAppear { auto.setupShowing += 1 }
        .onDisappear { auto.setupShowing = max(0, auto.setupShowing - 1) }
    }

    private func speakerRow(_ i: Int, _ sp: AutoSwitchSpeaker) -> some View {
        let r = auto.reading(i)
        return HStack(spacing: T.s3) {
            TextField("Name (stage scan)", text: Binding(
                get: { sp.name ?? "" },
                set: { v in edit(i) { $0.name = v.isEmpty ? nil : v } }))
                .textFieldStyle(CueFieldStyle()).frame(width: 150)
            Picker("", selection: Binding(get: { sp.camera ?? "" }, set: { v in edit(i) { $0.camera = v } })) {
                Text("Camera…").tag("")
                ForEach(ptz.cameras) { c in Text(c.name).tag(c.name) }
            }
            .labelsHidden().frame(width: 140)
            // Their mic's channel on the WING, by the name the sound team gave it there.
            Picker("", selection: Binding(get: { sp.channel ?? 1 }, set: { v in edit(i) { $0.channel = v } })) {
                ForEach(1...40, id: \.self) { ch in
                    Text(meters.names[ch].map { $0.isEmpty ? "Ch \(ch)" : "Ch \(ch) · \($0)" } ?? "Ch \(ch)").tag(ch)
                }
            }
            .labelsHidden().frame(width: 190)
            .help("The WING channel their mic comes in on. Names show once the WING answers.")
            Text(r.level.map { String(format: "%.0f dB", $0) } ?? "–").font(.system(size: 12, design: .monospaced))
                .foregroundStyle(r.talking ? T.success : T.inkMuted).frame(width: 56, alignment: .trailing)
            Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(r.hand ? T.success : T.inkSubtle.opacity(0.4))
                .help("Lights when their camera sees a mic held up to their mouth")
            Button {
                store.update { c in
                    guard var l = c.autoSwitch.speakers, i < l.count else { return }
                    l.remove(at: i)
                    c.autoSwitch.speakers = l
                }
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless).help("Remove this speaker")
            Spacer(minLength: 0)
        }
    }

    private func edit(_ i: Int, _ change: @escaping (inout AutoSwitchSpeaker) -> Void) {
        store.update { c in
            guard var l = c.autoSwitch.speakers, i < l.count else { return }
            change(&l[i])
            c.autoSwitch.speakers = l
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .center, spacing: T.s3) {
            Text(label).font(.sans(12, .semibold)).foregroundStyle(T.inkMuted).frame(width: 130, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}
