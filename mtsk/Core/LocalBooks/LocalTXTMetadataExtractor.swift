import Foundation

struct LocalTXTExtractedMetadata: Equatable, Sendable {
    let title: String
    let author: String
    let introduction: String?
}

enum LocalTXTMetadataExtractor {
    private static let maximumHeaderCharacters = 6_000
    private static let maximumHeaderLines = 60
    private static let maximumIntroCharacters = 1_200
    private static let minimumIntroCharacters = 6

    private static let knownTagWords: [String] = [
        "完结", "全本", "精校", "校对", "无删减", "TXT", "全集", "未删节", "番外",
        "连载", "VIP", "精排", "完整版", "出版", "合集", "长篇", "短篇", "耽美",
        "言情", "玄幻", "仙侠", "科幻", "都市", "悬疑", "武侠", "历史", "轻小说",
        "同人", "现代", "古代"
    ]

    private static let filenameAuthorRegex = try? NSRegularExpression(
        pattern: #"^(.+?)[ \t　_\-—]*(?:作者|著)[ \t　:：]*([^\s()（）\[\]【】《》]{1,24})$"#,
        options: [.caseInsensitive]
    )
    private static let leadingBracketRegex = try? NSRegularExpression(
        pattern: #"^[【\[]([^】\]]{1,20})[】\]][ \t　]*(.+)$"#
    )
    private static let bracketNoiseRegex = try? NSRegularExpression(
        pattern: #"[（(\[【][^）)\]\】]{0,20}(?:完结|全本|精校|校对|无删减|未删节|完整版|全集|TXT|番外|精排|连载|出版|合集)[^）)\]\】]{0,20}[）)\]】]"#,
        options: [.caseInsensitive]
    )
    private static let trailingNoiseRegex = try? NSRegularExpression(
        pattern: #"(?:[ \t　_\-—]+(?:已完结|完结|全本|精校版?|校对版?|无删减版?|完整版|全集|TXT下载|TXT|番外全))+$"#,
        options: [.caseInsensitive]
    )
    private static let guillemetTitleRegex = try? NSRegularExpression(
        pattern: #"^《([^《》]{1,60})》(.*)$"#
    )
    private static let pureStatusSuffixRegex = try? NSRegularExpression(
        pattern: #"^(?:[ \t　_\-—·]*(?:已完结|完结|全本|精校版?|校对版?|无删减版?|未删节版?|完整版|全集|TXT下载|TXT|番外全|番外|精排|合集))*$"#,
        options: [.caseInsensitive]
    )
    private static let textAuthorRegex = try? NSRegularExpression(
        pattern: #"^[ \t　]*(?:作者|著|文[ \t　]*/|Author|By)[ \t　:：/]+(.{1,60})$"#,
        options: [.caseInsensitive]
    )
    private static let authorTrailingCutoffRegex = try? NSRegularExpression(
        pattern: #"(?:[ \t　]*(?:状态|字数|分类|类型|来源|更新时间)[ \t　]*[:：]|[|｜]).*$"#
    )
    private static let introMarkerRegex = try? NSRegularExpression(
        pattern: #"^[ \t　]*(?:内容简介|作品简介|本书简介|书籍简介|内容大纲|内容介绍|文案|简介|Synopsis|Description)[ \t　:：]*(.*)$"#,
        options: [.caseInsensitive]
    )
    private static let introStopRegex = try? NSRegularExpression(
        pattern: #"^[ \t　]*(?:目录|正文|标签[:：]|分类[:：]|来源[:：]|声明[:：]|版权[:：]|本书由|更多电子书|={3,}|-{3,})"#,
        options: [.caseInsensitive]
    )
    private static let defaultHeadingRegex = try? NSRegularExpression(
        pattern: LocalTXTChapterRuleSet.defaultRule.pattern,
        options: [.caseInsensitive]
    )

    static func extract(
        filenameTitle: String,
        sampleText: String,
        firstChapterUTF16Offset: Int? = nil
    ) -> LocalTXTExtractedMetadata {
        let filenameResult = parseFilename(filenameTitle)
        let headerResult = parseHeader(sampleText: sampleText, firstChapterUTF16Offset: firstChapterUTF16Offset)
        return LocalTXTExtractedMetadata(
            title: filenameResult.title,
            author: headerResult.author ?? filenameResult.author ?? "",
            introduction: headerResult.introduction
        )
    }

    private static func parseFilename(_ rawTitle: String) -> (title: String, author: String?) {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (trimmed, nil) }

        var working = trimmed
        var extractedAuthor: String?

