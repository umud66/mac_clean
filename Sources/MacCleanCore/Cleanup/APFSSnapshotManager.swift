import Foundation

public struct APFSSnapshot: Identifiable, Hashable, Sendable {
    public var id: String { uuid.isEmpty ? name : uuid }
    public let name: String
    public let uuid: String
    public let xid: String
    public let createdDateString: String
    public let purgeable: Bool
    public let isTimeMachine: Bool
    public let isSystemSealed: Bool
    /// Extracted date suffix for `tmutil deletelocalsnapshots <date>` (e.g. "2026-12-30-120000").
    public let timeMachineDateToken: String?

    public init(
        name: String,
        uuid: String = "",
        xid: String = "",
        createdDateString: String = "",
        purgeable: Bool = true,
        isTimeMachine: Bool = false,
        isSystemSealed: Bool = false,
        timeMachineDateToken: String? = nil
    ) {
        self.name = name
        self.uuid = uuid
        self.xid = xid
        self.createdDateString = createdDateString
        self.purgeable = purgeable
        self.isTimeMachine = isTimeMachine
        self.isSystemSealed = isSystemSealed
        self.timeMachineDateToken = timeMachineDateToken
    }

    public var canDelete: Bool {
        !isSystemSealed
    }
}

public struct APFSVolumeSpaceBreakdown: Sendable {
    public let volumeName: String
    public let totalBytes: UInt64
    public let strictFreeBytes: UInt64
    public let importantAvailableBytes: UInt64
    public let purgeableBytes: UInt64
    public let strictlyUsedBytes: UInt64

    public static func current(volumePath: String = "/") -> APFSVolumeSpaceBreakdown {
        let url = URL(fileURLWithPath: volumePath)
        let values = try? url.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ])
        let name = values?.volumeName ?? "Macintosh HD"
        let total = UInt64(max(0, values?.volumeTotalCapacity ?? 0))
        let strictFree = UInt64(max(0, values?.volumeAvailableCapacity ?? 0))
        let importantAvail = UInt64(max(Int64(strictFree), values?.volumeAvailableCapacityForImportantUsage ?? Int64(strictFree)))
        let purgeable = importantAvail > strictFree ? (importantAvail - strictFree) : 0
        let strictlyUsed = total > importantAvail ? (total - importantAvail) : 0

        return APFSVolumeSpaceBreakdown(
            volumeName: name,
            totalBytes: total,
            strictFreeBytes: strictFree,
            importantAvailableBytes: importantAvail,
            purgeableBytes: purgeable,
            strictlyUsedBytes: strictlyUsed
        )
    }
}

public enum APFSSnapshotError: LocalizedError {
    case commandFailed(String)
    case protectedSnapshot(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let detail):
            return "快照操作失败：\(detail)"
        case .protectedSnapshot(let name):
            return "系统当前启动使用的快照受保护，无法删除：\(name)"
        }
    }
}

/// Lists and safely deletes macOS APFS / Time Machine local snapshots.
public enum APFSSnapshotManager {
    /// Lists APFS local snapshots on the Data volume (read-only, no Root required).
    public static func listSnapshots() -> [APFSSnapshot] {
        var snapshots: [APFSSnapshot] = []
        var seenNames = Set<String>()

        // 1. Parse rich metadata from `diskutil apfs listSnapshots /System/Volumes/Data` (fallback `/`)
        for mount in ["/System/Volumes/Data", "/"] {
            if let output = runCommand("/usr/sbin/diskutil", args: ["apfs", "listSnapshots", mount]) {
                let parsed = parseDiskutilOutput(output)
                for snap in parsed where seenNames.insert(snap.name).inserted {
                    snapshots.append(snap)
                }
            }
        }

        // 2. Also query `tmutil listlocalsnapshots /` in case any Time Machine snapshots weren't listed
        if let tmOut = runCommand("/usr/bin/tmutil", args: ["listlocalsnapshots", "/"]) {
            for snap in parseTmutilOutput(tmOut) where seenNames.insert(snap.name).inserted {
                snapshots.append(snap)
            }
        }

        return snapshots.sorted { lhs, rhs in
            if lhs.isSystemSealed != rhs.isSystemSealed {
                return !lhs.isSystemSealed
            }
            return lhs.name > rhs.name
        }
    }

