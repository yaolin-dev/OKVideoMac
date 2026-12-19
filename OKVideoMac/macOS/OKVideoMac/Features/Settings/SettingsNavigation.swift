import Combine
import SwiftUI

enum SettingsDataTab: String, CaseIterable, Identifiable {
    case privacy, storage, backup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .privacy: return SettingsL10n.string("settings.organized.data.privacy", "History & Privacy")
        case .storage: return SettingsL10n.string("settings.organized.data.storage", "Storage")
        case .backup: return SettingsL10n.string("settings.organized.data.backup", "Backup & Restore")
        }
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, playback, details, configurations, liveSources, data, advanced, about
    // Preserve older navigation destinations without duplicating sidebar items.
    case search, cache, backup
    static let allCases: [Self] = [.general, .playback, .details, .configurations, .liveSources, .data, .advanced, .about]
    var id: String { rawValue }
    var canonical: Self {
        switch self {
        case .search: return .configurations
        case .cache, .backup: return .data
        default: return self
        }
    }
    var title: String {
        switch canonical {
        case .general: return SettingsL10n.string("settings.pane.general.title", "General")
        case .playback: return SettingsL10n.string("settings.organized.pane.playback", "Playback")
        case .details: return SettingsL10n.string("settings.organized.pane.details", "Movie Details")
        case .configurations: return SettingsL10n.string("settings.organized.pane.sources", "Providers & Search")
        case .liveSources: return SettingsL10n.string("settings.organized.pane.live", "Live TV & Guide")
        case .data: return SettingsL10n.string("settings.organized.pane.data", "Data & Privacy")
        case .advanced: return SettingsL10n.string("settings.organized.pane.compatibility", "Compatibility & Diagnostics")
        case .about: return SettingsL10n.string("settings.organized.pane.about", "About & Updates")
        default: return canonical.title
        }
    }
    var iconColor: Color {
        switch canonical {
        case .general: return .gray
        case .playback: return .blue
        case .details: return .orange
        case .configurations: return .indigo
        case .liveSources: return .pink
        case .data: return .green
        case .advanced: return .gray
        case .about: return .blue
        default: return .gray
        }
    }
    var systemImage: String {
        switch canonical {
        case .general: return "gearshape"
        case .playback: return "play.rectangle"
        case .details: return "film"
        case .configurations: return "square.stack"
        case .liveSources: return "dot.radiowaves.left.and.right"
        case .data: return "externaldrive"
        case .advanced: return "wrench.and.screwdriver"
        case .about: return "info.circle"
        default: return canonical.systemImage
        }
    }
}

enum SettingsGroup: String, CaseIterable, Identifiable {
    case preferences, sources, application
    var id: String { rawValue }
    var title: String {
        switch self {
        case .preferences: return SettingsL10n.string("settings.organized.group.preferences", "Preferences")
        case .sources: return SettingsL10n.string("settings.organized.group.sources", "Content Sources")
        case .application: return SettingsL10n.string("settings.organized.group.application", "Application")
        }
    }
    var panes: [SettingsPane] {
        switch self {
        case .preferences: return [.general, .playback, .details]
        case .sources: return [.configurations, .liveSources]
        case .application: return [.data, .advanced, .about]
        }
    }
}

enum SettingsDisclosureID: String, CaseIterable {
    case playback = "playback-info", matching = "matching-details", backup = "backup-scope"
    case environment, maintenance, technical = "runtime-details", credits
}

struct SettingsFocus: Equatable {
    let id = UUID()
    let sectionID: String
    var isExpansion = false
}

/// Viewport state is window-local. Scrolling does not publish changes to SwiftUI.
final class SettingsScrollPosition {
    private(set) var distance: CGFloat = 0
    private(set) var atEnd = false

    func record(_ y: CGFloat, limit: CGFloat) {
        distance = min(max(0, y), max(0, limit))
        atEnd = limit > 0 && distance >= limit - 0.5
    }

    func restored(limit: CGFloat) -> CGFloat {
        max(0, atEnd ? limit : min(distance, limit))
    }
}

