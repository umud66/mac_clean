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

/// High-performance parallel POSIX disk scanner with:
/// - Strict symlink non-traversal (`lstat` + `readlink`)
/// - Thread-safe hardlink deduplication via `(st_dev, st_ino)` (lock only taken when `st_nlink > 1`)
/// - Cross-volume mount-point and macOS firmlink double-count protection
/// - Multi-core parallel scanning of top-level subdirectories on Apple Silicon
/// - Permission-denied directory tracking for on-demand Root rescanning
public final class DiskScanner: @unchecked Sendable {
    private struct InodeKey: Hashable {
        let device: Int32
        let inode: UInt64
    }

    private final class SharedScanState: @unchecked Sendable {
        private var hardlinkLock = os_unfair_lock()
        private var seenHardlinks = Set<InodeKey>()

        private var progressLock = os_unfair_lock()
        private var scannedItems: Int = 0
        private var scannedBytes: UInt64 = 0
        private var permissionDeniedCount: Int = 0
        private var lastProgressTime: CFAbsoluteTime

        init(startTime: CFAbsoluteTime) {
            self.lastProgressTime = startTime
        }

        /// Returns `true` if this inode was already seen (i.e. duplicate hardlink).
        func markHardlinkAndCheckDuplicate(device: Int32, inode: UInt64) -> Bool {
            os_unfair_lock_lock(&hardlinkLock)
            let inserted = seenHardlinks.insert(InodeKey(device: device, inode: inode)).inserted
            os_unfair_lock_unlock(&hardlinkLock)
            return !inserted
        }

        func reportBatch(
            itemsDelta: Int,
            bytesDelta: UInt64,
            deniedDelta: Int,
            currentPath: String,
            onProgress: (@Sendable (ScanProgress) -> Void)?
        ) {
            os_unfair_lock_lock(&progressLock)
            scannedItems += itemsDelta
            scannedBytes &+= bytesDelta
            permissionDeniedCount += deniedDelta

            var progressToEmit: ScanProgress?
            if onProgress != nil {
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastProgressTime >= 0.15 {
                    lastProgressTime = now
                    progressToEmit = ScanProgress(
                        scannedItems: scannedItems,
                        scannedBytes: scannedBytes,
                        currentPath: currentPath,
                        permissionDeniedCount: permissionDeniedCount
                    )
                }
            }
            os_unfair_lock_unlock(&progressLock)

            if let progressToEmit, let onProgress {
                onProgress(progressToEmit)
            }
        }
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
        let shared = SharedScanState(startTime: startTime)
        var stats = ScanStats(scannedAsRoot: geteuid() == 0)

        let mode = rootStat.st_mode & S_IFMT
        let rootNode: FileNode
        if mode == S_IFDIR {
            rootNode = try scanRootDirectoryParallel(
                path: normalizedPath,
                name: Self.displayName(for: normalizedPath),
                st: rootStat,
                rootDeviceID: rootDeviceID,
                options: options,
                shared: shared,
                stats: &stats,
                isCancelled: isCancelled,
                onProgress: onProgress
            )
        } else {
            rootNode = try scanEntry(
                path: normalizedPath,
                name: Self.displayName(for: normalizedPath),
                st: rootStat,
                rootDeviceID: rootDeviceID,
                isRoot: true,
                options: options,
                shared: shared,
                stats: &stats,
                isCancelled: isCancelled,
                onProgress: onProgress
            )
        }

        stats.durationSeconds = CFAbsoluteTimeGetCurrent() - startTime
        stats.totalAllocatedBytes = rootNode.allocatedSize
        stats.totalLogicalBytes = rootNode.logicalSize

        return ScanResult(root: rootNode, stats: stats)
    }

