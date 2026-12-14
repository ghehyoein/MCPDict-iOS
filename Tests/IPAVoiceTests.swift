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
    @MainActor func testMapSpeakerIsSeparateAndRemovedOnReuse() throws {
        var point = DialectPoint(id: "id", name: "例", longitude: 113, latitude: 23,
                                 color: "#008080", reading: "i55", voice: IPARequest("i55"))
        let view = LabelAnnotationView(annotation: nil, reuseIdentifier: nil)
        view.configure(point, fontSize: 16) {}
        XCTAssertNil(view.readingView)
        XCTAssertFalse(view.subviews.contains { $0 is UIButton })
        let speaker = try XCTUnwrap(view.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
            .first { $0.accessibilityIdentifier == "map-ipa-id" })
        let frame = speaker.accessibilityFrameInContainerSpace
        let hit = view.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
        XCTAssertTrue(hit is UIButton)
        XCTAssertNil(view.readingView)
        XCTAssertTrue(view.readingText.isSelectable)
        XCTAssertFalse(view.readingText.frame.intersects(frame))
        view.prepareForReuse()
        point.voice = nil
        view.configure(point, fontSize: 16) {}
        XCTAssertFalse(view.subviews.contains { $0 is UIButton })
        XCTAssertEqual(view.accessibilityElements?.count, 2)
    }
}
