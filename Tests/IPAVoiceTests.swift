import XCTest
import AVFoundation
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
        let word = try await render(IPARequest("tʰai⁴⁴iaŋ⁰"))
        let syllables = try await render(IPARequest("tʰai44 iaŋ0"))
        XCTAssertEqual(word, syllables)
    }
}

extension IPAVoiceTests {
    func testTappedAlternativeAndNotes() {
        let request = IPARequest("pa1 / ta2\nma3")
        XCTAssertEqual(request.at(6, in: "pa˥ / ta˩\nma˧").ipa, "ta2")
        XCTAssertEqual(request.at(11, in: "pa˥ / ta˩\nma˧").ipa, "ma3")
        var schemes = IPARequest("a/b/c/d/tuŋ/toŋ")
        schemes.table = "廣韻"
        XCTAssertEqual(schemes.at(9, in: "tuŋ(高本漢) toŋ").preferred, "toŋ")
    }
}
