import XCTest
import AVFoundation
import UIKit
@testable import MCPDictIOS

final class IPAVoiceTests: XCTestCase {
    @MainActor func testOfflineModelsAndTableTone() async throws {
        let voice = IPAVoice.shared
        defer { voice.stop() }
        func render(_ request: IPARequest) async throws -> Data {
            let data: Data? = await withCheckedContinuation { continuation in
                voice.synthesize(request) { continuation.resume(returning: $0) }
            }
            let bytes = try XCTUnwrap(data, voice.diagnostic)
            let audio = try AVAudioPlayer(data: bytes)
            XCTAssertGreaterThan(audio.duration, 0.05)
            XCTAssertTrue(bytes.dropFirst(44).contains { $0 != 0 })
            return bytes
        }
        let expected = try await render(IPARequest("ɕiŋ53"))
        let actual = try await render(IPARequest(ToneDisplay.previewReading, table: ToneDisplay.previewTable))
        XCTAssertEqual(expected, actual)
        let different = try await render(IPARequest("tɕiaŋ˥˥"))
        XCTAssertNotEqual(different, actual)
        let oral = try await render(IPARequest("i"))
        let nasal = try await render(IPARequest("ĩ"))
        XCTAssertNotEqual(oral, nasal)
        let word = try await render(IPARequest("tʰai⁴⁴iaŋ⁰"))
        let syllables = try await render(IPARequest("tʰai44 iaŋ0"))
        XCTAssertEqual(word, syllables)

        // Tapping a cached reading must immediately supersede a slower request.
        var superseded = false
        voice.synthesize(IPARequest("ma33")) { data in
            XCTAssertNil(data)
            superseded = true
        }
        var cached: Data?
        voice.synthesize(IPARequest("ɕiŋ53")) { cached = $0 }
        XCTAssertTrue(superseded)
        XCTAssertEqual(cached, expected)

        // A cached request reaches the actual media player synchronously.
        let session = AVAudioSession.sharedInstance()
        let category = session.category, mode = session.mode, options = session.categoryOptions
        defer {
            voice.stop()
            try? session.setCategory(category, mode: mode, options: options)
        }
        try session.setCategory(.ambient)
        voice.play(IPARequest("ɕiŋ53"))
        XCTAssertEqual(session.category, .playback)
        XCTAssertEqual(session.mode, .default)
        XCTAssertTrue(voice.hasMediaPlayer, voice.diagnostic)
        voice.play(IPARequest("i"))
        XCTAssertTrue(voice.hasMediaPlayer)
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: session,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        XCTAssertFalse(voice.hasMediaPlayer)
        voice.play(IPARequest("ɕiŋ53"))
        XCTAssertTrue(voice.hasMediaPlayer)
        for _ in 0..<60 {
            if !voice.hasMediaPlayer { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(voice.hasMediaPlayer)

        var cancelled = false
        voice.synthesize(IPARequest("ta55")) { data in
            XCTAssertNil(data)
            cancelled = true
        }
        voice.stop()
        XCTAssertTrue(cancelled)
    }
}

extension IPAVoiceTests {
    @MainActor func testMapReadingsStaySelectableWithoutPlaybackOnReuse() throws {
        let view = LabelAnnotationView(annotation: nil, reuseIdentifier: nil)
        for reading in ["i55", "kʰa31"] {
            let point = DialectPoint(id: "id", name: "例", longitude: 113, latitude: 23,
                                     color: "#008080", reading: reading)
            view.configure(point, fontSize: 16) {}
            XCTAssertNil(view.readingView)
            let elements = try XCTUnwrap(view.accessibilityElements as? [UIAccessibilityElement])
            XCTAssertEqual(elements.compactMap(\.accessibilityIdentifier), ["map-reading-id", "map-name-id"])
            let frame = try XCTUnwrap(elements.first).accessibilityFrameInContainerSpace
            _ = view.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
            let text = try XCTUnwrap(view.readingView)
            XCTAssertTrue(text.isSelectable)
            XCTAssertEqual(text.text, reading)
            XCTAssertFalse(view.subviews.contains { $0 is UIButton })
            view.prepareForReuse()
        }
    }
}
