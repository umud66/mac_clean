import Foundation

public enum FileNodeKind: Codable, Hashable, Sendable {
    case directory
    case file
    case symlink(target: String, isBroken: Bool)
    case mountPoint
}

public struct FileNode: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let kind: FileNodeKind
    public var allocatedSize: UInt64
    public var logicalSize: UInt64
    public var itemCount: Int
    public var children: [FileNode]
    public var isPermissionDenied: Bool
    public var isHardlinkDuplicate: Bool
    public var inode: UInt64
    public var deviceID: Int32
    public var modificationDate: Date?

    public init(
        name: String,
        path: String,
        kind: FileNodeKind,
        allocatedSize: UInt64 = 0,
        logicalSize: UInt64 = 0,
        itemCount: Int = 1,
        children: [FileNode] = [],
        isPermissionDenied: Bool = false,
        isHardlinkDuplicate: Bool = false,
        inode: UInt64 = 0,
        deviceID: Int32 = 0,
        modificationDate: Date? = nil
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.kind = kind
        self.allocatedSize = allocatedSize
        self.logicalSize = logicalSize
        self.itemCount = itemCount
        self.children = children
        self.isPermissionDenied = isPermissionDenied
        self.isHardlinkDuplicate = isHardlinkDuplicate
        self.inode = inode
        self.deviceID = deviceID
        self.modificationDate = modificationDate
    }

    public func displaySize(useAllocated: Bool) -> UInt64 {
        useAllocated ? allocatedSize : logicalSize
    }

    public var isDirectory: Bool {
        if case .directory = kind { return true }
        return false
    }

    public var isSymlink: Bool {
        if case .symlink = kind { return true }
        return false
    }

    public var symlinkTarget: String? {
        if case let .symlink(target, _) = kind { return target }
        return nil
    }

    public var isBrokenSymlink: Bool {
        if case let .symlink(_, isBroken) = kind { return isBroken }
        return false
    }

    public var isMountPoint: Bool {
        if case .mountPoint = kind { return true }
        return false
    }

    /// Recursively finds a child node by exact path.
    public func findNode(at targetPath: String) -> FileNode? {
        if path == targetPath { return self }
        guard targetPath.hasPrefix(path == "/" ? "/" : path + "/") else { return nil }
        for child in children {
            if let found = child.findNode(at: targetPath) {
                return found
            }
        }
        return nil
    }

    /// Returns a new tree with the specified paths removed and ancestor sizes recalculated.
    public func removing(paths: Set<String>) -> FileNode? {
        if paths.contains(path) { return nil }
        guard isDirectory else { return self }

        var newChildren: [FileNode] = []
        newChildren.reserveCapacity(children.count)
        var totalAllocated: UInt64 = 0
        var totalLogical: UInt64 = 0
        var totalItems = 1

        for child in children {
            if let kept = child.removing(paths: paths) {
                newChildren.append(kept)
                totalAllocated &+= kept.allocatedSize
                totalLogical &+= kept.logicalSize
                totalItems += kept.itemCount
            }
        }

        var updated = self
        updated.children = newChildren
        updated.allocatedSize = totalAllocated
        updated.logicalSize = totalLogical
        updated.itemCount = totalItems
        return updated
    }

    /// Replaces a subtree at `node.path` and recalculates ancestor sizes.
    public func replacing(subtree: FileNode) -> FileNode {
        if path == subtree.path { return subtree }
        guard isDirectory,
              subtree.path.hasPrefix(path == "/" ? "/" : path + "/") else {
            return self
        }

        var newChildren: [FileNode] = []
        newChildren.reserveCapacity(children.count)
        var totalAllocated: UInt64 = 0
        var totalLogical: UInt64 = 0
        var totalItems = 1

        for child in children {
            let updatedChild = child.replacing(subtree: subtree)
            newChildren.append(updatedChild)
            totalAllocated &+= updatedChild.allocatedSize
            totalLogical &+= updatedChild.logicalSize
            totalItems += updatedChild.itemCount
        }

        var updated = self
        updated.children = newChildren.sorted { $0.allocatedSize > $1.allocatedSize }
        updated.allocatedSize = totalAllocated
        updated.logicalSize = totalLogical
        updated.itemCount = totalItems
        return updated
    }
}

public struct ScanOptions: Codable, Hashable, Sendable {
    public var stayOnSameVolume: Bool
    public var deduplicateHardlinks: Bool
    public var useAllocatedSize: Bool

    public init(
        stayOnSameVolume: Bool = true,
        deduplicateHardlinks: Bool = true,
        useAllocatedSize: Bool = true
    ) {
        self.stayOnSameVolume = stayOnSameVolume
        self.deduplicateHardlinks = deduplicateHardlinks
        self.useAllocatedSize = useAllocatedSize
    }
}

public struct ScanStats: Codable, Hashable, Sendable {
    public var scannedItems: Int
    public var totalAllocatedBytes: UInt64
    public var totalLogicalBytes: UInt64
    public var symlinkCount: Int
    public var brokenSymlinkCount: Int
    public var hardlinkDuplicateCount: Int
    public var permissionDeniedCount: Int
    public var mountPointSkippedCount: Int
    public var durationSeconds: Double
    public var scannedAsRoot: Bool

