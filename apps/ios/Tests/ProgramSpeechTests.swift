import AVFAudio
@testable import Mesh
import XCTest

final class ProgramSpeechTests: XCTestCase {
    func testChoiceFollowsTheLanguageAndUnavailableVoicesFallBackToAutomatic() throws {
        let suite = "test.reader.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = AnswerVoice(id: "com.apple.voice.a", language: "en-US", quality: .enhanced, traits: [])
        let b = AnswerVoice(id: "com.apple.voice.b", language: "en-GB", quality: .default, traits: [])
        let tr = AnswerVoice(id: "com.apple.voice.c", language: "tr-TR", quality: .default, traits: [])
        let options = AnswerVoice.Options(target: "en", voices: [a,b], automatic: a)
        options.save(b.id, in: defaults)
        XCTAssertEqual(options.selected(in: defaults)?.id, b.id)
        let sameLanguage = AnswerVoice.Options(target: "en-US", voices: [a,b], automatic: a)
        XCTAssertEqual(sameLanguage.selected(in: defaults)?.id, b.id)
        options.save("org.example.invalid", in: defaults)
        XCTAssertEqual(options.selected(in: defaults)?.id, b.id)
        let afterRemoval = AnswerVoice.Options(target: "en", voices: [a], automatic: a)
        XCTAssertNil(afterRemoval.selected(in: defaults))
        let differentLanguage = AnswerVoice.Options(target: "tr", voices: [tr], automatic: tr)
        XCTAssertNil(differentLanguage.selected(in: defaults))
        options.save(nil, in: defaults)
        XCTAssertNil(options.selected(in: defaults))
    }

    func testQualityLanguageAndAccent() {
        let mac = AnswerVoice(id: "com.apple.voice.en-compact", language: "en-US", quality: .default, traits: [])
        let a = AnswerVoice(id: "com.apple.voice.en-au", language: "en-AU", quality: .enhanced, traits: [])
        let b = AnswerVoice(id: "com.apple.voice.en-us", language: "en-US", quality: .enhanced, traits: [])
        let premium = AnswerVoice(id: "com.apple.voice.en-gb", language: "en-GB", quality: .premium, traits: [])
        let tr = AnswerVoice(id: "com.apple.voice.tr", language: "tr-TR", quality: .default, traits: [])
        let available = [mac, a, b, tr]
        func pick(_ target: String, _ voices: [AnswerVoice]) -> String? {
            AnswerVoice.choose(voices, target: target, preferred: ["en-US"], defaultID: mac.id)?.id
        }
        XCTAssertEqual(pick("en", available), b.id)
        XCTAssertEqual(pick("en-AU", available), a.id)
        XCTAssertEqual(pick("en", available + [premium]), premium.id)
        XCTAssertEqual(pick("tr", available + [premium]), tr.id)
        XCTAssertEqual(pick("en", [mac]), mac.id)
        XCTAssertNil(pick("ja", available))
    }

    func testExcludeNoveltyPersonalAndExtensionVoices() {
        let choices = [
            AnswerVoice(id: "com.apple.voice.personal", language: "en-US", quality: .premium, traits: [.isPersonalVoice]),
            AnswerVoice(id: "com.apple.voice.novelty", language: "en-US", quality: .premium, traits: [.isNoveltyVoice]),
            AnswerVoice(id: "org.example.external.voice", language: "en-US", quality: .premium, traits: [])
        ]
        XCTAssertNil(AnswerVoice.choose(choices, target: "en-US", preferred: [], defaultID: choices.last?.id))
        XCTAssertTrue(AnswerVoice.matching(choices, target: "en").isEmpty)
    }

    func testShortInputUsesDefaultAndFullSentencesMatchTheirLanguage() {
        XCTAssertNil(AnswerVoice.language(of: "Hi 👋 12."))
        XCTAssertEqual(AnswerVoice.language(of: "Bu akşam saat altıda mavi çadırın önünde arkadaşlarınla buluşabilirsin."), "tr")
        XCTAssertEqual(AnswerVoice.language(of: "Please meet your friends at the blue tent this evening at six o'clock."), "en")
    }

    @MainActor func testSpeechReadsVisibleMarkdownAndTableCells() {
        let source = """
        # Meetup

        - Bring **water**
        - Check [the map](https://example.org/private-link)

        |Place|Time|
        |---|---|
        |Tent|Six|
        """
        let result = ProgramSpeech.plainText(source)
        for word in ["Meetup", "Bring water", "Check the map", "Place, Time", "Tent, Six"] {
            XCTAssertTrue(result.contains(word), result)
        }
        for invisible in ["#", "https://", "private-link", "**", "|", "---"] {
            XCTAssertFalse(result.contains(invisible), result)
        }
    }

    @MainActor func testNeverReadPreviewsFailuresOrNotes() {
        let reader = ProgramSpeech()
        var turn = ProgramExchange(id: "1234567890abcdef", question: "Where?", tell: false,
                                   transfer: nil, deadline: .now + .seconds(15))
        turn.response = "A partial answer."
        for state: ProgramExchange.Stage in [.sending, .waiting, .streaming, .failed, .recording, .delivered] {
            turn.stage = state
            reader.toggle(turn)
            XCTAssertNil(reader.playback)
            XCTAssertNil(reader.problem)
        }
        var note = ProgramExchange(id: turn.id, question: "Hi", tell: true, transfer: nil, deadline: turn.deadline)
        note.stage = .answered
        note.response = "This is a note."
        reader.toggle(note)
        XCTAssertNil(reader.playback)
        XCTAssertNil(reader.problem)
    }

    #if targetEnvironment(simulator)
    @MainActor func testInstalledVoiceAndStoppingForLiveAudio() async throws {
        let prefs = UserDefaults.standard
        let old = prefs.object(forKey: "silent")
        defer { prefs.set(old, forKey: "silent") }
        prefs.set(true, forKey: "silent")
        let live = Live()
        defer { live.reader.stop() }
        var turn = ProgramExchange(id: "1234567890abcdef", question: "Where?", tell: false,
                                   transfer: nil, deadline: .now + .seconds(30))
        turn.response = "Meet everyone by the blue tent at six this evening. Make sure to arrive in plenty of time."
        turn.stage = .answered
        let voice = try XCTUnwrap(AnswerVoice.installed(for: turn.response))
        XCTAssertTrue(voice.language.hasPrefix("en"))
        live.reader.toggle(turn)
        XCTAssertEqual(live.reader.playback?.id, turn.id)
        live.reader.toggle(turn)
        XCTAssertNil(live.reader.playback)
        live.reader.toggle(turn)
        await Task.yield()
        XCTAssertEqual(live.reader.playback?.voice, voice.name)
        live.visible = false
        XCTAssertNil(live.reader.playback)
        XCTAssertFalse(live.canReadAnswer)
    }
    #endif
}
