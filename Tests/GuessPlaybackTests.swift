import XCTest
@testable import MCPDictIOS

final class GuessPlaybackTests: XCTestCase {
    func testDialectHintKeepsOriginalToneWhenAnswerIsRevealed() throws {
        var answer: TablePackage? = ToneDisplay.previewTable
        let row = Reading(id: 1, characters: "身", language: ToneDisplay.previewTable.name,
                          pronunciation: "ɕiŋ1", note: "")
        let clue = try XCTUnwrap(GuessReadingHint.make([row], kind: .language, table: answer).first)
        answer = nil
        let line = try XCTUnwrap(clue.lines(preferences: .init(), style: "hanzi",
                                            pitch: "number", playback: true).first)
        XCTAssertEqual(clue.characters, "身")
        XCTAssertEqual(line.parts.map { $0.base + $0.pitch + $0.tone }.joined(), "ɕiŋ53陰平")
        XCTAssertEqual(line.request, IPARequest("ɕiŋ1", table: ToneDisplay.previewTable))
        XCTAssertEqual(line.request, clue.voice)
        XCTAssertFalse(clue.raw.contains(ToneDisplay.previewTable.name))
    }

    func testSeparateCluesHideCharacterAndKeepIndependentPlayback() {
        let row = Reading(id: 2, characters: "聚", language: "南部新派",
                          pronunciation: "tɕyu5/tɕy5\tzy4", note: "聚")
        let clues = GuessReadingHint.make([row], kind: .character, table: nil)
        XCTAssertEqual(clues.map { $0.voice.ipa }, ["tɕyu5", "tɕy5", "zy4"])
        XCTAssertTrue(clues.allSatisfy { $0.characters == nil })
        for clue in clues {
            let muted = clue.lines(preferences: .init(), style: "hanzi", pitch: "curve", playback: false)
            XCTAssertEqual(muted.flatMap(\.parts).map(\.base), [clue.raw])
            XCTAssertTrue(muted.compactMap(\.request).isEmpty)
        }
    }

    func testEachSelectedReconstructionGetsItsOwnButton() throws {
        let table = try XCTUnwrap(RimeReadings.table(for: "中原音韻"))
        let row = Reading(id: 3, characters: "東", language: table.name,
                          pronunciation: "a1/b1/c1/d1/e1", note: "")
        let clues = GuessReadingHint.make([row], kind: .character, table: table)
        XCTAssertEqual(clues.count, 1)
        let clue = try XCTUnwrap(clues.first)
        var preferences = ReadingFormatPreferences()
        preferences.values["zyyy_display"] = ["1", "4"]
        let lines = clue.lines(preferences: preferences, style: "hidden", pitch: "hidden", playback: true)
        XCTAssertEqual(lines.compactMap { $0.request?.preferred }, ["b1", "e1"])
        XCTAssertEqual(lines.compactMap { $0.request?.ipa }, [row.pronunciation, row.pronunciation])
    }
}
