import Foundation

/// The preference does not change the turn mode or the persisted source-page number.
///
/// 界面上已经是「双页阅读」开关（`ComicReaderSettings.isSpreadEnabled`），取值保持兼容：
/// `single` = 关，`auto` = 开；`dual` 是旧版「尽量并排」的取值，仍可解码，只是门槛更宽松。
enum ComicSpreadMode: String, CaseIterable, Identifiable {
    case single, auto, dual
    var id: String { rawValue }

    /// 横屏窗口按宽度门槛决定是否并页；设备形态不再是门槛，iPhone 横屏同样可用。
    /// 竖屏无论多宽都单页：并排两页后每页太窄，反而比单页小。
    func usesSpreads(viewport: CGSize) -> Bool {
        guard self != .single, viewport.width > viewport.height else { return false }
        return viewport.width >= (self == .auto ? 760 : 640)
    }
}

/// Maps source order to screens. A wide or explicitly solo page breaks the current pair.
struct ComicSpreadIndex {
    let groups: [Range<Int>]
    let screensBySource: [Int]

    init<Chapter: Equatable>(chapters: [Chapter], solo: (Int) -> Bool, enabled: Bool) {
        var groups: [Range<Int>] = []
        var screens: [Int] = []
        var index = 0
        while index < chapters.count {
            let next = index + 1
            let paired = enabled && next < chapters.count && chapters[index] == chapters[next]
                && !solo(index) && !solo(next)
            let end = paired ? next + 1 : next
            screens += Array(repeating: groups.count, count: end - index)
            groups.append(index..<end)
            index = end
        }
        self.groups = groups
        screensBySource = screens
    }
}

/// Viewport and source sizes are kept separate so the same geometry serves display and enhancement.
enum ComicReadingGeometry {
    static func aspectFit(_ source: CGSize, in viewport: CGSize) -> CGSize? {
        guard source.width.isFinite, source.height.isFinite, source.width > 0, source.height > 0,
              viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else { return nil }
        let ratio = source.width / source.height
        guard ratio.isFinite, ratio > 0 else { return nil }
        let width = min(viewport.width, viewport.height * ratio)
        return CGSize(width: width, height: width / ratio)
    }

    static func decodeDimension(viewport: CGSize, scale: CGFloat, source: CGSize?) -> CGFloat? {
        guard viewport.width > 0, viewport.height > 0, scale > 0 else { return nil }
        let fitted = source.flatMap { aspectFit($0, in: viewport) } ?? viewport
        let width = fitted.width * scale, height = fitted.height * scale
        guard width.isFinite, height.isFinite else { return nil }
        // The image decoder interprets its input as a width for long strips.
        let strip = source.map { $0.height / $0.width > 2.5 } ?? false
        let limit: CGFloat = strip ? 4096 / max(1, height / width) : 4096
        let requested = strip ? width : max(width, height)
        return max(1, min(ceil(requested / 64) * 64, floor(limit)))
    }
}
