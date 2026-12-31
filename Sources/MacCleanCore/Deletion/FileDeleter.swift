import Darwin
import Foundation

public enum DeletionMode: Sendable {
    case moveToTrash
    case permanentDelete
}

public enum DeletionOutcome: Sendable {
    case succeeded(deletedPaths: [String])
    case needsElevation(deletedPaths: [String], restrictedPaths: [String])
}

public enum FileDeleterError: LocalizedError {
    case protectedPath(String)
    case deletionFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .protectedPath(let path):
            return "为防止系统损坏，禁止删除受保护路径：\(path)"
        case .deletionFailed(let path, let reason):
            return "删除失败 (\(path))：\(reason)"
        }
    }
}

/// Safe file/folder/symlink deletion service with:
/// - Critical system path guardrails
/// - Strict symlink-safe deletion (never deletes symlink target)
/// - Move to Trash by default, with optional Permanent Delete
/// - On-demand Root privilege escalation when permission is denied
public enum FileDeleter {
    private static let protectedSystemPaths: Set<String> = [
        "/",
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/var",
        "/private",
        "/private/var",
        "/private/etc",
        "/Applications",
        "/Library",
        "/Users",
        "/Volumes",
        "/dev"
    ]

    private static let homeDirectoryNormalized: String = DiskScanner.normalizePath(
        FileManager.default.homeDirectoryForCurrentUser.path
    )

    public static func isProtectedPath(_ rawPath: String) -> Bool {
        if protectedSystemPaths.contains(rawPath) || rawPath == homeDirectoryNormalized {
            return true
        }
        let path = DiskScanner.normalizePath(rawPath)
        return protectedSystemPaths.contains(path) || path == homeDirectoryNormalized
    }

    public static func delete(
        paths: [String],
        mode: DeletionMode,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) throws -> DeletionOutcome {
        let normalizedPaths = paths.map { DiskScanner.normalizePath($0) }
        for path in normalizedPaths {
            if isProtectedPath(path) {
                throw FileDeleterError.protectedPath(path)
            }
        }

        let total = normalizedPaths.count
        var deleted: [String] = []
        var restricted: [String] = []
        var lastEmit = CFAbsoluteTimeGetCurrent()

        for (index, path) in normalizedPaths.enumerated() {
            if let onProgress {
                let now = CFAbsoluteTimeGetCurrent()
                if index == 0 || index == total - 1 || now - lastEmit >= 0.08 {
                    lastEmit = now
                    onProgress(index + 1, total, (path as NSString).lastPathComponent)
                }
            }

            var st = stat()
            guard lstat(path, &st) == 0 else {
                // Already gone
                if errno == ENOENT {
                    deleted.append(path)
                    continue
                }
                if errno == EACCES || errno == EPERM {
                    restricted.append(path)
                    continue
                }
                throw FileDeleterError.deletionFailed(path, String(cString: strerror(errno)))
            }

            let isSymlink = (st.st_mode & S_IFMT) == S_IFLNK

            do {
                switch mode {
                case .moveToTrash:
                    // FileManager.trashItem moves symlinks themselves (does not follow them).
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                case .permanentDelete:
                    if isSymlink {
                        // Explicitly unlink symlink so target is guaranteed untouched.
                        if unlink(path) != 0 {
                            let err = errno
                            if err == EACCES || err == EPERM {
                                restricted.append(path)
                                continue
                            }
                            throw FileDeleterError.deletionFailed(path, String(cString: strerror(err)))
                        }
                    } else {
                        try FileManager.default.removeItem(atPath: path)
                    }
                }
                deleted.append(path)
            } catch let error as NSError {
                if isPermissionError(error) {
                    restricted.append(path)
                } else {
                    throw FileDeleterError.deletionFailed(path, error.localizedDescription)
                }
            }
        }

        if !restricted.isEmpty {
            return .needsElevation(deletedPaths: deleted, restrictedPaths: restricted)
        }
        return .succeeded(deletedPaths: deleted)
    }

    /// Deletes restricted paths using macOS native Administrator/Root privilege escalation.
    /// Symlinks are always unlinked safely without touching their targets.
    public static func deleteAsRoot(paths: [String], mode: DeletionMode) throws -> [String] {
        let normalizedPaths = paths.map { DiskScanner.normalizePath($0) }
        for path in normalizedPaths {
            if isProtectedPath(path) {
                throw FileDeleterError.protectedPath(path)
            }
        }
        guard !normalizedPaths.isEmpty else { return [] }

        let trashDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash")
            .path
        let uid = getuid()
        let gid = getgid()

        var commands: [String] = []
        for path in normalizedPaths {
            let quoted = PrivilegeHelper.shellQuote(path)
            switch mode {
            case .permanentDelete:
                // `rm -rf -- <path>` removes a symlink itself without following it.
                commands.append("/bin/rm -rf -- \(quoted)")
            case .moveToTrash:
                let baseName = (path as NSString).lastPathComponent
                let stamp = Int(Date().timeIntervalSince1970)
                let dest = "\(trashDir)/\(baseName)"
                let fallbackDest = "\(trashDir)/\(baseName)-\(stamp)-\(UUID().uuidString.prefix(6))"
                let qTrash = PrivilegeHelper.shellQuote(trashDir)
                let qDest = PrivilegeHelper.shellQuote(dest)
                let qFallback = PrivilegeHelper.shellQuote(fallbackDest)
                // Move to user's Trash without overwriting existing items, then restore ownership
                let moveCmd = """
                /bin/mkdir -p \(qTrash) && if [ -e \(qDest) ] || [ -L \(qDest) ]; then /bin/mv -f -- \(quoted) \(qFallback) && /usr/sbin/chown -hR \(uid):\(gid) \(qFallback); else /bin/mv -f -- \(quoted) \(qDest) && /usr/sbin/chown -hR \(uid):\(gid) \(qDest); fi
                """
                commands.append(moveCmd)
            }
        }

        let fullCommand = commands.joined(separator: " && ")
        let actionLabel = mode == .moveToTrash ? "移至废纸篓" : "永久删除"
        _ = try PrivilegeHelper.runPrivilegedShell(
            fullCommand,
            prompt: "MacClean 需要管理员权限以\(actionLabel) \(normalizedPaths.count) 个受保护项目"
        )

        return normalizedPaths
    }

    private static func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain {
            if error.code == NSFileWriteNoPermissionError ||
                error.code == NSFileReadNoPermissionError ||
                error.code == 513 || error.code == 257 {
                return true
            }
        }
        if error.domain == NSPOSIXErrorDomain {
            if error.code == Int(EACCES) || error.code == Int(EPERM) {
                return true
            }
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}
