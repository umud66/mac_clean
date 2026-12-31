import Darwin
import Foundation

public enum DiskScannerError: LocalizedError {
    case pathNotFound(String)
    case statFailed(String, Int32)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .pathNotFound(let path):
            return "路径不存在：\(path)"
        case .statFailed(let path, let err):
            return "无法读取路径信息 \(path)：\(String(cString: strerror(err)))"
        case .cancelled:
            return "扫描已取消"
        }
    }
}

/// High-performance POSIX disk scanner with:
/// - Strict symlink non-traversal (`lstat` + `readlink`)
/// - Hardlink deduplication via `(st_dev, st_ino)`
/// - Cross-volume mount-point and macOS firmlink double-count protection
/// - Permission-denied directory tracking for on-demand Root rescanning
public final class DiskScanner: @unchecked Sendable {
    private struct InodeKey: Hashable {
        let device: Int32
        let inode: UInt64
    }

    /// macOS virtual/duplicate mount roots that should never be double-counted when scanning `/`.
    private static let excludedRootPaths: Set<String> = [
        "/dev",
        "/System/Volumes/Data",
        "/System/Volumes/VM",
        "/System/Volumes/Preboot",
        "/System/Volumes/Update",
        "/System/Volumes/Hardware",
        "/System/Volumes/xarts",
        "/System/Volumes/iSCPreboot",
        "/Volumes"
    ]

    public init() {}

