import XCTest
@testable import MCPDictIOS

final class RimePlaybackTests: XCTestCase {
    private func dong(_ book: String) throws -> String {
        let index = try RimeIndex(book: book)
        let location = try XCTUnwrap(index.readings("東").first)
        return try XCTUnwrap(index[location].commonReading)
    }

    func testMultipleReconstructionsAndSharedGuangyunSource() throws {
        let raw = try dong("廣韻")
        var formats = ReadingFormatPreferences()
        formats.values["mc_display"] = ["1", "109", "110", "200", "400"]
        for book in ["廣韻", "平水韻"] {
            let lines = RimeReadings.lines(raw, book: book, preferences: formats, style: "hanzi",
                                           pitch: "number", playback: true)
            XCTAssertEqual(lines.compactMap { $0.request?.preferred }, ["tuŋ", "t̙uŋ"])
            XCTAssertEqual(Set(lines.map(\.id)).count, 2)
            for line in lines {
                let request = try XCTUnwrap(line.request)
                XCTAssertEqual(request.ipa, raw)
                XCTAssertEqual(request.table, "廣韻")
                XCTAssertEqual(request.oncePerReading, true)
                XCTAssertEqual(line.parts.compactMap(\.spokenForm), [request.preferred])
                XCTAssertTrue(line.parts.contains { $0.tone == "平" })
            }
            let muted = RimeReadings.lines(raw, book: book, preferences: formats, style: "hanzi",
                                           pitch: "number", playback: false)
            XCTAssertEqual(muted.count, 1)
            XCTAssertNil(muted.first?.request)
            XCTAssertEqual(muted.first?.parts, RimeReadings.parts(raw, book: book, preferences: formats,
                                                                 style: "hanzi", pitch: "number"))
        }
    }

    func testEqualFormsKeepSeparateButtonsForEachAuthor() throws {
        let raw = try dong("廣韻")
        var formats = ReadingFormatPreferences()
        formats.values["mc_display"] = ["100", "101", "109"]
        let lines = RimeReadings.lines(raw, book: "廣韻", preferences: formats, style: "hidden",
                                       pitch: "hidden", playback: true)
        XCTAssertEqual(lines.compactMap { $0.request?.preferred }, ["tuŋ", "tuŋ", "tuŋ"])
        XCTAssertEqual(Set(lines.map(\.id)).count, 3)
        let labels = lines.map { $0.parts.map(\.base).joined() }
        XCTAssertEqual(Set(labels).count, 3)
        XCTAssertTrue(lines.allSatisfy { $0.request?.oncePerReading == true })
        XCTAssertFalse(IPARequest(raw).oncePerReading)
    }

    func testRomanizationPlaysOneFormAndMetadataHasNoVoice() throws {
        let raw = try dong("平水韻")
        var formats = ReadingFormatPreferences()
        formats.values["mc_display"] = ["0"]
        let roman = RimeReadings.lines(raw, book: "平水韻", preferences: formats, style: "hidden",
                                       pitch: "hidden", playback: true)
        XCTAssertEqual(roman.compactMap { $0.request?.preferred }, ["tuŋ"])
        XCTAssertEqual(roman.first?.parts.last?.base, "toung")
        formats.values["mc_display"] = ["200", "400"]
        XCTAssertTrue(RimeReadings.lines(raw, book: "廣韻", preferences: formats, style: "hidden",
                                         pitch: "hidden", playback: true).isEmpty)
    }

    func testOtherBooksKeepOriginalIPAAndToneNumbers() throws {
        var formats = ReadingFormatPreferences()
        formats.values["zyyy_display"] = ["2", "4"]
        func lines(_ raw: String, _ book: String) -> [RimeReadings.Line] {
            RimeReadings.lines(raw, book: book, preferences: formats, style: "hanzi", pitch: "number", playback: true)
        }
        let zy = lines(try dong("中原音韻"), "中原音韻")
        XCTAssertEqual(zy.compactMap { $0.request?.preferred }, ["twoŋ1", "tuŋ1"])
        let cantonese = try XCTUnwrap(lines("tʰin1\ttin1", "分韻撮要").first)
        XCTAssertEqual(cantonese.request?.ipa, "tʰin1")
        XCTAssertFalse(try XCTUnwrap(cantonese.request).tones.isEmpty)
        XCTAssertEqual(cantonese.parts.last?.base, "  tin1")
        let zheng = try RimeIndex(book: "鄭張尚芳")
        let ai = try XCTUnwrap(zheng.readings("愛").first)
        let primary = try XCTUnwrap(RimeReadings.captionRequest(zheng[ai].caption, book: zheng.book))
        XCTAssertEqual(primary.ipa, "qɯːds")
        XCTAssertNil(RimeReadings.captionRequest("德紅切", book: "廣韻"))
        let ancient = try XCTUnwrap(lines("ɢluds", "鄭張尚芳").first?.request)
        XCTAssertEqual(ancient.table, "鄭張上古")
        XCTAssertEqual(ancient.ipa, "ɢluds")
        XCTAssertTrue(lines("", "中原音韻").isEmpty)
        XCTAssertTrue(lines("德紅切", "集韻").isEmpty)
    }

    @MainActor func testBundledReconstructionProducesAudio() async throws {
        let raw = try dong("廣韻")
        let rows = RimeReadings.lines(raw, book: "廣韻", preferences: .init(), style: "hanzi",
                                      pitch: "hidden", playback: true)
        let request = try XCTUnwrap(rows.first?.request)
        let voice = IPAVoice.shared
        defer { voice.stop() }
        let audio: Data? = await withCheckedContinuation { continuation in
            voice.synthesize(request) { continuation.resume(returning: $0) }
        }
        let data = try XCTUnwrap(audio, voice.diagnostic)
        XCTAssertTrue(data.dropFirst(44).contains { $0 != 0 })
    }
}