/// Settings category changes remain isolated from the main browser publisher.
@MainActor
final class SettingsNavigationState: ObservableObject {
    @Published private(set) var selectedPane: SettingsPane = .general
    @Published var dataTab: SettingsDataTab = .privacy {
        didSet { if dataTab != oldValue && focus != nil { focus = nil } }
    }
    @Published private(set) var focus: SettingsFocus?
    @Published private(set) var expandedSections = Set<String>()
    private enum Location: Hashable {
        case pane(SettingsPane), data(SettingsDataTab)
    }
    private var positions: [Location: SettingsScrollPosition] = [:]
    var scrollPosition: SettingsScrollPosition {
        let key: Location = selectedPane == .data ? .data(dataTab) : .pane(selectedPane)
        if let saved = positions[key] { return saved }
        let position = SettingsScrollPosition()
        positions[key] = position
        return position
    }

    func toggleDisclosure(_ id: String) {
        if expandedSections.contains(id) {
            expandedSections.remove(id)
            focus = nil
        } else {
            expandedSections.insert(id)
            focus = SettingsFocus(sectionID: id, isExpansion: true)
        }
    }

    func select(_ pane: SettingsPane) {
        switch pane {
        case .search: select(.configurations, sectionID: "search-scope")
        case .cache: select(.data, sectionID: "image-cache", tab: .storage)
        case .backup: select(.data, sectionID: "backup", tab: .backup)
        default:
            if selectedPane != pane { selectedPane = pane }
            if focus != nil { focus = nil }
        }
    }
    func select(_ pane: SettingsPane, sectionID: String, tab: SettingsDataTab? = nil) {
        if selectedPane != pane.canonical { selectedPane = pane.canonical }
        if let tab, dataTab != tab { dataTab = tab }
        if SettingsDisclosureID(rawValue: sectionID) != nil {
            expandedSections.insert(sectionID)
        }
        focus = SettingsFocus(sectionID: sectionID)
    }
    func finishFocus(_ id: UUID) { if focus?.id == id { focus = nil } }
}

