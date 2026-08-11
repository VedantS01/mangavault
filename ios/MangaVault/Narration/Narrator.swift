import AVFoundation
import SwiftUI

/// Plays a chapter's transcript in reading order: baked Gemini clips when
/// present, otherwise on-device AVSpeech with a stable voice per character.
/// Drives page turns through `onTurnToPage`.
@MainActor
final class Narrator: NSObject, ObservableObject {
    @Published var isPlaying = false
    @Published var currentLine: NarrationLine?

    /// Called when playback moves onto a line on a different page (1-based).
    var onTurnToPage: ((Int) -> Void)?
    /// Called when the whole queue finishes.
    var onFinish: (() -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var clipURLForAudio: ((String) -> URL?)?
    private var queue: [NarrationLine] = []
    private var index = 0
    private var generation = 0

    private lazy var voices: [AVSpeechSynthesisVoice] = {
        let en = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        // Prefer higher-quality (enhanced/premium) voices when installed.
        let good = en.filter { $0.quality != .default }
        return (good.isEmpty ? en : good)
    }()

    override init() {
        super.init()
        synth.delegate = self
    }

    func start(lines: [NarrationLine], fromPage page: Int,
               clipURL: @escaping (String) -> URL?) {
        stop()
        queue = lines
        clipURLForAudio = clipURL
        index = queue.firstIndex { $0.page >= page } ?? 0
        guard !queue.isEmpty else { return }
        isPlaying = true
        configureAudioSession()
        playCurrent()
    }

    /// Re-sync to a page the user navigated to manually.
    func seek(toPage page: Int) {
        guard isPlaying else { return }
        generation += 1
        synth.stopSpeaking(at: .immediate)
        player?.stop()
        index = queue.firstIndex { $0.page >= page } ?? queue.count
        playCurrent()
    }

    func stop() {
        generation += 1
        isPlaying = false
        currentLine = nil
        synth.stopSpeaking(at: .immediate)
        player?.stop()
        player = nil
    }

    func toggle(lines: @autoclosure () -> [NarrationLine], page: Int,
               clipURL: @escaping (String) -> URL?) {
        if isPlaying { stop() } else { start(lines: lines(), fromPage: page, clipURL: clipURL) }
    }

    private func playCurrent() {
        guard index < queue.count else {
            isPlaying = false
            currentLine = nil
            onFinish?()
            return
        }
        let line = queue[index]
        currentLine = line
        onTurnToPage?(line.page)
        let myGen = generation

        if let audio = line.item.audio, let url = clipURLForAudio?(audio) {
            do {
                let p = try AVAudioPlayer(contentsOf: url)
                p.delegate = self
                player = p
                p.play()
                return
            } catch { /* fall through to speech */ }
        }
        speak(line.item, generation: myGen)
    }

    private func speak(_ item: NarrationItem, generation myGen: Int) {
        let u = AVSpeechUtterance(string: item.text)
        u.voice = voice(for: item)
        let tone = (item.tone ?? "").lowercased()
        let base = AVSpeechUtteranceDefaultSpeechRate
        if tone.contains("shout") || tone.contains("excit") || tone.contains("panic") || tone.contains("angry") {
            u.rate = base * 1.12; u.pitchMultiplier = 1.1
        } else if tone.contains("whisper") || tone.contains("soft") || tone.contains("sad") || tone.contains("calm") {
            u.rate = base * 0.92; u.pitchMultiplier = 0.95
        } else {
            u.rate = base
        }
        if let speaker = item.speaker, item.type == "dialogue" || item.type == "thought" {
            u.pitchMultiplier *= pitchOffset(for: speaker)
        }
        u.preUtteranceDelay = 0.05
        _ = myGen
        synth.speak(u)
    }

    private func advance(from myGen: Int) {
        guard myGen == generation, isPlaying else { return }
        index += 1
        playCurrent()
    }

    // Stable per-character selection.
    private func voice(for item: NarrationItem) -> AVSpeechSynthesisVoice? {
        guard !voices.isEmpty else { return nil }
        guard let speaker = item.speaker,
              item.type == "dialogue" || item.type == "thought" else {
            return voices.first
        }
        return voices[stableHash(speaker) % voices.count]
    }

    private func pitchOffset(for speaker: String) -> Float {
        0.85 + Float(stableHash(speaker) % 7) * 0.05  // 0.85…1.15
    }

    private func stableHash(_ s: String) -> Int {
        var h = 5381
        for b in s.lowercased().utf8 { h = ((h << 5) &+ h) &+ Int(b) }
        return abs(h)
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }
}

extension Narrator: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer,
                                       didFinish u: AVSpeechUtterance) {
        Task { @MainActor in advance(from: generation) }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer,
                                       didCancel u: AVSpeechUtterance) {}
}

extension Narrator: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in advance(from: generation) }
    }
}