    /// Reads the root directory entries and scans subdirectories in parallel across CPU cores.
    private func scanRootDirectoryParallel(
        path: String,
        name: String,
        st: stat,
        rootDeviceID: Int32,
        options: ScanOptions,
        shared: SharedScanState,
        stats: inout ScanStats,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: (@Sendable (ScanProgress) -> Void)?
    ) throws -> FileNode {
        let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        let inode = UInt64(st.st_ino)
        let dev = st.st_dev

        guard let dir = opendir(path) else {
            let err = errno
            let denied = (err == EACCES || err == EPERM)
            if denied { stats.permissionDeniedCount += 1 }
            stats.scannedItems += 1
            return FileNode(
                name: name,
                path: path,
                kind: .directory,
                isPermissionDenied: denied,
                inode: inode,
                deviceID: dev,
                modificationDate: modDate
            )
        }

        var rawEntries: [(name: String, childPath: String, st: stat?)] = []
        while let entryPtr = readdir(dir) {
            let entryName = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cStr in
                    String(cString: cStr)
                }
            }
            if entryName == "." || entryName == ".." { continue }
            let childPath = path == "/" ? "/\(entryName)" : "\(path)/\(entryName)"
            var childStat = stat()
            if lstat(childPath, &childStat) == 0 {
                rawEntries.append((entryName, childPath, childStat))
            } else {
                let err = errno
                if err == EACCES || err == EPERM {
                    rawEntries.append((entryName, childPath, nil))
                }
            }
        }
        closedir(dir)

        if isCancelled() { throw DiskScannerError.cancelled }

        let count = rawEntries.count
        final class ParallelResultBox: @unchecked Sendable {
            private var lock = os_unfair_lock()
            var nodes: [FileNode?]
            var statsList: [ScanStats]
            var wasCancelled = false

            init(count: Int, scannedAsRoot: Bool) {
                self.nodes = [FileNode?](repeating: nil, count: count)
                self.statsList = [ScanStats](repeating: ScanStats(scannedAsRoot: scannedAsRoot), count: count)
            }

            func setResult(at index: Int, node: FileNode?, stats: ScanStats) {
                os_unfair_lock_lock(&lock)
                nodes[index] = node
                statsList[index] = stats
                os_unfair_lock_unlock(&lock)
            }

            func markCancelled() {
                os_unfair_lock_lock(&lock)
                wasCancelled = true
                os_unfair_lock_unlock(&lock)
            }
        }

        let box = ParallelResultBox(count: count, scannedAsRoot: stats.scannedAsRoot)
        let scannedAsRoot = stats.scannedAsRoot

        // Cap concurrency to avoid overwhelming the filesystem with too many open descriptors
        let useParallel = count >= 2
        if useParallel {
            let semaphore = DispatchSemaphore(value: min(6, max(2, ProcessInfo.processInfo.activeProcessorCount)))
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.local.macclean.scanner", qos: .userInitiated, attributes: .concurrent)

            for idx in 0..<count {
                let entryName = rawEntries[idx].name
                let entryPath = rawEntries[idx].childPath
                let entryStat = rawEntries[idx].st
                semaphore.wait()
                group.enter()
                queue.async {
                    defer {
                        semaphore.signal()
                        group.leave()
                    }
                    if isCancelled() {
                        box.markCancelled()
                        return
                    }
                    var localStats = ScanStats(scannedAsRoot: scannedAsRoot)
                    if let childStat = entryStat {
                        do {
                            let node = try self.scanEntry(
                                path: entryPath,
                                name: entryName,
                                st: childStat,
                                rootDeviceID: rootDeviceID,
                                isRoot: false,
                                options: options,
                                shared: shared,
                                stats: &localStats,
                                isCancelled: isCancelled,
                                onProgress: onProgress
                            )
                            box.setResult(at: idx, node: node, stats: localStats)
                        } catch DiskScannerError.cancelled {
                            box.markCancelled()
                        } catch {
                            box.setResult(at: idx, node: nil, stats: localStats)
                        }
                    } else {
                        localStats.permissionDeniedCount += 1
                        localStats.scannedItems += 1
                        let deniedNode = FileNode(
                            name: entryName,
                            path: entryPath,
                            kind: .directory,
                            isPermissionDenied: true
                        )
                        box.setResult(at: idx, node: deniedNode, stats: localStats)
                    }
                }
            }
            group.wait()
        } else {
            for idx in 0..<count {
                let entry = rawEntries[idx]
                var localStats = ScanStats(scannedAsRoot: scannedAsRoot)
                if let childStat = entry.st {
                    let node = try scanEntry(
                        path: entry.childPath,
                        name: entry.name,
                        st: childStat,
                        rootDeviceID: rootDeviceID,
                        isRoot: false,
                        options: options,
                        shared: shared,
                        stats: &localStats,
                        isCancelled: isCancelled,
                        onProgress: onProgress
                    )
                    box.setResult(at: idx, node: node, stats: localStats)
                } else {
                    localStats.permissionDeniedCount += 1
                    localStats.scannedItems += 1
                    box.setResult(
                        at: idx,
                        node: FileNode(
                            name: entry.name,
                            path: entry.childPath,
                            kind: .directory,
                            isPermissionDenied: true
                        ),
                        stats: localStats
                    )
                }
            }
        }

        if box.wasCancelled || isCancelled() {
            throw DiskScannerError.cancelled
        }

        var children: [FileNode] = []
        children.reserveCapacity(count)
        var totalAllocated: UInt64 = 0
        var totalLogical: UInt64 = 0
        var totalItems = 1

        for idx in 0..<count {
            let ws = box.statsList[idx]
            stats.scannedItems += ws.scannedItems
            stats.symlinkCount += ws.symlinkCount
            stats.brokenSymlinkCount += ws.brokenSymlinkCount
            stats.hardlinkDuplicateCount += ws.hardlinkDuplicateCount
            stats.permissionDeniedCount += ws.permissionDeniedCount
            stats.mountPointSkippedCount += ws.mountPointSkippedCount

            if let child = box.nodes[idx] {
                children.append(child)
                totalAllocated &+= child.allocatedSize
                totalLogical &+= child.logicalSize
                totalItems += child.itemCount
            }
        }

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

    private func scanEntry(
        path: String,
        name: String,
        st: stat,
        rootDeviceID: Int32,
        isRoot: Bool,
        options: ScanOptions,
        shared: SharedScanState,
        stats: inout ScanStats,
        isCancelled: () -> Bool,
        onProgress: (@Sendable (ScanProgress) -> Void)?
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
            if !isRoot {
                if (options.stayOnSameVolume && dev != rootDeviceID) || Self.excludedRootPaths.contains(path) {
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
            var batchItems = 0
            var batchBytes: UInt64 = 0
            var batchDenied = 0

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
                        batchDenied += 1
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
                    shared: shared,
                    stats: &stats,
                    isCancelled: isCancelled,
                    onProgress: onProgress
                )

                children.append(childNode)
                totalAllocated &+= childNode.allocatedSize
                totalLogical &+= childNode.logicalSize
                totalItems += childNode.itemCount

                if !childNode.isDirectory {
                    batchItems += 1
                    batchBytes &+= childNode.allocatedSize
                }
                if batchItems >= 64 {
                    shared.reportBatch(
                        itemsDelta: batchItems,
                        bytesDelta: batchBytes,
                        deniedDelta: batchDenied,
                        currentPath: childPath,
                        onProgress: onProgress
                    )
                    batchItems = 0
                    batchBytes = 0
                    batchDenied = 0
                }
            }

            if batchItems > 0 || batchDenied > 0 {
                shared.reportBatch(
                    itemsDelta: batchItems + 1,
                    bytesDelta: batchBytes,
                    deniedDelta: batchDenied,
                    currentPath: path,
                    onProgress: onProgress
                )
            }

            if children.count > 1 {
                if options.useAllocatedSize {
                    children.sort { $0.allocatedSize > $1.allocatedSize }
                } else {
                    children.sort { $0.logicalSize > $1.logicalSize }
                }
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
            if shared.markHardlinkAndCheckDuplicate(device: dev, inode: inode) {
                isHardlinkDup = true
                allocSize = 0
                logicalSize = 0
                stats.hardlinkDuplicateCount += 1
            }
        }

        stats.scannedItems += 1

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
