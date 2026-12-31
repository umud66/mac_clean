import Foundation

public enum CleanupCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "系统缓存与日志"
    case developer = "开发工具大户"
    case browser = "浏览器缓存"
    case apps = "聊天与办公软件"
    case installers = "安装包与备份"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .system: return "gearshape.2.fill"
        case .developer: return "hammer.fill"
        case .browser: return "globe"
        case .apps: return "bubble.left.and.bubble.right.fill"
        case .installers: return "shippingbox.fill"
        }
    }
}

public enum CleanupSafetyLevel: String, Codable, Comparable, Sendable {
    case safe = "safe"
    case moderate = "moderate"
    case caution = "caution"

    public var displayName: String {
        switch self {
        case .safe: return "安全"
        case .moderate: return "谨慎"
        case .caution: return "仅提示"
        }
    }

    public var defaultChecked: Bool {
        self == .safe
    }

    private var sortOrder: Int {
        switch self {
        case .safe: return 0
        case .moderate: return 1
        case .caution: return 2
        }
    }

    public static func < (lhs: CleanupSafetyLevel, rhs: CleanupSafetyLevel) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }
}

/// Purely declarative cleanup rule (no arbitrary shell commands).
public struct CleanupRule: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let category: CleanupCategory
    public let safety: CleanupSafetyLevel
    /// Tilde-expanded paths or simple glob patterns (`*` wildcard in path segments).
    public let patterns: [String]
    /// Optional app bundle identifiers to warn if currently running.
    public let relatedBundleIDs: [String]

    public init(
        id: String,
        name: String,
        description: String,
        category: CleanupCategory,
        safety: CleanupSafetyLevel,
        patterns: [String],
        relatedBundleIDs: [String] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.category = category
        self.safety = safety
        self.patterns = patterns
        self.relatedBundleIDs = relatedBundleIDs
    }

    /// Curated built-in macOS + developer + daily app cleanup rules.
    public static let builtInRules: [CleanupRule] = [
        // MARK: System
        CleanupRule(
            id: "sys-user-logs",
            name: "用户应用日志与崩溃报告",
            description: "应用程序运行日志与系统诊断崩溃记录，删除后完全不影响软件使用。",
            category: .system,
            safety: .safe,
            patterns: ["~/Library/Logs/*"]
        ),
        CleanupRule(
            id: "sys-quicklook",
            name: "访达 QuickLook 缩略图缓存",
            description: "空格预览生成的图片和文档缩略图缓存，删除后会自动按需重建。",
            category: .system,
            safety: .safe,
            patterns: ["~/Library/Caches/com.apple.QuickLook.thumbnailcache"]
        ),
        CleanupRule(
            id: "sys-user-caches",
            name: "用户级应用缓存 (~/Library/Caches)",
            description: "各类 macOS 应用写入的通用缓存目录，清理可释放大量空间，应用下次启动会自动重建。",
            category: .system,
            safety: .moderate,
            patterns: ["~/Library/Caches/*"]
        ),
        CleanupRule(
            id: "sys-root-caches",
            name: "系统级缓存 (/Library/Caches)",
            description: "系统全局应用缓存，部分目录可能需要管理员 (Root) 权限清理。",
            category: .system,
            safety: .moderate,
            patterns: ["/Library/Caches/*"]
        ),
        CleanupRule(
            id: "sys-mail-downloads",
            name: "Apple 邮件附件缓存",
            description: "查看邮件附件时本地缓存的副本，原始附件仍保留在邮件服务器中。",
            category: .system,
            safety: .moderate,
            patterns: ["~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/*"],
            relatedBundleIDs: ["com.apple.mail"]
        ),

        // MARK: Developer
        CleanupRule(
            id: "dev-xcode-derived",
            name: "Xcode DerivedData 编译产物",
            description: "Xcode 项目构建索引与中间产物，删除后仅需重新编译，通常可释放数 GB 至数十 GB。",
            category: .developer,
            safety: .safe,
            patterns: ["~/Library/Developer/Xcode/DerivedData/*"],
            relatedBundleIDs: ["com.apple.dt.Xcode"]
        ),
        CleanupRule(
            id: "dev-xcode-sim-caches",
            name: "Xcode 模拟器缓存",
            description: "CoreSimulator 临时运行缓存与日志，不影响已安装的模拟器镜像。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/Library/Developer/CoreSimulator/Caches/*",
                "~/Library/Logs/CoreSimulator/*"
            ],
            relatedBundleIDs: ["com.apple.iphonesimulator"]
        ),
        CleanupRule(
            id: "dev-xcode-devicesupport",
            name: "Xcode iOS DeviceSupport 调试符号",
            description: "连接真机调试时自动提取的系统符号表，删除后下次连真机会重新提取。",
            category: .developer,
            safety: .moderate,
            patterns: [
                "~/Library/Developer/Xcode/iOS DeviceSupport/*",
                "~/Library/Developer/Xcode/watchOS DeviceSupport/*"
            ],
            relatedBundleIDs: ["com.apple.dt.Xcode"]
        ),
        CleanupRule(
            id: "dev-xcode-archives",
            name: "Xcode 历史打包归档 (Archives)",
            description: "历史打包发布的 .xcarchive 文件，确认无需回溯旧版本符号表后再清理。",
            category: .developer,
            safety: .moderate,
            patterns: ["~/Library/Developer/Xcode/Archives/*"],
            relatedBundleIDs: ["com.apple.dt.Xcode"]
        ),
        CleanupRule(
            id: "dev-homebrew",
            name: "Homebrew 下载缓存",
            description: "brew 安装/升级软件包时保留的压缩包缓存，删除不影响已安装软件。",
            category: .developer,
            safety: .safe,
            patterns: ["~/Library/Caches/Homebrew/*"]
        ),
        CleanupRule(
            id: "dev-js-caches",
            name: "Node.js 包管理缓存 (npm / pnpm / yarn / bun)",
            description: "前端包管理器本地下载缓存，删除后下次安装依赖会重新拉取。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/.npm/_cacache",
                "~/Library/Caches/pnpm",
                "~/Library/Caches/Yarn",
                "~/.bun/install/cache"
            ]
        ),
        CleanupRule(
            id: "dev-python-caches",
            name: "Python 包缓存 (pip / uv)",
            description: "pip 与 uv 下载的 wheel 和源码包缓存。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/Library/Caches/pip",
                "~/Library/Caches/uv"
            ]
        ),
        CleanupRule(
            id: "dev-rust-go",
            name: "Rust Cargo & Go 模块下载缓存",
            description: "Cargo registry 与 Go module 下载缓存包。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/.cargo/registry/cache/*",
                "~/go/pkg/mod/cache/download/*"
            ]
        ),
        CleanupRule(
            id: "dev-gradle-pods",
            name: "Gradle & CocoaPods 缓存",
            description: "Android/JVM Gradle 构建缓存与 iOS CocoaPods 缓存。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/.gradle/caches/*",
                "~/Library/Caches/CocoaPods/*"
            ]
        ),
        CleanupRule(
            id: "dev-jetbrains",
            name: "JetBrains IDE 缓存与日志",
            description: "IntelliJ IDEA / WebStorm / PyCharm / GoLand 等 IDE 的索引缓存与日志。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/Library/Caches/JetBrains/*",
                "~/Library/Logs/JetBrains/*"
            ]
        ),
        CleanupRule(
            id: "dev-vscode-cursor",
            name: "VS Code & Cursor 编辑器缓存",
            description: "编辑器运行缓存与旧版本 CachedData，不影响插件和设置。",
            category: .developer,
            safety: .safe,
            patterns: [
                "~/Library/Application Support/Code/Cache/*",
                "~/Library/Application Support/Code/CachedData/*",
                "~/Library/Application Support/Cursor/Cache/*",
                "~/Library/Application Support/Cursor/CachedData/*"
            ],
            relatedBundleIDs: ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"]
        ),
        CleanupRule(
            id: "dev-docker-vms",
            name: "Docker Desktop 虚拟机磁盘镜像",
            description: "Docker 容器与镜像占用的虚拟磁盘，清理会移除本地容器和镜像，请谨慎操作。",
            category: .developer,
            safety: .caution,
            patterns: ["~/Library/Containers/com.docker.docker/Data/vms/*"],
            relatedBundleIDs: ["com.docker.docker"]
        ),

        // MARK: Browsers
        CleanupRule(
            id: "browser-chrome",
            name: "Google Chrome 浏览器缓存",
            description: "网页图片、脚本与媒体缓存，不影响书签、密码和登录状态。",
            category: .browser,
            safety: .safe,
            patterns: ["~/Library/Caches/Google/Chrome/*"],
            relatedBundleIDs: ["com.google.Chrome"]
        ),
        CleanupRule(
            id: "browser-safari",
            name: "Safari 浏览器缓存",
            description: "Safari 网页缓存数据，不影响书签与历史记录。",
            category: .browser,
            safety: .safe,
            patterns: ["~/Library/Caches/com.apple.Safari/*"],
            relatedBundleIDs: ["com.apple.Safari"]
        ),
        CleanupRule(
            id: "browser-others",
            name: "Arc / Edge / Firefox 浏览器缓存",
            description: "第三方浏览器网页缓存文件，删除后访问网页会自动重新缓存。",
            category: .browser,
            safety: .safe,
            patterns: [
                "~/Library/Caches/company.thebrowser.Browser/*",
                "~/Library/Caches/Microsoft Edge/*",
                "~/Library/Caches/Firefox/*"
            ],
            relatedBundleIDs: [
                "company.thebrowser.Browser",
                "com.microsoft.edgemac",
                "org.mozilla.firefox"
            ]
        ),

        // MARK: Chat & Productivity Apps
        CleanupRule(
            id: "app-wechat-cache",
            name: "微信临时缓存",
            description: "微信沙盒 Caches 临时缓存，不触碰聊天记录数据库。",
            category: .apps,
            safety: .safe,
            patterns: ["~/Library/Containers/com.tencent.xinWeChat/Data/Library/Caches/*"],
            relatedBundleIDs: ["com.tencent.xinWeChat"]
        ),
        CleanupRule(
            id: "app-work-im-cache",
            name: "企业微信 / 钉钉 / 飞书缓存",
            description: "办公通讯软件的临时缓存与日志目录。",
            category: .apps,
            safety: .safe,
            patterns: [
                "~/Library/Containers/com.tencent.WeWorkMac/Data/Library/Caches/*",
                "~/Library/Caches/com.alibaba.DingTalkMac/*",
                "~/Library/Caches/com.electron.lark/*"
            ],
            relatedBundleIDs: [
                "com.tencent.WeWorkMac",
                "com.alibaba.DingTalkMac",
                "com.electron.lark"
            ]
        ),
        CleanupRule(
            id: "app-telegram-media",
            name: "Telegram 本地媒体缓存",
            description: "Telegram 缓存的图片与视频，删除后查看历史消息时会从云端重新加载。",
            category: .apps,
            safety: .moderate,
            patterns: ["~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/appstore/account-*/postbox/media/*"],
            relatedBundleIDs: ["ru.keepcoder.Telegram"]
        ),

        // MARK: Installers & Backups
        CleanupRule(
            id: "inst-downloads-dmg-pkg",
            name: "下载目录中的 .dmg / .pkg 安装包",
            description: "通常安装完软件后即不再需要的磁盘镜像和安装程序包。",
            category: .installers,
            safety: .moderate,
            patterns: [
                "~/Downloads/*.dmg",
                "~/Downloads/*.pkg"
            ]
        ),
        CleanupRule(
            id: "inst-ios-backups",
            name: "iPhone / iPad 本地整机备份",
            description: "仅作空间占用提示：删除前请确认已在 iCloud 或其他位置保留备份。",
            category: .installers,
            safety: .caution,
            patterns: ["~/Library/Application Support/MobileSync/Backup/*"]
        )
    ]
}

public struct CleanupRuleMatch: Identifiable, Hashable, Sendable {
    public var id: String { rule.id }
    public let rule: CleanupRule
    public let matchedPaths: [String]
    public let totalBytes: UInt64
    public let itemCount: Int
    public let permissionDeniedCount: Int
    public let primaryInspectPath: String?

    public init(
        rule: CleanupRule,
        matchedPaths: [String],
        totalBytes: UInt64,
        itemCount: Int,
        permissionDeniedCount: Int,
        primaryInspectPath: String?
    ) {
        self.rule = rule
        self.matchedPaths = matchedPaths
        self.totalBytes = totalBytes
        self.itemCount = itemCount
        self.permissionDeniedCount = permissionDeniedCount
        self.primaryInspectPath = primaryInspectPath
    }
}
