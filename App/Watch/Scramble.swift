import SwiftUI
import AVFoundation
#if targetEnvironment(macCatalyst)
import CoreAudio   // UnsafeMutableAudioBufferListPointer: AVFoundation brings it on tvOS and iOS, not on the Mac
#endif
import RerunGuideCore

/// Channel 99's picture: a mystery backdrop from the library rolling and tearing under the scramble shaders, the
/// way premium cable channels looked without a descrambler. `seed` picks the backdrop (the callers pass the slot start, so
/// each "program" gets its own). The full-screen one also plays the warble.
struct ScrambleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let seed: Int
    var audio = false
    @State private var art: URL?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            TimelineView(.animation) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
                let roll = CGFloat(t.truncatingRemainder(dividingBy: 7) / 7) * size.height   // one roll every 7 s
                VStack(spacing: 0) { picture(size); picture(size) }
                    .offset(y: -roll)
                    .frame(width: size.width, height: size.height, alignment: .top).clipped()
                    // shortcut: the layer this draws in is 1.8 times the width at the screen's scale, and past 16,384 px it
                    // stays black: a window over four times as wide as it is high (past 8,192 px in the simulator, so any
                    // iPhone there). Draw it smaller and scale it up when someone watches 99 in such a window.
                    .distortionEffect(ShaderLibrary.scrambleWarp(.float(Float(t)), .float2(size)), maxSampleOffset: CGSize(width: size.width * 0.4, height: 2))
                    .colorEffect(ShaderLibrary.scrambleColor(.float(Float(t)), .float2(size)))
            }
        }
        .background(.black)
        .task(id: seed) {
            let candidates = model.library.filter { $0.backdropPath != nil }
            art = candidates.isEmpty ? nil : model.server?.backdropURL(for: candidates[abs(seed) % candidates.count])
        }
        // The warble starts on the tune and on Play, and stops while paused (the sleep timer's stop) and away. Back from
        // the Home screen it waits while music the viewer started plays on, as a held program does.
        .onChange(of: model.playback?.paused != true, initial: true) { _, on in
            guard audio, phase != .background else { return }
            if on { ScrambleAudio.shared.start() } else { ScrambleAudio.shared.stop() }
        }
        .onChange(of: phase == .background) { _, away in
            guard audio, model.playback?.paused != true else { return }
            if away { ScrambleAudio.shared.stop() } else { ScrambleAudio.shared.start(unlessOtherAudio: true) }
        }
        .onDisappear { if audio { ScrambleAudio.shared.stop() } }
        // Back after a call or the viewer's music took the sound: nothing else restarts it. Only while the app is in front.
        .task(id: audio && phase == .active && model.playback?.paused != true) {
            guard audio, phase == .active, model.playback?.paused != true else { return }
            while (try? await Task.sleep(for: .seconds(1))) != nil { ScrambleAudio.shared.resumeIfQuiet() }
        }
    }

    @ViewBuilder private func picture(_ size: CGSize) -> some View {
        ZStack {
            // Colour bars stand in until the backdrop arrives, and are what shows when the library has no art.
            HStack(spacing: 0) {
                ForEach([Color.white, .yellow, .cyan, .green, .purple, .red, .blue], id: \.self) { $0 }
            }
            if let art { AsyncImage(url: art) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
        }
        .frame(width: size.width, height: size.height).clipped()
    }
}

/// The sound of a scrambled channel: a tone that never settles, buried in hiss. Quiet, and it stops with the picture.
/// Like `StationSting`, every AVAudio call runs on `AppAudio.queue`, so a slow audio server can't freeze the remote and
/// the sound starts in the category set before it.
final class ScrambleAudio: @unchecked Sendable {   // the engine is touched on `queue` only
    static let shared = ScrambleAudio()
    private let queue = AppAudio.queue
    private let engine = AVAudioEngine()
    private var wired = false
    /// ScrambleView wants it heard (`start` without a `stop` since), and the quiet reads in a row `resumeIfQuiet` has seen.
    private var wanted = false, quietReads = 0

    private init() {}

    /// The render block runs on the audio thread; built in a static func so it carries no actor isolation.
    private static func warble(sampleRate sr: Double) -> AVAudioSourceNodeRenderBlock {
        var phase = 0.0, lfo = 0.0, hiss: UInt32 = 2463534242
        return { _, _, frameCount, abl in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard let out = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            for i in 0..<Int(frameCount) {
                lfo += 0.9 / sr
                let hz = 260 + 140 * sin(lfo * 2 * .pi) + 40 * sin(lfo * 13.7)
                phase += hz / sr
                hiss ^= hiss << 13; hiss ^= hiss >> 17; hiss ^= hiss << 5             // xorshift noise
                let noise = (Double(hiss) / Double(UInt32.max) - 0.5) * 0.5
                let tone = sin(phase * 2 * .pi) * 0.35 + sin(phase * 4 * .pi) * 0.12
                out[i] = Float((tone + noise) * 0.18)
            }
            return noErr
        }
    }

    /// `unlessOtherAudio`: not while another app's sound has the session (back from Home); `resumeIfQuiet` brings it back.
    func start(unlessOtherAudio: Bool = false) {
        queue.async { [self] in
            wanted = true
            if !wired {
                wired = true
                let sr = 44100.0, format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
                let node = AVAudioSourceNode(format: format, renderBlock: Self.warble(sampleRate: sr))
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: format)
                engine.mainMixerNode.outputVolume = 0.6
            }
            guard !engine.isRunning else { return }
            if unlessOtherAudio, AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint { return }
            try? AVAudioSession.sharedInstance().setActive(true)   // in AppAudio's category: the player's, no mixing
            try? engine.start()
        }
    }

    func stop() { queue.async { [self] in wanted = false; engine.stop() } }

    /// Back after a call or the viewer's music stopped the engine, once no other app's sound has had the session for four
    /// reads in a row (ScrambleView asks every second while it should be heard): music still buffering is not its end.
    func resumeIfQuiet() {
        queue.async { [self] in
            guard wanted, wired, !engine.isRunning else { quietReads = 0; return }
            quietReads = AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint ? 0 : quietReads + 1
            guard quietReads >= 4 else { return }
            quietReads = 0
            try? AVAudioSession.sharedInstance().setActive(true)
            try? engine.start()
        }
    }
}
