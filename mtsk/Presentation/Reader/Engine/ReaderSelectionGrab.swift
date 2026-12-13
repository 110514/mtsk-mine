//
//  ReaderSelectionGrab.swift
//  mtsk
//
//  正文长按取词的纯计算层：静止长按取整段，按住后拖动按词吸附。
//
//  只放「给定文本 + 字符偏移，算出选区」的逻辑，不碰 UIKit 视图与手势；
//  分页容器与滚动容器共用同一份实现，避免两套长按逻辑再次分叉。
//

import Foundation
import NaturalLanguage

/// 长按取词的手势状态机：负责「静止长按选整段、越过阈值后按词吸附」的判定与锁存。
///
/// 之所以单独成类型：这个状态**不能用选区数据推断**。段落只有两个词时，
/// 拖到词尾的选区恰好等于整段，若拿「选区 == 整段」当「还没开始拖动」的判据，
/// 拖回锚点附近就会卡死在整段。这里改用一次性的 `hasStartedDragging` 锁存。
struct ReaderSelectionDragState {
    /// 手指位移超过该距离才认为「开始拖动」，避免长按期间的手抖把整段打散成一个词。
    static let dragThreshold: CGFloat = 6

    /// 长按按下的词（锚点词）。
    let anchorWord: NSRange
    private(set) var hasStartedDragging = false

    init(anchorWord: NSRange) {
        self.anchorWord = anchorWord
    }

    /// 处理一次 `.changed`，返回需要更新的选区；返回 `nil` 表示仍在防抖窗口内，选区不变。
    ///
    /// 一旦本方法曾经返回过非 `nil` 的选区，后续调用不再应用位移阈值。
    mutating func update(hitIndex: Int?, translation: CGSize, text: NSString) -> NSRange? {
        if !hasStartedDragging {
            guard hypot(translation.width, translation.height) > Self.dragThreshold else { return nil }
            hasStartedDragging = true
        }
        return ReaderSelectionGrab.dragRange(wordRange: anchorWord, hitIndex: hitIndex, text: text)
    }
}

/// 长按进入拖动后的选区计算。
enum ReaderSelectionGrab {
    /// 手指位移超过该距离才认为「开始拖动」，避免长按期间的手抖把整段打散成一个词。
    static let dragThreshold: CGFloat = ReaderSelectionDragState.dragThreshold

    /// 命中的字符所在的词。
    ///
    /// 交给系统分词器（与当前系统语言一致，中文、日文、英文都能切）；
    /// 分词器没有覆盖时退回「连续的非空白非标点字符算一个词」。
    /// 命中的若是空白或标点，返回邻近的可见词，保证任何时候都有选区。
    static func wordRange(at index: Int, in text: NSString) -> NSRange {
        let length = text.length
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        let clamped = min(max(index, 0), length - 1)

        if let token = tokenizerRange(at: clamped, in: text) ?? fallbackRange(at: clamped, in: text) {
            let trimmed = MTSKCoreTextUtil.shared.trimmedSelectionRange(token, in: text as String)
            let resolved = trimmed.length > 0 ? trimmed : token
            return MTSKCoreTextUtil.shared.clampedSelectionRange(resolved, in: text)
        }
        return text.rangeOfComposedCharacterSequence(at: clamped)
    }

    /// 正文字符（非空白、非标点），用于判断词边界。
    static func isContentCharacter(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(UInt32(unit)) else { return false }
        if CharacterSet.whitespacesAndNewlines.contains(scalar) { return false }
        if CharacterSet.punctuationCharacters.contains(scalar) { return false }
        if CharacterSet.symbols.contains(scalar) { return false }
        return true
    }

    /// 长按进入拖动后的选区（单次计算）。
    ///
    /// - `base`: 长按按下的那个词（锚点词）
    /// - `hit`: 手指当前所在的字符偏移（`nearestCharacterIndex` 的结果）
    ///
    /// 手指在锚点词右侧：选区 = 锚点词起点 → 当前词终点；在左侧反向。边界永远落在词上。
    static func dragRange(wordRange base: NSRange, hitIndex: Int, text: NSString) -> NSRange {
        let length = text.length
        guard length > 0, base.length > 0 else { return MTSKCoreTextUtil.shared.clampedSelectionRange(base, in: text) }

        let baseStart = min(base.location, length - 1)
        let baseEnd = min(NSMaxRange(base), length)
        let hitWord = wordRange(at: hitIndex, in: text)
        let hitStart = hitWord.location
        let hitEnd = min(NSMaxRange(hitWord), length)

        // 手指已在锚点词结束处或其右侧：向右扩展。
        if hitStart >= baseEnd {
            return MTSKCoreTextUtil.shared.clampedSelectionRange(
                NSRange(location: baseStart, length: max(1, hitEnd - baseStart)), in: text)
        }
        // 手指越过锚点词起点向左：向左扩展。
        if hitStart < baseStart {
            return MTSKCoreTextUtil.shared.clampedSelectionRange(
                NSRange(location: hitStart, length: max(1, baseEnd - hitStart)), in: text)
        }
        // 仍在锚点词内部：保持锚点词，避免选区在一个词里来回抖。
        return MTSKCoreTextUtil.shared.clampedSelectionRange(base, in: text)
    }

    /// 手势 `.changed` 的便捷入口：命中失败时退回锚点词。
    static func dragRange(wordRange base: NSRange, hitIndex: Int?, text: NSString) -> NSRange {
        guard let hitIndex else { return MTSKCoreTextUtil.shared.clampedSelectionRange(base, in: text) }
        return dragRange(wordRange: base, hitIndex: hitIndex, text: text)
    }

    /// 把 range 夹在文本范围内，并保证至少 1 个字符（空文本返回零长范围）。
    static func clamp(_ range: NSRange, in text: NSString) -> NSRange {
        let length = text.length
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        let location = min(max(range.location, 0), length - 1)
        let upper = max(location + 1, min(NSMaxRange(range), length))
        return NSRange(location: location, length: upper - location)
    }

    // MARK: - 分词

    /// 系统分词器给出的词范围；分词器拒绝该位置（空白、标点、缩进）时返回 `nil`，交给兜底切分。
    private static func tokenizerRange(at index: Int, in text: NSString) -> NSRange? {
        guard isContentCharacter(text.character(at: index)) else { return nil }
        let string = text as String
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = string
        let glyph = text.rangeOfComposedCharacterSequence(at: index)
        let token = tokenizer.tokenRange(at: String.Index(utf16Offset: glyph.location, in: string))
        let range = NSRange(token, in: string)
        return NSLocationInRange(index, range) ? range : nil
    }

    private static func fallbackRange(at index: Int, in text: NSString) -> NSRange? {
        let length = text.length
        var probe = index
        if !isContentCharacter(text.character(at: probe)) {
            while probe >= 0, !isContentCharacter(text.character(at: probe)) { probe -= 1 }
            if probe < 0 {
                probe = index
                while probe < length, !isContentCharacter(text.character(at: probe)) { probe += 1 }
            }
        }
        guard probe >= 0, probe < length else { return nil }
        if probe != index, let token = tokenizerRange(at: probe, in: text) {
            return token
        }

        var start = probe
        var end = probe
        while start > 0, isContentCharacter(text.character(at: start - 1)) { start -= 1 }
        while end + 1 < length, isContentCharacter(text.character(at: end + 1)) { end += 1 }
        return NSRange(location: start, length: end - start + 1)
    }
}
