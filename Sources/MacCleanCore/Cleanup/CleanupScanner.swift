import Darwin
import Foundation

/// Evaluates declarative `CleanupRule` path/glob patterns safely using `DiskScanner`
/// (symlink-safe, hardlink-deduped, protected-path filtered).
public final class CleanupScanner: @unchecked Sendable {
    public init() {}

    /// Expands a tilde path with optional `*` wildcards in path segments using POSIX `glob()`.
    /// Never follows symlinks into directories; filters out protected system paths.
    public static func expandPattern(_ rawPattern: String) -> [String] {
        let expanded = (rawPattern as NSString).expandingTildeInPath

        if !expanded.contains("*") && !expanded.contains("?") {
            var st = stat()
            guard lstat(expanded, &st) == 0 else { return [] }
            let normalized = DiskScanner.normalizePath(expanded)
            return FileDeleter.isProtectedPath(normalized) ? [] : [normalized]
        }

        var globResult = glob_t()
        let flags = GLOB_NOSORT | GLOB_BRACE
        let status = glob(expanded, flags, nil, &globResult)
        defer { globfree(&globResult) }

        guard status == 0, let pathv = globResult.gl_pathv else {
            return []
        }

        var matches: [String] = []
        let count = Int(globResult.gl_matchc)
        matches.reserveCapacity(count)

        for i in 0..<count {
            if let cStr = pathv[i] {
                let path = DiskScanner.normalizePath(String(cString: cStr))
                if !FileDeleter.isProtectedPath(path) {
                    matches.append(path)
                }
            }
        }
        return matches
    }

    /// Scans all provided rules concurrently and returns non-empty matches sorted by size descending.
    public func scan(
        rules: [CleanupRule] = CleanupRule.builtInRules,
        options: ScanOptions = ScanOptions(),
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onRuleCompleted: (@Sendable (Int, Int, String) -> Void)? = nil
    ) -> [CleanupRuleMatch] {
        let total = rules.count
        let scanner = DiskScanner()

        final class ResultBox: @unchecked Sendable {
            private var lock = os_unfair_lock()
            var matches: [CleanupRuleMatch] = []
            var completedCount: Int = 0

            func append(_ match: CleanupRuleMatch?, ruleName: String, total: Int, onRuleCompleted: (@Sendable (Int, Int, String) -> Void)?) {
                os_unfair_lock_lock(&lock)
                if let match {
                    matches.append(match)
                }
                completedCount += 1
                let done = completedCount
                os_unfair_lock_unlock(&lock)
                onRuleCompleted?(done, total, ruleName)
            }
        }

        let box = ResultBox()
        let group = DispatchGroup()
        let semaphore = DispatchSemaphore(value: min(6, max(2, ProcessInfo.processInfo.activeProcessorCount)))
        let queue = DispatchQueue(label: "com.local.macclean.cleanup", qos: .userInitiated, attributes: .concurrent)

        for rule in rules {
            semaphore.wait()
            group.enter()
            queue.async {
                defer {
                    semaphore.signal()
                    group.leave()
                }
                if isCancelled() { return }

                var uniquePaths = Set<String>()
                var orderedPaths: [String] = []
                for pattern in rule.patterns {
                    for path in Self.expandPattern(pattern) {
                        if uniquePaths.insert(path).inserted {
                            orderedPaths.append(path)
                        }
                    }
                }

                guard !orderedPaths.isEmpty else {
                    box.append(nil, ruleName: rule.name, total: total, onRuleCompleted: onRuleCompleted)
                    return
                }

                var totalBytes: UInt64 = 0
                var totalItems = 0
                var deniedCount = 0

                for path in orderedPaths {
                    if isCancelled() { return }
                    if let res = try? scanner.scan(path: path, options: options, isCancelled: isCancelled) {
                        totalBytes &+= res.root.displaySize(useAllocated: options.useAllocatedSize)
                        totalItems += res.root.itemCount
                        deniedCount += res.stats.permissionDeniedCount
                    }
                }

                // Derive best directory path to jump into Space Lens
                let inspectPath = Self.deriveInspectDirectory(for: rule, matchedPaths: orderedPaths)
                let match: CleanupRuleMatch? = (totalBytes > 0 || deniedCount > 0)
                    ? CleanupRuleMatch(
                        rule: rule,
                        matchedPaths: orderedPaths,
                        totalBytes: totalBytes,
                        itemCount: totalItems,
                        permissionDeniedCount: deniedCount,
                        primaryInspectPath: inspectPath
                    )
                    : nil

                box.append(match, ruleName: rule.name, total: total, onRuleCompleted: onRuleCompleted)
            }
        }

        group.wait()
        return box.matches.sorted { $0.totalBytes > $1.totalBytes }
    }

    private static func deriveInspectDirectory(for rule: CleanupRule, matchedPaths: [String]) -> String? {
        if let firstPattern = rule.patterns.first {
            let expanded = (firstPattern as NSString).expandingTildeInPath
            if expanded.hasSuffix("/*") {
                let parent = String(expanded.dropLast(2))
                if FileManager.default.fileExists(atPath: parent) {
                    return parent
                }
            }
        }
        guard let first = matchedPaths.first else { return nil }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: first, isDirectory: &isDir), isDir.boolValue {
            return first
        }
        return (first as NSString).deletingLastPathComponent
    }
}
