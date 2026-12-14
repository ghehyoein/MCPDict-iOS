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
            let bytes = try XCTUnwrap(data)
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
    }
}
