import Foundation

enum LocalBookFilteredContentResolver {
    static func resolve(
        text: String,
        anchors: [String: Int],
        filter: ReaderContentFilter,
        allowsFilter: Bool,
        deduplicatingLeadingTitle: String? = nil
    ) -> ReaderContentFilter.FilteredTextResult {
        let baseResult: ReaderContentFilter.FilteredTextResult
        if allowsFilter, !text.isEmpty, filter.isActive {
            baseResult = filter.apply(to: text, mappingAnchors: anchors)
        } else {
            baseResult = ReaderContentFilter.FilteredTextResult(text: text, anchors: anchors)
        }
        if let title = deduplicatingLeadingTitle {
            let prefixLength = leadingTitlePrefixLength(in: baseResult.text, matching: title)
            if prefixLength > 0 {
                return baseResult.strippingPrefix(utf16Length: prefixLength)
            }
        }
        return baseResult
    }

    static func leadingTitlePrefixLength(in text: String, matching chapterTitle: String) -> Int {
        let normalizedTitle = normalizedTitleText(chapterTitle)
        guard !normalizedTitle.isEmpty, !text.isEmpty else { return 0 }

        let nsText = text as NSString
        let totalLength = nsText.length
        var index = 0

        // 跳过开头的空行或纯空白行，定位首个非空行。
        var lineStart = 0
        var lineEnd = 0
        var foundFirstLine = false
        while index < totalLength {
            let currentStart = index
            while index < totalLength {
                let unit = nsText.character(at: index)
                if unit == 0x000A || unit == 0x000D { break }
                index += 1
            }
            let currentEnd = index
            let lineText = nsText.substring(with: NSRange(location: currentStart, length: currentEnd - currentStart))
            if !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lineStart = currentStart
                lineEnd = currentEnd
                foundFirstLine = true
                break
            }
            index = advancePastLineBreak(in: nsText, from: currentEnd)
        }

        guard foundFirstLine else { return 0 }
        let firstLine = nsText.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
        if firstLine.utf16.contains(0xFFFC) || firstLine.range(of: "<img", options: .caseInsensitive) != nil {
            return 0
        }
        guard normalizedTitleText(firstLine) == normalizedTitle else {
            return 0
        }

        var bodyStart = advancePastLineBreak(in: nsText, from: lineEnd)
        while bodyStart < totalLength {
            let currentStart = bodyStart
            var cursor = bodyStart
            while cursor < totalLength {
                let unit = nsText.character(at: cursor)
                if unit == 0x000A || unit == 0x000D { break }
                cursor += 1
            }
            let lineText = nsText.substring(with: NSRange(location: currentStart, length: cursor - currentStart))
            if !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                break
            }
            bodyStart = advancePastLineBreak(in: nsText, from: cursor)
        }

        guard bodyStart > 0, bodyStart < totalLength else { return 0 }
        for offset in 0..<bodyStart where nsText.character(at: offset) == 0xFFFC {
            return 0
        }
        let remaining = nsText.substring(from: bodyStart)
        guard !remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
        return bodyStart
    }

    private static func normalizedTitleText(_ raw: String) -> String {
        raw.precomposedStringWithCompatibilityMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    private static func advancePastLineBreak(in nsText: NSString, from index: Int) -> Int {
        guard index < nsText.length else { return index }
        let unit = nsText.character(at: index)
        if unit == 0x000D {
            if index + 1 < nsText.length, nsText.character(at: index + 1) == 0x000A {
                return index + 2
            }
            return index + 1
        }
        if unit == 0x000A {
            return index + 1
        }
        return index
    }

    static func anchorOffset(
        forFragment fragment: String,
        in resolved: ReaderContentFilter.FilteredTextResult
    ) -> Int? {
        if let direct = resolved.anchors[fragment] {
            return direct
        }
        if let decoded = fragment.removingPercentEncoding,
           let mapped = resolved.anchors[decoded] {
            return mapped
        }
        return nil
    }

    static func shouldClearTargetPath(
        fragment: String,
        in resolved: ReaderContentFilter.FilteredTextResult,
        visiblePageOffset: Int,
        visiblePageUTF16Length: Int
    ) -> Bool {
        guard let anchor = anchorOffset(forFragment: fragment, in: resolved) else {
            return false
        }
        let span = max(1, visiblePageUTF16Length)
        return visiblePageOffset <= anchor && anchor < visiblePageOffset + span
    }
}
