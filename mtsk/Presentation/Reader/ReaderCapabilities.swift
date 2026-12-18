import Foundation

/// 阅读器能力配置：决定在线/本地阅读器显示哪些入口。
///
/// 阅读器外壳只读取这里的能力，不在各个面板里散落 `if isLocalBook`。
/// 第一版先接入书签、笔记和目录相关能力；网络书源、缓存等能力留给后续外壳迁移使用。
struct ReaderCapabilities: Equatable, Sendable {
    var showsCatalogSearch: Bool
    var showsBookmarks: Bool
    var showsAnnotations: Bool
    var showsCatalogRefresh: Bool
    var showsSourceSwitch: Bool
    var showsChapterCache: Bool
    var showsReadAloud: Bool
    var showsOriginalLayout: Bool

    static let online = ReaderCapabilities(
        showsCatalogSearch: true,
        showsBookmarks: true,
        showsAnnotations: true,
        showsCatalogRefresh: true,
        showsSourceSwitch: true,
        showsChapterCache: true,
        showsReadAloud: true,
        showsOriginalLayout: false
    )

    static func local(format: LocalBook.Format, usesOriginalEPUB: Bool) -> ReaderCapabilities {
        let readableText = format != .pdf && !usesOriginalEPUB
        return ReaderCapabilities(
            showsCatalogSearch: true,
            showsBookmarks: readableText,
            showsAnnotations: readableText,
            showsCatalogRefresh: false,
            showsSourceSwitch: false,
            showsChapterCache: false,
            showsReadAloud: readableText,
            showsOriginalLayout: format == .epub
        )
    }
}