struct SettingsSearchEntry: Identifiable {
    let id: String
    let title: String
    let pane: SettingsPane
    let sectionID: String
    var tab: SettingsDataTab? = nil
    let keywords: String
    // Reuse the visible labels for controls that share a section destination.
    var controlKeys: [String] = []
    var path: String { [pane.title, tab?.title].compactMap { $0 }.joined(separator: " › ") }
    static var all: [Self] { [
        .init(id: "language", title: L10n.string(.languageTitle), pane: .general, sectionID: "appearance", keywords: "语言 中文 英文 language english chinese"),
        .init(id: "theme", title: SettingsL10n.string("settings.appearance.theme.title", "Appearance"), pane: .general, sectionID: "appearance", keywords: "外观 主题 浅色 深色 系统 theme dark light appearance 界面主题 跟随系统",
              controlKeys: ["settings.general.appearance.section"]),
        .init(id: "accent", title: SettingsL10n.string("settings.appearance.accent.title", "Accent Color"), pane: .general, sectionID: "appearance", keywords: "强调色 系统外观设置 system appearance accent tint",
              controlKeys: ["settings.appearance.open-system"]),
        .init(id: "main-window", title: SettingsL10n.string("settings.window.main.title", "Main Window"), pane: .general, sectionID: "main-window", keywords: "窗口 布局 恢复 尺寸 位置 window layout reset 恢复默认 主窗口 窗口布局 restore default",
              controlKeys: ["settings.common.restore-default", "settings.window.section"]),
        .init(id: "hardware", title: SettingsL10n.string("settings.playback.hardware-decoding.title", "Hardware Decoding"), pane: .playback, sectionID: "playback", keywords: "硬解 硬件 解码 hardware decoding"),
        .init(id: "autoplay", title: SettingsL10n.string("settings.playback.autoplay.title", "Autoplay Next Episode"), pane: .playback, sectionID: "playback", keywords: "连播 自动 下一集 autoplay next episode"),
        .init(id: "media-network", title: SettingsL10n.string("settings.playback.network.proxy", "Use System Proxy for Media"), pane: .playback, sectionID: "media-network", keywords: "媒体 网络 代理 直连 播放 proxy network direct VPN 系统代理 媒体播放使用系统代理 当前媒体连接 HTTP HTTPS 重新加载播放 system proxy media reload"),
        .init(id: "player-window", title: SettingsL10n.string("settings.player-window.title", "Player Window"), pane: .playback, sectionID: "player-window", keywords: "播放 窗口 比例 固定 尺寸 player window aspect fixed 播放窗口 恢复默认 自动匹配画面 固定大小 restore default automatic fixed size",
              controlKeys: ["settings.common.restore-default", "settings.player-window.mode.label"]),
        .init(id: "playback-info", title: SettingsL10n.string("settings.organized.playback.information", "Playback Information"), pane: .playback, sectionID: SettingsDisclosureID.playback.rawValue, keywords: "内核 libmpv 播放 状态 backend"),
        .init(id: "details", title: L10n.string("detail.presentation.title", fallback: "Detail Page Style"), pane: .details, sectionID: "detail-style", keywords: "详情 原版 tmdb 海报 卡片 style 详情页样式 自动切换"),
        .init(id: "tmdb", title: SettingsL10n.string("settings.organized.tmdb.connection", "TMDB Connection"), pane: .details, sectionID: "tmdb-connection", keywords: "凭据 凭证 账号 直连 API token key 图片 检测 metadata credentials 直连加载TMDB资料 配置连接 管理连接 连接检测 configure manage connection",
              controlKeys: ["settings.organized.tmdb.configure", "settings.organized.tmdb.manage"]),
        .init(id: "matching", title: SettingsL10n.string("settings.organized.tmdb.matching", "Matching Rules"), pane: .details, sectionID: "matching", keywords: "匹配 宽松 识别 relaxed matching 详情宽松匹配 宽松匹配",
              controlKeys: ["tmdb.match.relaxed.title"]),
        .init(id: "matching-details", title: SettingsL10n.string("settings.organized.tmdb.match.help", "Matching Details"), pane: .details, sectionID: SettingsDisclosureID.matching.rawValue, keywords: "匹配说明 匹配帮助 matching details explanation"),
        .init(id: "providers", title: SettingsL10n.string("settings.organized.sources.configurations", "Video Configurations"), pane: .configurations, sectionID: "providers", keywords: "片源 配置 导入 添加 切换 更新 链接 文件 账号 xtream catpaw tvbox provider source 添加片源 更新片源 使用片源 切换片源 其他点播配置 正在使用 源网络设置 片源详情 脚本和规则资源 add update connection network settings",
              controlKeys: ["settings.organized.sources.other", "providers.update", "configuration.active"]),
        .init(id: "search", title: SettingsL10n.string("settings.search.default-scope.section", "Default Search Scope"), pane: .configurations, sectionID: "search-scope", keywords: "搜索 范围 站点 全选 默认 search scope sites"),
        .init(id: "live", title: SettingsL10n.string("settings.live.manage.section", "Source Management"), pane: .liveSources, sectionID: "live-sources", keywords: "直播 源 导入 添加 更新 m3u m3u8 txt live 直播源 添加直播源 刷新直播源 导入本地直播文件 通过URL或粘贴内容添加 频道列表 json paste file import refresh",
              controlKeys: ["settings.organized.live.add", "settings.live.add-url.title", "settings.live.import-file.title", "settings.live.refresh.help"]),
        .init(id: "epg", title: SettingsL10n.string("settings.organized.epg.defaults", "Programme Guide Defaults"), pane: .liveSources, sectionID: "epg", keywords: "节目单 节目表 默认 地址 自动 epg xmltv guide 节目单默认设置 默认节目单地址 默认EPG地址 自动加载EPG 节目单地址 自动加载节目单 default epg address automatically load",
              controlKeys: ["settings.epg.enabled", "settings.epg.default-url"]),
        .init(id: "history", title: SettingsL10n.string("settings.organized.data.privacy", "History & Privacy"), pane: .data, sectionID: "history", tab: .privacy, keywords: "历史 无痕 隐私 保留 清除 删除 private incognito retention history 无痕模式 隐私与记录 历史保留 自动清理 隐私模式",
              controlKeys: ["settings.general.incognito.title", "settings.general.privacy.section", "settings.general.history-retention.title"]),
        .init(id: "watch-history", title: SettingsL10n.string("settings.cache.history.title", "Watch History"), pane: .data, sectionID: "watch-history", tab: .privacy, keywords: "观看记录 观看历史 清除观看历史 清空历史 删除历史 watch history clear delete",
              controlKeys: ["settings.organized.history.clear", "settings.cache.history.section"]),
        .init(id: "crash", title: SettingsL10n.string("settings.organized.privacy.diagnostics", "Crash Reports"), pane: .data, sectionID: "crash-reports", tab: .privacy, keywords: "隐私 崩溃 报告 上传 发送 privacy crash reports consent 发送崩溃报告 崩溃报告 crash report sharing"),
        .init(id: "cache", title: SettingsL10n.string("settings.organized.cache.images", "Image Cache"), pane: .data, sectionID: "image-cache", tab: .storage, keywords: "存储 缓存 海报 图标 清理 空间 cache storage poster logos 图片缓存 海报缓存 清理图片缓存 清除图片缓存 清理缓存 清除缓存 clear image cache poster cache",
              controlKeys: ["settings.organized.cache.clear", "settings.cache.poster.title"]),
        .init(id: "android-storage", title: SettingsL10n.string("settings.organized.storage.android.manage", "Manage Components…"), pane: .data, sectionID: "android-storage", tab: .storage, keywords: "管理组件 Android兼容模块 组件存储 android components storage manage"),
        .init(id: "backup", title: SettingsL10n.string("settings.organized.backup.current", "Back Up Current Configuration"), pane: .data, sectionID: "backup", tab: .backup, keywords: "备份 恢复 导入 导出 收藏 历史 backup restore import export favorites 从备份恢复 选择备份 手动备份 当前可备份数据 导出备份 restore from choose backup",
              controlKeys: ["settings.backup.restore.title", "settings.backup.choose", "settings.backup.manual.section", "settings.backup.available.section"]),
        .init(id: "backup-scope", title: SettingsL10n.string("settings.organized.backup.scope", "Included Data & Exclusions"), pane: .data, sectionID: SettingsDisclosureID.backup.rawValue, tab: .backup, keywords: "备份范围 排除内容 不包含 备份说明 backup scope includes exclusions excluded"),
        .init(id: "runtime", title: SettingsL10n.string("settings.android.section.title", "Android Compatibility"), pane: .advanced, sectionID: "runtime", keywords: "兼容 安卓 组件 安装 启动 停止 android dex runtime 当前运行环境 安卓兼容模块 启动组件"),
        .init(id: "environment", title: SettingsL10n.string("settings.organized.runtime.environment", "Environment Configuration"), pane: .advanced, sectionID: SettingsDisclosureID.environment.rawValue, keywords: "环境 外部 sdk 托管 路径 sdk managed external 现有AndroidSDK 自动管理 托管运行环境 选择路径 android sdk",
              controlKeys: ["settings.android.external.title", "settings.android.mode.managed.title"]),
        .init(id: "repair", title: SettingsL10n.string("settings.organized.runtime.maintenance", "Repair & Uninstall"), pane: .advanced, sectionID: SettingsDisclosureID.maintenance.rawValue, keywords: "修复 桥接 重建 卸载 维护 repair bridge rebuild uninstall 修复Bridge 重建Android运行环境 卸载组件",
              controlKeys: ["settings.android.action.repair-bridge", "settings.organized.runtime.rebuild"]),
        .init(id: "diagnostics", title: SettingsL10n.string("settings.diagnostics.title", "Export Diagnostics"), pane: .advanced, sectionID: "diagnostics", keywords: "诊断 导出 故障 日志 diagnostics export logs 检测运行环境 导出诊断信息 检查运行环境 check runtime environment",
              controlKeys: ["settings.organized.runtime.check"]),
        .init(id: "runtime-details", title: SettingsL10n.string("settings.organized.runtime.technical", "Technical Details"), pane: .advanced, sectionID: SettingsDisclosureID.technical.rawValue, keywords: "技术详情 隔离 环境信息 adb emulator avd technical details isolation"),
        .init(id: "updates", title: L10n.string("updates.title", fallback: "Software Updates"), pane: .about, sectionID: "updates", keywords: "更新 版本 自动 检查 update version automatic 自动检查更新 检查更新 检查软件更新 stable channel check for updates",
              controlKeys: ["updates.check", "updates.automatic"]),
        .init(id: "app-info", title: SettingsL10n.string("settings.organized.about.application", "Application Information"), pane: .about, sectionID: "app-info", keywords: "系统环境 应用信息 版本号 系统版本 macos architecture system environment",
              controlKeys: ["settings.organized.about.system"]),
        .init(id: "credits", title: SettingsL10n.string("settings.organized.about.credits", "Acknowledgements & Scope"), pane: .about, sectionID: SettingsDisclosureID.credits.rawValue, keywords: "关于 致谢 许可 版权 支持 about credits license")
    ] }
    static func matching(_ query: String) -> [Self] {
        func normalized(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "….")))
        }
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        return all.filter { entry in
            let labels = entry.controlKeys.map { SettingsL10n.string($0, "") }.joined(separator: " ")
            let value = normalized("\(entry.title) \(entry.path) \(entry.keywords) \(labels)")
            return words.allSatisfy { value.contains($0) }
        }
    }
}
