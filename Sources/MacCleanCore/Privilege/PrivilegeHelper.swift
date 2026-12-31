import Foundation

public enum PrivilegeError: LocalizedError {
    case userCancelled
    case executionFailed(String)
    case executableNotFound
    case outputReadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .userCancelled:
            return "已取消管理员授权"
        case .executionFailed(let message):
            return "管理员操作失败：\(message)"
        case .executableNotFound:
            return "找不到 MacClean 可执行文件路径"
        case .outputReadFailed(let message):
            return "读取提权扫描结果失败：\(message)"
        }
    }
}

public enum PrivilegeHelper {
    /// Safely wraps a string in POSIX single quotes for `/bin/sh`.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes a string for embedding inside an AppleScript double-quoted literal.
    private static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Runs a shell command with macOS native Administrator/Root prompt (Touch ID / Password dialog).
    @discardableResult
    public static func runPrivilegedShell(_ command: String, prompt: String) throws -> String {
        let escapedCommand = appleScriptEscape(command)
        let escapedPrompt = appleScriptEscape(prompt)
        let script = """
        do shell script "\(escapedCommand)" with prompt "\(escapedPrompt)" with administrator privileges
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            if stderr.contains("-128") || stderr.localizedCaseInsensitiveContains("User canceled") {
                throw PrivilegeError.userCancelled
            }
            throw PrivilegeError.executionFailed(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return stdout
    }

    /// Runs MacClean itself in headless `--privileged-scan` mode as root and decodes the JSON result.
    public static func scanAsRoot(
        path: String,
        options: ScanOptions
    ) throws -> ScanResult {
        guard let executablePath = Bundle.main.executablePath ?? CommandLine.arguments.first else {
            throw PrivilegeError.executableNotFound
        }

        let normalized = DiskScanner.normalizePath(path)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("macclean-root-scan-\(UUID().uuidString).json")
            .path

        defer {
            try? FileManager.default.removeItem(atPath: tempFile)
        }

        var args: [String] = [
            shellQuote(executablePath),
            "--privileged-scan",
            shellQuote(normalized),
            "--output",
            shellQuote(tempFile)
        ]
        if !options.stayOnSameVolume {
            args.append("--cross-volume")
        }
        if !options.deduplicateHardlinks {
            args.append("--no-hardlink-dedup")
        }
        if !options.useAllocatedSize {
            args.append("--logical-size")
        }

        // Make sure the current user can read and remove the output temp file after root writes it.
        let uid = getuid()
        let gid = getgid()
        let cmd = "\(args.joined(separator: " ")) && /usr/sbin/chown \(uid):\(gid) \(shellQuote(tempFile))"

        _ = try runPrivilegedShell(
            cmd,
            prompt: "MacClean 需要管理员权限以扫描受保护目录：\(normalized)"
        )

        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: tempFile))
            return try JSONDecoder().decode(ScanResult.self, from: data)
        } catch {
            throw PrivilegeError.outputReadFailed(error.localizedDescription)
        }
    }
}