    public func scan(
        path rawPath: String,
        options: ScanOptions = ScanOptions(),
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (ScanProgress) -> Void)? = nil
    ) throws -> ScanResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        let normalizedPath = Self.normalizePath(rawPath)

        var rootStat = stat()
        guard lstat(normalizedPath, &rootStat) == 0 else {
            let err = errno
            if err == ENOENT {
                throw DiskScannerError.pathNotFound(normalizedPath)
            }
            throw DiskScannerError.statFailed(normalizedPath, err)
        }

        let rootDeviceID = rootStat.st_dev
        var seenHardlinks = Set<InodeKey>()
        var stats = ScanStats(scannedAsRoot: geteuid() == 0)
        var lastProgressTime = startTime

        let rootNode = try scanEntry(
            path: normalizedPath,
            name: Self.displayName(for: normalizedPath),
            st: rootStat,
            rootDeviceID: rootDeviceID,
            isRoot: true,
            options: options,
            seenHardlinks: &seenHardlinks,
            stats: &stats,
            isCancelled: isCancelled,
            lastProgressTime: &lastProgressTime,
            onProgress: onProgress
        )

        stats.durationSeconds = CFAbsoluteTimeGetCurrent() - startTime
        stats.totalAllocatedBytes = rootNode.allocatedSize
        stats.totalLogicalBytes = rootNode.logicalSize

        return ScanResult(root: rootNode, stats: stats)
    }

    private func scanEntry(
        path: String,
        name: String,
        st: stat,
        rootDeviceID: Int32,
        isRoot: Bool,
        options: ScanOptions,
        seenHardlinks: inout Set<InodeKey>,
        stats: inout ScanStats,
        isCancelled: () -> Bool,
        lastProgressTime: inout CFAbsoluteTime,
        onProgress: ((ScanProgress) -> Void)?
    ) throws -> FileNode {
        if isCancelled() {
            throw DiskScannerError.cancelled
        }

        let mode = st.st_mode & S_IFMT
        let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        let inode = UInt64(st.st_ino)
        let dev = st.st_dev

        // 1. Symbolic link: NEVER follow during traversal.
        if mode == S_IFLNK {
            let target = Self.readSymlinkTarget(at: path) ?? ""
            let isBroken = Self.isSymlinkBroken(at: path)
            let allocSize = Self.allocatedBytes(from: st)
            let logicalSize = UInt64(max(0, st.st_size))

            stats.scannedItems += 1
            stats.symlinkCount += 1
            if isBroken {
                stats.brokenSymlinkCount += 1
            }

            return FileNode(
                name: name,
                path: path,
                kind: .symlink(target: target, isBroken: isBroken),
                allocatedSize: allocSize,
                logicalSize: logicalSize,
                itemCount: 1,
                children: [],
                isPermissionDenied: false,
                isHardlinkDuplicate: false,
                inode: inode,
                deviceID: dev,
                modificationDate: modDate
            )
        }

        // 2. Directory
        if mode == S_IFDIR {
            // Protect against cross-volume mount points and macOS firmlink duplication
            if !isRoot {
                if options.stayOnSameVolume && dev != rootDeviceID {
                    stats.mountPointSkippedCount += 1
                    stats.scannedItems += 1
                    return FileNode(
                        name: name,
                        path: path,
                        kind: .mountPoint,
                        allocatedSize: 0,
                        logicalSize: 0,
                        itemCount: 1,
                        children: [],
                        isPermissionDenied: false,
                        isHardlinkDuplicate: false,
                        inode: inode,
                        deviceID: dev,
                        modificationDate: modDate
                    )
                }
                if Self.excludedRootPaths.contains(path) {
                    stats.mountPointSkippedCount += 1
                    stats.scannedItems += 1
                    return FileNode(
                        name: name,
                        path: path,
                        kind: .mountPoint,
                        allocatedSize: 0,
                        logicalSize: 0,
                        itemCount: 1,
                        children: [],
                        isPermissionDenied: false,
                        isHardlinkDuplicate: false,
                        inode: inode,
                        deviceID: dev,
                        modificationDate: modDate
                    )
                }
            }

            guard let dir = opendir(path) else {
                let err = errno
                let denied = (err == EACCES || err == EPERM)
                if denied {
                    stats.permissionDeniedCount += 1
                }
                stats.scannedItems += 1
                return FileNode(
                    name: name,
                    path: path,
                    kind: .directory,
                    allocatedSize: 0,
                    logicalSize: 0,
                    itemCount: 1,
                    children: [],
                    isPermissionDenied: denied,
                    isHardlinkDuplicate: false,
                    inode: inode,
                    deviceID: dev,
                    modificationDate: modDate
                )
            }
            defer { closedir(dir) }

            var children: [FileNode] = []
            var totalAllocated: UInt64 = 0
            var totalLogical: UInt64 = 0
            var totalItems = 1

            while let entryPtr = readdir(dir) {
                if isCancelled() {
                    throw DiskScannerError.cancelled
                }

                let entryName = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cStr in
                        String(cString: cStr)
                    }
                }

                if entryName == "." || entryName == ".." {
                    continue
                }

                let childPath = path == "/" ? "/\(entryName)" : "\(path)/\(entryName)"
                var childStat = stat()
                guard lstat(childPath, &childStat) == 0 else {
                    let err = errno
                    if err == EACCES || err == EPERM {
                        stats.permissionDeniedCount += 1
                        children.append(FileNode(
                            name: entryName,
                            path: childPath,
                            kind: .directory,
                            isPermissionDenied: true
                        ))
                    }
                    continue
                }

                let childNode = try scanEntry(
                    path: childPath,
                    name: entryName,
                    st: childStat,
                    rootDeviceID: rootDeviceID,
                    isRoot: false,
                    options: options,
                    seenHardlinks: &seenHardlinks,
                    stats: &stats,
                    isCancelled: isCancelled,
                    lastProgressTime: &lastProgressTime,
                    onProgress: onProgress
                )

                children.append(childNode)
                totalAllocated &+= childNode.allocatedSize
                totalLogical &+= childNode.logicalSize
                totalItems += childNode.itemCount

                if let onProgress {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastProgressTime >= 0.08 {
                        lastProgressTime = now
                        onProgress(ScanProgress(
                            scannedItems: stats.scannedItems,
                            scannedBytes: stats.totalAllocatedBytes &+ totalAllocated,
                            currentPath: childPath,
                            permissionDeniedCount: stats.permissionDeniedCount
                        ))
                    }
                }
            }

            // Sort children descending by chosen size metric
            if options.useAllocatedSize {
                children.sort { $0.allocatedSize > $1.allocatedSize }
            } else {
                children.sort { $0.logicalSize > $1.logicalSize }
            }

            stats.scannedItems += 1

            return FileNode(
                name: name,
                path: path,
                kind: .directory,
                allocatedSize: totalAllocated,
                logicalSize: totalLogical,
                itemCount: totalItems,
                children: children,
                isPermissionDenied: false,
                isHardlinkDuplicate: false,
                inode: inode,
                deviceID: dev,
                modificationDate: modDate
            )
        }

        // 3. Regular file (or special file)
        var allocSize = Self.allocatedBytes(from: st)
        var logicalSize = UInt64(max(0, st.st_size))
        var isHardlinkDup = false

        if options.deduplicateHardlinks && st.st_nlink > 1 && mode == S_IFREG {
            let key = InodeKey(device: dev, inode: inode)
            if !seenHardlinks.insert(key).inserted {
                isHardlinkDup = true
                allocSize = 0
                logicalSize = 0
                stats.hardlinkDuplicateCount += 1
            }
        }

        stats.scannedItems += 1
        stats.totalAllocatedBytes &+= allocSize

        return FileNode(
            name: name,
            path: path,
            kind: .file,
            allocatedSize: allocSize,
            logicalSize: logicalSize,
            itemCount: 1,
            children: [],
            isPermissionDenied: false,
            isHardlinkDuplicate: isHardlinkDup,
            inode: inode,
            deviceID: dev,
            modificationDate: modDate
        )
    }

    private static func allocatedBytes(from st: stat) -> UInt64 {
        // st_blocks is always in 512-byte blocks on macOS/BSD.
        let blocks = max(0, st.st_blocks)
        return UInt64(blocks) * 512
    }

    private static func readSymlinkTarget(at path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return base.withMemoryRebound(to: CChar.self, capacity: ptr.count) { cPtr in
                readlink(path, cPtr, Int(PATH_MAX))
            }
        }
        guard length >= 0 else { return nil }
        return String(decoding: buffer[..<length], as: UTF8.self)
    }

    private static func isSymlinkBroken(at path: String) -> Bool {
        var targetStat = stat()
        return stat(path, &targetStat) != 0
    }

    public static func normalizePath(_ raw: String) -> String {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded == "/" { return "/" }
        var result = expanded
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func displayName(for path: String) -> String {
        if path == "/" { return "Macintosh HD (/)" }
        return (path as NSString).lastPathComponent
    }
}
