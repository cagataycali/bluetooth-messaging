import AVFAudio
import NaturalLanguage
import Observation
import SwiftUI

/// Reading a finished reply is a local playback action. It never re-sends the
/// question, opens the microphone or turns a text program into a voice program.
@MainActor @Observable
final class ProgramSpeech: NSObject, AVSpeechSynthesizerDelegate {
    struct Playback: Equatable {
        let id: String
        let voice: String
    }

    struct Choice: Identifiable {
        let id: String
        let options: AnswerVoice.Options
    }

    private(set) var playback: Playback?
    var problem: String?
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var starting: Task<Void, Never>?

    func choices(for turn: ProgramExchange) -> Choice? {
        stop()
        guard turn.stage == .answered, !turn.tell else { return nil }
        let text = Self.plainText(turn.response)
        guard !text.isEmpty else { problem = "This answer has no text to read."; return nil }
        return Choice(id: turn.id, options: AnswerVoice.options(for: text))
    }

    func toggle(_ turn: ProgramExchange) {
        if playback?.id == turn.id { stop(); return }
        guard turn.stage == .answered, !turn.tell, !turn.response.isEmpty else { return }
        stop()
        problem = nil
        let text = Self.plainText(turn.response)
        guard !text.isEmpty else { problem = "This answer has no text to read."; return }
        guard let voice = AnswerVoice.installed(for: text) else {
            problem = "No matching Apple voice is installed. Download a voice in Settings under Accessibility."
            return
        }
        Player.shared.stop()
        let output = AVSpeechSynthesizer()
        // Let the system manage the playback session. Never change the
        // play-and-record category or push any audio into an outgoing call.
        output.usesApplicationAudioSession = false
        output.mixToTelephonyUplink = false
        output.delegate = self
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        #if targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "silent") {
            utterance.volume = 0
            // Leave time for an accessibility driver to stop even a one-line test answer.
            utterance.rate = 0.16
        }
        #endif
        synthesizer = output
        playback = Playback(id: turn.id, voice: voice.name)
        starting = Task { [weak self, weak output] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, let output, synthesizer === output else { return }
            stop()
            problem = "Your device couldn’t start reading. Try again."
        }
        output.speak(utterance)
    }

    func stop() {
        starting?.cancel()
        starting = nil
        synthesizer?.delegate = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        playback = nil
    }

    // A finish or cancel callback for a previous tap can arrive after the next
    // tap. Match the synthesizer instance before changing the playback controls.
    nonisolated private func update(_ output: AVSpeechSynthesizer, finished: Bool) {
        Task { @MainActor [weak self, weak output] in
            guard let self, let output, output === self.synthesizer else { return }
            self.starting?.cancel()
            self.starting = nil
            if finished {
                self.synthesizer = nil
                self.playback = nil
            }
        }
    }

    nonisolated func speechSynthesizer(_ output: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        update(output, finished: false)
    }
    nonisolated func speechSynthesizer(_ output: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        update(output, finished: true)
    }
    nonisolated func speechSynthesizer(_ output: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        update(output, finished: true)
    }

    /// Use the same visible words as the transcript. A link contributes its
    /// label, a table contributes each row, and formatting has no sound.
    static func plainText(_ source: String) -> String {
        ProgramBlock.parse(source).flatMap { block -> [String] in
            switch block.kind {
            case .divider: return []
            case .table:
                return block.rows.map { row in row.map { String($0.characters) }.joined(separator: ", ") }
            default: return [String(block.text.characters)]
            }
        }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

/// Rank the Apple voices that are actually available on this device. Do not
/// request Personal Voice access or hand private replies to a voice extension.
struct AnswerVoice: Identifiable {
    let id: String
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality
    let traits: AVSpeechSynthesisVoice.Traits
    var name: String = ""

    struct Options {
        let target: String
        let voices: [AnswerVoice]
        let automatic: AnswerVoice?

        // Store a voice identifier, never a reply or an association with a specific program.
        private var preference: String {
            let locale = Locale.Language(identifier: target)
            return "mesh.reader." + (locale.languageCode?.identifier ?? target) + "." + (locale.script?.identifier ?? "")
        }

        func selected(in defaults: UserDefaults = .standard) -> AnswerVoice? {
            guard let id = defaults.string(forKey: preference) else { return nil }
            return voices.first { $0.id == id }
        }

        func save(_ id: String?, in defaults: UserDefaults = .standard) {
            guard id == nil || voices.contains(where: { $0.id == id }) else { return }
            defaults.set(id, forKey: preference)
        }
    }

    static func installed(for text: String) -> AVSpeechSynthesisVoice? {
        let installed = AVSpeechSynthesisVoice.speechVoices()
        let choices = options(for: text, installed: installed)
        let chosen = choices.selected() ?? choices.automatic
        return installed.first { $0.identifier == chosen?.id }
    }

    static func options(for text: String, installed: [AVSpeechSynthesisVoice] = AVSpeechSynthesisVoice.speechVoices()) -> Options {
        let candidates = installed.map {
            AnswerVoice(id: $0.identifier, language: $0.language, quality: $0.quality, traits: $0.voiceTraits, name: $0.name)
        }
        let system = AVSpeechSynthesisVoice.currentLanguageCode()
        let target = language(of: text) ?? system
        let voices = matching(candidates, target: target).sorted {
            if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
            return ($0.language, $0.name, $0.id) < ($1.language, $1.name, $1.id)
        }
        let best = choose(voices, target: target, preferred: [system] + Locale.preferredLanguages,
                          defaultID: AVSpeechSynthesisVoice(language: target)?.identifier)
        return Options(target: target, voices: voices, automatic: best)
    }

    static func language(of text: String) -> String? {
        let sample = String(text.prefix(1000))
        guard sample.unicodeScalars.lazy.filter(CharacterSet.letters.contains).prefix(8).count == 8 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
              language != .undetermined, probability >= 0.45 else { return nil }
        return language.rawValue
    }

    static func matching(_ voices: [AnswerVoice], target: String) -> [AnswerVoice] {
        let wanted = Locale.Language(identifier: target)
        return voices.filter {
            $0.id.hasPrefix("com.apple.") &&
            $0.traits.intersection([.isNoveltyVoice, .isPersonalVoice]).isEmpty &&
            Locale.Language(identifier: $0.language).languageCode == wanted.languageCode
        }
    }

    static func choose(_ voices: [AnswerVoice], target: String, preferred: [String], defaultID: String?) -> AnswerVoice? {
        let wanted = Locale.Language(identifier: target)
        let matches = matching(voices, target: target)
        let region = wanted.region ?? preferred.lazy.map { Locale.Language(identifier: $0) }
            .first { $0.languageCode == wanted.languageCode && $0.region != nil }?.region
        func score(_ voice: AnswerVoice) -> (Int, Int, Int, Int) {
            let locale = Locale.Language(identifier: voice.language)
            return (locale.script == wanted.script ? 1 : 0, voice.quality.rawValue,
                    locale.region == region ? 1 : 0, voice.id == defaultID ? 1 : 0)
        }
        return matches.max { score($0) < score($1) }
    }
}

struct ProgramReaderVoices: View {
    let options: AnswerVoice.Options
    let canRead: Bool
    let play: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    private var language: String {
        Locale.current.localizedString(forLanguageCode: Locale.Language(identifier: options.target).languageCode?.identifier ?? options.target)
            ?? options.target
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let voice = options.automatic {
                        row(voice, automatic: true)
                    } else {
                        Text("No matching Apple voice is installed.")
                    }
                } header: {
                    Text(language)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Choose a voice to read this answer from the start. Mesh remembers your choice for \(language) on this device.")
                        if #available(iOS 26, *) {
                            Text("For more voices, go to Settings → Accessibility → Read & Speak → Voices. Look for Premium or Enhanced.")
                        } else {
                            Text("For more voices, go to Settings → Accessibility → Spoken Content → Voices. Look for Premium or Enhanced.")
                        }
                    }
                    .foregroundStyle(Color.meshDetail)
                }
                if !options.voices.isEmpty {
                    Section("Installed voices") {
                        ForEach(options.voices) { voice in row(voice, automatic: false) }
                    }
                }
            }
            .navigationTitle("Read aloud").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ voice: AnswerVoice, automatic: Bool) -> some View {
        let choice = automatic ? nil : voice.id
        let selected = options.selected()?.id == choice
        let place = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
        let quality = voice.quality == .premium ? "Premium" : voice.quality == .enhanced ? "Enhanced" : "Standard"
        return Button { play(choice) } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "play.circle")
                    .font(.title3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(automatic ? "Automatic" : voice.name).font(.body.weight(.medium)).foregroundStyle(Color.primary)
                    Text((automatic ? "\(voice.name) · " : "") + place + " · " + quality)
                        .font(.footnote).foregroundStyle(Color.meshDetail)
                }
            }
            .frame(minHeight: 44)
        }
        .disabled(!canRead)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Read this answer from the start")
        .accessibilityIdentifier(automatic ? "reader-auto" : "reader-voice")
    }
}