        if let match = firstMatch(filenameAuthorRegex, in: working), match.numberOfRanges >= 3 {
            let candidateTitle = substring(of: working, range: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidateAuthor = substring(of: working, range: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidateTitle.isEmpty, !candidateAuthor.isEmpty {
                working = candidateTitle
                extractedAuthor = candidateAuthor
            }
        } else if let match = firstMatch(leadingBracketRegex, in: working), match.numberOfRanges >= 3 {
            let bracketText = substring(of: working, range: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let remainder = substring(of: working, range: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !bracketText.isEmpty, !remainder.isEmpty, !isTagWord(bracketText) {
                working = remainder
                extractedAuthor = bracketText
            }
        }

        if let regex = bracketNoiseRegex {
            working = regex.stringByReplacingMatches(
                in: working,
                options: [],
                range: NSRange(working.startIndex..., in: working),
                withTemplate: ""
            )
        }
        if let regex = trailingNoiseRegex {
            working = regex.stringByReplacingMatches(
                in: working,
                options: [],
                range: NSRange(working.startIndex..., in: working),
                withTemplate: ""
            )
        }

        working = working.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "_-—·　")))
        if let match = firstMatch(guillemetTitleRegex, in: working), match.numberOfRanges >= 3 {
            let inner = substring(of: working, range: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = substring(of: working, range: match.range(at: 2))
            if !inner.isEmpty, firstMatch(pureStatusSuffixRegex, in: suffix) != nil {
                working = inner
            }
        }

        return (working.isEmpty ? trimmed : working, extractedAuthor)
    }

    private static func parseHeader(
        sampleText: String,
        firstChapterUTF16Offset: Int?
    ) -> (author: String?, introduction: String?) {
        guard !sampleText.isEmpty else { return (nil, nil) }

        if let offset = firstChapterUTF16Offset, offset == 0 {
            return (nil, nil)
        }
        let nsText = sampleText as NSString
        var headerLimit = min(nsText.length, maximumHeaderCharacters)
        if let offset = firstChapterUTF16Offset, offset > 0 {
            headerLimit = min(headerLimit, offset)
        }
        let usesDefaultHeadingStop = firstChapterUTF16Offset == nil
        let header = nsText.substring(with: NSRange(location: 0, length: headerLimit))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var nonEmptyLines: [String] = []
        nonEmptyLines.reserveCapacity(min(maximumHeaderLines, 32))
        for raw in header.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = LocalTXTChapterRuleDetector.normalizeHeadingCandidateLine(String(raw))
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "　")))
            guard !line.isEmpty else { continue }
            nonEmptyLines.append(line)
            if nonEmptyLines.count >= maximumHeaderLines { break }
        }

        var author: String?
        var introParagraphs: [String] = []
        var introLength = 0
        var inIntro = false

        for line in nonEmptyLines {
            if usesDefaultHeadingStop, isDefaultHeading(line) {
                break
            }
            if inIntro {
                if firstMatch(introStopRegex, in: line) != nil || firstMatch(textAuthorRegex, in: line) != nil {
                    inIntro = false
                    if author == nil {
                        author = extractAuthor(from: line)
                    }
                    continue
                }
                let remaining = maximumIntroCharacters - introLength
                guard remaining > 0 else { break }
                let clipped = line.count > remaining ? String(line.prefix(remaining)) : line
                introParagraphs.append(clipped)
                introLength += clipped.count
                continue
            }

            if author == nil, let extracted = extractAuthor(from: line) {
                author = extracted
                continue
            }

            if introParagraphs.isEmpty, let match = firstMatch(introMarkerRegex, in: line), match.numberOfRanges >= 2 {
                inIntro = true
                let inline = substring(of: line, range: match.range(at: 1))
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：　")))
                if !inline.isEmpty {
                    let clipped = inline.count > maximumIntroCharacters ? String(inline.prefix(maximumIntroCharacters)) : inline
                    introParagraphs.append(clipped)
                    introLength += clipped.count
                }
            }
        }

        let joinedIntro = introParagraphs.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let introduction = joinedIntro.count >= minimumIntroCharacters ? joinedIntro : nil
        return (author, introduction)
    }

    private static func extractAuthor(from line: String) -> String? {
        guard let match = firstMatch(textAuthorRegex, in: line), match.numberOfRanges >= 2 else { return nil }
        var candidate = substring(of: line, range: match.range(at: 1))
        if let cutoff = authorTrailingCutoffRegex {
            candidate = cutoff.stringByReplacingMatches(
                in: candidate,
                options: [],
                range: NSRange(candidate.startIndex..., in: candidate),
                withTemplate: ""
            )
        }
        candidate = candidate.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:　")))
        guard (1...30).contains(candidate.count), !candidate.contains("。") else { return nil }
        return candidate
    }

    private static func isTagWord(_ text: String) -> Bool {
        let upper = text.uppercased()
        return knownTagWords.contains { upper.contains($0.uppercased()) }
    }

    private static func isDefaultHeading(_ line: String) -> Bool {
        guard line.utf16.count <= 120, let regex = defaultHeadingRegex else { return false }
        let range = NSRange(line.startIndex..., in: line)
        return (regex.firstMatch(in: line, options: [], range: range)?.range.length ?? 0) > 0
    }

    private static func firstMatch(_ regex: NSRegularExpression?, in text: String) -> NSTextCheckingResult? {
        guard let regex else { return nil }
        return regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    }

    private static func substring(of text: String, range: NSRange) -> String {
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return "" }
        return String(text[swiftRange])
    }
}