    /// Deletes the user-selected APFS snapshots using macOS native Administrator privilege escalation.
    public static func deleteSnapshots(_ snapshots: [APFSSnapshot]) throws -> [APFSSnapshot] {
        guard !snapshots.isEmpty else { return [] }
        for snap in snapshots where snap.isSystemSealed {
            throw APFSSnapshotError.protectedSnapshot(snap.name)
        }

        var commands: [String] = []
        for snap in snapshots {
            if let token = snap.timeMachineDateToken {
                commands.append("/usr/bin/tmutil deletelocalsnapshots \(PrivilegeHelper.shellQuote(token))")
            } else if !snap.uuid.isEmpty {
                commands.append("/usr/sbin/diskutil apfs deleteSnapshot /System/Volumes/Data -uuid \(PrivilegeHelper.shellQuote(snap.uuid))")
            } else if !snap.xid.isEmpty {
                commands.append("/usr/sbin/diskutil apfs deleteSnapshot /System/Volumes/Data -xid \(PrivilegeHelper.shellQuote(snap.xid))")
            }
        }

        guard !commands.isEmpty else { return [] }
        _ = try PrivilegeHelper.runPrivilegedShell(
            commands.joined(separator: " && "),
            prompt: "MacClean 需要管理员权限以删除 \(snapshots.count) 个 APFS 本地快照释放磁盘空间"
        )
        return snapshots
    }

    /// Asks macOS Time Machine to aggressively thin purgeable local snapshots (requires Root).
    public static func thinAllLocalSnapshots() throws {
        _ = try PrivilegeHelper.runPrivilegedShell(
            "/usr/bin/tmutil thinlocalsnapshots / 99999999999 4",
            prompt: "MacClean 需要管理员权限以请求系统释放全部可清除的 Time Machine 本地快照"
        )
    }

    // MARK: - Parsers (public for unit testing)

    public static func parseDiskutilOutput(_ output: String) -> [APFSSnapshot] {
        var results: [APFSSnapshot] = []
        var currentUUID = ""
        var currentName = ""
        var currentXID = ""
        var currentPurgeable = true

        func flush() {
            guard !currentName.isEmpty else { return }
            let isTM = currentName.hasPrefix("com.apple.TimeMachine.")
            let isSealed = currentName.hasPrefix("com.apple.os.update-")
            let token = extractTMDateToken(from: currentName)
            let displayDate = formatTMDate(token) ?? ""
            results.append(APFSSnapshot(
                name: currentName,
                uuid: currentUUID,
                xid: currentXID,
                createdDateString: displayDate,
                purgeable: currentPurgeable,
                isTimeMachine: isTM,
                isSystemSealed: isSealed,
                timeMachineDateToken: token
            ))
            currentUUID = ""
            currentName = ""
            currentXID = ""
            currentPurgeable = true
        }

        for rawLine in output.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("+-- ") || line.hasPrefix("|-- ") {
                flush()
                let parts = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                currentUUID = parts
                continue
            }
            if line.hasPrefix("|") {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if line.hasPrefix("Name:") {
                currentName = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("XID:") {
                currentXID = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Purgeable:") {
                let val = line.dropFirst(10).trimmingCharacters(in: .whitespaces).lowercased()
                currentPurgeable = (val == "yes" || val == "true")
            }
        }
        flush()
        return results
    }

    public static func parseTmutilOutput(_ output: String) -> [APFSSnapshot] {
        var results: [APFSSnapshot] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("com.apple.TimeMachine.") else { continue }
            let token = extractTMDateToken(from: line)
            results.append(APFSSnapshot(
                name: line,
                createdDateString: formatTMDate(token) ?? "",
                purgeable: true,
                isTimeMachine: true,
                isSystemSealed: false,
                timeMachineDateToken: token
            ))
        }
        return results
    }

    private static func extractTMDateToken(from name: String) -> String? {
        guard name.hasPrefix("com.apple.TimeMachine.") else { return nil }
        var body = String(name.dropFirst("com.apple.TimeMachine.".count))
        if body.hasSuffix(".local") {
            body = String(body.dropLast(".local".count))
        }
        return body.isEmpty ? nil : body
    }

    private static func formatTMDate(_ token: String?) -> String? {
        guard let token else { return nil }
        // Format "YYYY-MM-DD-HHMMSS" -> "YYYY-MM-DD HH:MM:SS"
        let parts = token.split(separator: "-")
        guard parts.count == 4, parts[3].count == 6 else { return token }
        let t = String(parts[3])
        let hh = t.prefix(2)
        let mm = t.dropFirst(2).prefix(2)
        let ss = t.dropFirst(4).prefix(2)
        return "\(parts[0])-\(parts[1])-\(parts[2]) \(hh):\(mm):\(ss)"
    }

    private static func runCommand(_ executable: String, args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
