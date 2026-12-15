import XCTest
@testable import mtsk

/// `ReaderDialogueHighlighter`: 中文单引号与半角单/双引号加入配对，
/// 原有 `“”`、`「」`、`『』` 的配对结果与范围坐标必须保持不变。
final class ReaderDialogueHighlighterTests: XCTestCase {
    private func texts(_ text: String, includesQuotationMarks: Bool = false) -> [[String]] {
        let source = text as NSString
        return ReaderDialogueHighlighter
            .dialogues(in: text, includesQuotationMarks: includesQuotationMarks)
            .map { $0.compactMap { range in
                NSIntersectionRange(range, NSRange(location: 0, length: source.length)) == range
                    ? source.substring(with: range)
                    : nil
            } }
    }

    // MARK: - 原有双引号回归

    func testExistingDoubleQuotesStillPair() {
        XCTAssertEqual(texts("她说：“山间有风。”"), [["山间有风。"]])
        XCTAssertEqual(texts("「月亮出来了。」"), [["月亮出来了。"]])
        XCTAssertEqual(texts("『夜行』"), [["夜行"]])
    }

    func testNestedQuotesCollapseToOuterDialogue() {
        XCTAssertEqual(texts("他说：“她喊「快走」。”"), [["她喊", "快走", "。"]])
    }

    func testEmptyPairIsIgnored() {
        XCTAssertEqual(texts("“”“”"), [])
    }

    // MARK: - 中文单引号

    func testCurlySingleQuotesPair() {
        XCTAssertEqual(texts("他说：‘走吧。’"), [["走吧。"]])
    }

    func testCurlySingleNestedInsideDoubleIsStripped() {
        XCTAssertEqual(texts("她说：“我听见‘风声’了。”"), [["我听见", "风声", "了。"]])
    }

    func testLoneApostropheIsNotADialogue() {
        XCTAssertEqual(texts("It’s fine"), [])
        XCTAssertEqual(texts("代号‘Z 的单引号"), [])
    }

    // MARK: - 半角引号

    func testStraightDoubleQuotesPair() {
        XCTAssertEqual(texts("He said \"go now\""), [["go now"]])
    }

    func testStraightSingleQuotesPair() {
        XCTAssertEqual(texts("He said 'go now'"), [["go now"]])
    }

    func testMixedStraightQuoteKindsPairTogether() {
        XCTAssertEqual(texts("他喊 \"hello'"), [["hello"]])
    }

    func testStraightQuotesNestedInsideCurlyDouble() {
        XCTAssertEqual(texts("她说：“听 \"风声\" 就行。”"), [["听 ", "风声", " 就行。"]])
    }

    func testUnpairedStraightQuoteIsIgnored() {
        XCTAssertEqual(texts("Mark is 6\" tall"), [])
        XCTAssertEqual(texts("don't stop"), [])
    }

    // MARK: - 词内撇号

    /// PR #40 review：`I'm` 里的撇号曾与半角双引号同族配对，导致 `"I'm here."`
    /// 在 `I'm` 处提前收尾，只高亮 `I`。词内撇号必须当普通正文。
    func testApostropheInsideWordDoesNotCloseStraightDoubleQuote() {
        XCTAssertEqual(texts("He said \"I'm here.\""), [["I'm here."]])
    }

    func testApostropheInsideWordKeptInSingleQuotedDialogue() {
        XCTAssertEqual(texts("He said 'don't stop'"), [["don't stop"]])
    }

    func testCurlyApostropheInsideWordIsPreserved() {
        XCTAssertEqual(texts("她说：“It’s fine.”"), [["It’s fine."]])
    }

    func testApostropheInsideWordDoesNotSplitHighlight() {
        // 分段时撇号不是断点，整句中段不会被切成两截。
        XCTAssertEqual(texts("don't stop and don't go"), [])
        XCTAssertEqual(texts("\"don't stop\""), [["don't stop"]])
    }

    func testApostropheAtWordEdgeStillActsAsQuote() {
        // 只有「前后都是字母」才算词内撇号；引号紧贴词边时仍正常闭合。
        XCTAssertEqual(texts("'ask'"), [["ask"]])
        XCTAssertEqual(texts("她说'走'"), [["走"]])
    }

    func testContractionsAreNotDialogueBoundaries() {
        XCTAssertEqual(texts("John's friend won't go."), [])
        XCTAssertEqual(texts("John’s friend won’t go."), [])
        XCTAssertEqual(texts("他说 'go now'，John's ready."), [["go now"]])
    }

    // MARK: - includesQuotationMarks

    func testQuotationMarksIncludedForCurlySingle() {
        XCTAssertEqual(texts("‘走吧。’", includesQuotationMarks: true), [["‘", "走吧。", "’"]])
    }

    func testQuotationMarksIncludedForStraightQuotes() {
        XCTAssertEqual(texts("\"go\"", includesQuotationMarks: true), [["\"", "go", "\""]])
    }

    /// 半角引号不扩两格，否则会把前一格的空格当引号着色。
    func testIncludedQuotesNeverWidenBeyondThePair() {
        let text = "He said \"go\""
        let ranges = ReaderDialogueHighlighter.dialogues(in: text, includesQuotationMarks: true).flatMap { $0 }
        let source = text as NSString
        XCTAssertEqual(ranges.map { source.substring(with: $0) }, ["\"", "go", "\""])
    }

    // MARK: - 坐标与混合文本

    func testRangesUseUTF16Coordinates() {
        let text = "😀说：“好”"
        let ranges = ReaderDialogueHighlighter.ranges(in: text)
        let source = text as NSString
        XCTAssertEqual(ranges.map { source.substring(with: $0) }, ["好"])
    }

    func testMixedDialogueKindsInOneParagraph() {
        XCTAssertEqual(
            texts("“一。”然后 ‘二。’ 再 \"three\""),
            [["一。"], ["二。"], ["three"]]
        )
    }

    func testUnclosedQuotesProduceNothing() {
        XCTAssertEqual(texts("“没有收尾的对话"), [])
        XCTAssertEqual(texts("'unterminated"), [])
    }

    // MARK: - 与渲染器口径一致

    func testTextWithoutQuotesProducesNoDialogues() {
        XCTAssertTrue(ReaderDialogueHighlighter.dialogues(in: "平平无奇的正文。").isEmpty)
    }
}