    public init(
        scannedItems: Int = 0,
        totalAllocatedBytes: UInt64 = 0,
        totalLogicalBytes: UInt64 = 0,
        symlinkCount: Int = 0,
        brokenSymlinkCount: Int = 0,
        hardlinkDuplicateCount: Int = 0,
        permissionDeniedCount: Int = 0,
        mountPointSkippedCount: Int = 0,
        durationSeconds: Double = 0,
        scannedAsRoot: Bool = false
    ) {
        self.scannedItems = scannedItems
        self.totalAllocatedBytes = totalAllocatedBytes
        self.totalLogicalBytes = totalLogicalBytes
        self.symlinkCount = symlinkCount
        self.brokenSymlinkCount = brokenSymlinkCount
        self.hardlinkDuplicateCount = hardlinkDuplicateCount
        self.permissionDeniedCount = permissionDeniedCount
        self.mountPointSkippedCount = mountPointSkippedCount
        self.durationSeconds = durationSeconds
        self.scannedAsRoot = scannedAsRoot
    }
}

public struct ScanResult: Codable, Sendable {
    public let root: FileNode
    public let stats: ScanStats

    public init(root: FileNode, stats: ScanStats) {
        self.root = root
        self.stats = stats
    }
}

public struct ScanProgress: Sendable {
    public let scannedItems: Int
    public let scannedBytes: UInt64
    public let currentPath: String
    public let permissionDeniedCount: Int

    public init(
        scannedItems: Int,
        scannedBytes: UInt64,
        currentPath: String,
        permissionDeniedCount: Int
    ) {
        self.scannedItems = scannedItems
        self.scannedBytes = scannedBytes
        self.currentPath = currentPath
        self.permissionDeniedCount = permissionDeniedCount
    }
}

public struct QuickScanPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let path: String
    public let systemImage: String
    public let requiresElevationHint: Bool

    public init(
        id: String,
        title: String,
        subtitle: String,
        path: String,
        systemImage: String,
        requiresElevationHint: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.path = path
        self.systemImage = systemImage
        self.requiresElevationHint = requiresElevationHint
    }

    public static func defaultPresets() -> [QuickScanPreset] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates: [QuickScanPreset] = [
            QuickScanPreset(
                id: "home",
                title: "个人主目录",
                subtitle: "~",
                path: home,
                systemImage: "house.fill"
            ),
            QuickScanPreset(
                id: "downloads",
                title: "下载",
                subtitle: "~/Downloads",
                path: "\(home)/Downloads",
                systemImage: "arrow.down.circle.fill"
            ),
            QuickScanPreset(
                id: "caches",
                title: "用户缓存",
                subtitle: "~/Library/Caches",
                path: "\(home)/Library/Caches",
                systemImage: "internaldrive.fill"
            ),
            QuickScanPreset(
                id: "app-support",
                title: "应用数据",
                subtitle: "~/Library/Application Support",
                path: "\(home)/Library/Application Support",
                systemImage: "app.badge.fill"
            ),
            QuickScanPreset(
                id: "xcode",
                title: "Xcode 派生数据",
                subtitle: "DerivedData",
                path: "\(home)/Library/Developer/Xcode/DerivedData",
                systemImage: "hammer.fill"
            ),
            QuickScanPreset(
                id: "homebrew",
                title: "Homebrew 缓存",
                subtitle: "~/Library/Caches/Homebrew",
                path: "\(home)/Library/Caches/Homebrew",
                systemImage: "shippingbox.fill"
            ),
            QuickScanPreset(
                id: "docker",
                title: "Docker 镜像数据",
                subtitle: "com.docker.docker",
                path: "\(home)/Library/Containers/com.docker.docker",
                systemImage: "cube.box.fill"
            ),
            QuickScanPreset(
                id: "logs",
                title: "用户日志",
                subtitle: "~/Library/Logs",
                path: "\(home)/Library/Logs",
                systemImage: "doc.text.fill"
            ),
            QuickScanPreset(
                id: "root",
                title: "整个磁盘 (/)",
                subtitle: "可能需要 Root 权限",
                path: "/",
                systemImage: "externaldrive.fill",
                requiresElevationHint: true
            )
        ]

        return candidates.filter { preset in
            if preset.id == "home" || preset.id == "root" { return true }
            return FileManager.default.fileExists(atPath: preset.path)
        }
    }
}

public struct DiskVolumeInfo: Sendable {
    public let name: String
    public let totalBytes: UInt64
    public let availableBytes: UInt64
    public var usedBytes: UInt64 {
        totalBytes > availableBytes ? totalBytes - availableBytes : 0
    }
    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes)
    }

    public static func mainVolume() -> DiskVolumeInfo {
        let url = URL(fileURLWithPath: "/")
        let values = try? url.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        let name = values?.volumeName ?? "Macintosh HD"
        let total = UInt64(max(0, values?.volumeTotalCapacity ?? 0))
        let available: UInt64
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = UInt64(important)
        } else {
            available = UInt64(max(0, values?.volumeAvailableCapacity ?? 0))
        }
        return DiskVolumeInfo(name: name, totalBytes: total, availableBytes: available)
    }
}

public enum ByteFormat {
    public static func string(from bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }
}
