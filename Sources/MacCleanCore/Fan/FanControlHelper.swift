import Darwin
import Foundation

public enum FanHelperError: LocalizedError {
    case helperNotRunning
    case socketFailed(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .helperNotRunning:
            return "风扇控制提权服务未启动"
        case .socketFailed(let msg):
            return "风扇控制通信失败：\(msg)"
        case .commandFailed(let msg):
            return "风扇转速设置失败：\(msg)"
        }
    }
}

/// Manages installation/uninstallation of the persistent system LaunchDaemon (so fan control works
/// without asking for a password on every launch or reboot) and the per-user Login Item.
public enum FanDaemonInstaller {
    public static let daemonLabel = "com.local.macclean.fandaemon"
    public static let daemonPlistPath = "/Library/LaunchDaemons/com.local.macclean.fandaemon.plist"
    public static let daemonSocketPath = "/var/run/macclean-fan.sock"
    public static let daemonSupportDir = "/Library/Application Support/MacClean"
    public static let daemonBinaryPath = "/Library/Application Support/MacClean/MacCleanFanDaemon"

    public static let loginAgentLabel = "com.local.macclean.login"
    public static var loginAgentPlistPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(loginAgentLabel).plist")
            .path
    }

    public static var isDaemonInstalled: Bool {
        FileManager.default.fileExists(atPath: daemonPlistPath)
    }

    public static var isDaemonRunning: Bool {
        FanHelperClient(socketPath: daemonSocketPath).isConnected
    }

    public static var isLoginItemEnabled: Bool {
        FileManager.default.fileExists(atPath: loginAgentPlistPath)
    }

    /// Installs the persistent root LaunchDaemon (prompts for Admin password ONCE).
    /// Copies the executable and `libMacCleanCore.dylib` into root-owned `/Library/Application Support/MacClean/`
    /// so moving the `.app` or rebooting never breaks the service.
    public static func installDaemon() throws {
        guard let executablePath = Bundle.main.executablePath ?? CommandLine.arguments.first else {
            throw PrivilegeError.executableNotFound
        }

        let execURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        let frameworksDylib = execURL.deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Frameworks/libMacCleanCore.dylib")
            .path
        let hasFrameworksDylib = FileManager.default.fileExists(atPath: frameworksDylib)

        let uid = getuid()
        let gid = getgid()

        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(daemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(daemonBinaryPath)</string>
                <string>--fan-helper</string>
                <string>--socket</string>
                <string>\(daemonSocketPath)</string>
                <string>--uid</string>
                <string>\(uid)</string>
                <string>--gid</string>
                <string>\(gid)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardErrorPath</key>
            <string>/var/log/macclean-fandaemon.log</string>
        </dict>
        </plist>
        """

        let tempPlist = FileManager.default.temporaryDirectory
            .appendingPathComponent("macclean-daemon-\(UUID().uuidString).plist")
            .path
        try plistContent.write(toFile: tempPlist, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: tempPlist) }

        let qSupport = PrivilegeHelper.shellQuote(daemonSupportDir)
        let qBin = PrivilegeHelper.shellQuote(daemonBinaryPath)
        let qExec = PrivilegeHelper.shellQuote(execURL.path)
        let qPlist = PrivilegeHelper.shellQuote(daemonPlistPath)
        let qTempPlist = PrivilegeHelper.shellQuote(tempPlist)
        let qLabel = PrivilegeHelper.shellQuote("system/\(daemonLabel)")

        var steps: [String] = [
            "/bin/launchctl bootout \(qLabel) >/dev/null 2>&1 || true",
            "/bin/mkdir -p \(qSupport)/Frameworks",
            "/bin/cp -f \(qExec) \(qBin)",
            "/bin/chmod 755 \(qBin)"
        ]

        if hasFrameworksDylib {
            let qSrcDylib = PrivilegeHelper.shellQuote(frameworksDylib)
            let qDstDylib = PrivilegeHelper.shellQuote("\(daemonSupportDir)/Frameworks/libMacCleanCore.dylib")
            steps.append("/bin/cp -f \(qSrcDylib) \(qDstDylib)")
            steps.append("/bin/chmod 755 \(qDstDylib)")
            // Adjust rpath so `/Library/Application Support/MacClean/MacCleanFanDaemon` finds its adjacent Frameworks/
            steps.append("/usr/bin/install_name_tool -add_rpath '@executable_path/Frameworks' \(qBin) >/dev/null 2>&1 || true")
            steps.append("/usr/bin/codesign --force --sign - \(qDstDylib) >/dev/null 2>&1 || true")
            steps.append("/usr/bin/codesign --force --sign - \(qBin) >/dev/null 2>&1 || true")
        }

        steps.append("/usr/sbin/chown -R root:wheel \(qSupport)")
        steps.append("/bin/cp -f \(qTempPlist) \(qPlist)")
        steps.append("/usr/sbin/chown root:wheel \(qPlist)")
        steps.append("/bin/chmod 644 \(qPlist)")
        steps.append("/bin/launchctl bootstrap system \(qPlist)")

        _ = try PrivilegeHelper.runPrivilegedShell(
            steps.joined(separator: " && "),
            prompt: "MacClean 将安装免密风扇温控后台服务（LaunchDaemon），安装后开机自启与调速无需再输入密码"
        )

        // Wait up to 3 seconds for launchd to start the daemon and bind the socket
        let client = FanHelperClient(socketPath: daemonSocketPath)
        for _ in 0..<60 {
            if client.isConnected { return }
            usleep(50_000)
        }
        throw FanHelperError.helperNotRunning
    }

    /// Cleanly stops and removes the LaunchDaemon and restores automatic fan control.
    public static func uninstallDaemon() throws {
        // Ask running daemon to restore Auto mode first
        _ = try? FanHelperClient(socketPath: daemonSocketPath).sendCommand("AUTO_ALL")

        let qLabel = PrivilegeHelper.shellQuote("system/\(daemonLabel)")
        let qPlist = PrivilegeHelper.shellQuote(daemonPlistPath)
        let qSupport = PrivilegeHelper.shellQuote(daemonSupportDir)
        let qSock = PrivilegeHelper.shellQuote(daemonSocketPath)

        let cmd = [
            "/bin/launchctl bootout \(qLabel) >/dev/null 2>&1 || true",
            "/bin/rm -f \(qPlist) \(qSock)",
            "/bin/rm -rf \(qSupport)"
        ].joined(separator: " && ")

        _ = try PrivilegeHelper.runPrivilegedShell(
            cmd,
            prompt: "MacClean 需要管理员权限以卸载风扇温控后台服务"
        )
    }

    /// Enables or disables Launch at Login via per-user LaunchAgent (works for ad-hoc signed `.app` bundles).
    public static func setLoginItem(enabled: Bool) throws {
        let fm = FileManager.default
        let plistPath = loginAgentPlistPath

        if !enabled {
            if fm.fileExists(atPath: plistPath) {
                try fm.removeItem(atPath: plistPath)
            }
            return
        }

        let appBundlePath = Bundle.main.bundlePath
        let programArgs: [String]
        if appBundlePath.hasSuffix(".app") {
            programArgs = ["/usr/bin/open", "-a", appBundlePath, "--args", "--background"]
        } else if let execPath = Bundle.main.executablePath ?? CommandLine.arguments.first {
            programArgs = [execPath, "--background"]
        } else {
            throw PrivilegeError.executableNotFound
        }

        let argsXML = programArgs
            .map { "        <string>\($0)</string>" }
            .joined(separator: "\n")

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(loginAgentLabel)</string>
            <key>ProgramArguments</key>
            <array>
        \(argsXML)
            </array>
            <key>RunAtLoad</key>
            <true/>
        </dict>
        </plist>
        """

        let dir = (plistPath as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try plist.write(toFile: plistPath, atomically: true, encoding: .utf8)
    }
}

/// Persistent root-privileged helper server launched by `MacClean --fan-helper`.
/// - When `parentPID > 0` (temporary session mode): automatically restores macOS Auto fan control if parent exits.
/// - When `parentPID == 0` (system LaunchDaemon mode): runs persistently across launches and logins.
public enum FanHelperServer {
    public static func run(
        socketPath: String,
        parentPID: pid_t,
        clientUID: uid_t,
        clientGID: gid_t,
        daemonize: Bool = false
    ) -> Int32 {
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)

        if daemonize {
            guard let executablePath = Bundle.main.executablePath ?? CommandLine.arguments.first else {
                fputs("FanHelper: executable path not found\n", stderr)
                return 1
            }

            unlink(socketPath)
            let logPath = "/tmp/macclean-fan-helper-\(clientUID).log"
            unlink(logPath)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = [
                "--fan-helper",
                "--socket", socketPath,
                "--parent-pid", String(parentPID),
                "--uid", String(clientUID),
                "--gid", String(clientGID)
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            FileManager.default.createFile(atPath: logPath, contents: nil)
            if let logHandle = FileHandle(forWritingAtPath: logPath) {
                process.standardError = logHandle
            } else {
                process.standardError = FileHandle.nullDevice
            }

            do {
                try process.run()
            } catch {
                fputs("FanHelper: failed to spawn daemon: \(error.localizedDescription)\n", stderr)
                return 1
            }

            let probeClient = FanHelperClient(socketPath: socketPath)
            for _ in 0..<80 {
                if probeClient.isConnected {
                    return 0
                }
                if !process.isRunning {
                    let logText = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
                    let detail = logText.trimmingCharacters(in: .whitespacesAndNewlines)
                    fputs(detail.isEmpty ? "FanHelper: daemon exited with code \(process.terminationStatus)\n" : "\(detail)\n", stderr)
                    return 1
                }
                usleep(50_000)
            }

            let logText = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
            let detail = logText.trimmingCharacters(in: .whitespacesAndNewlines)
            fputs(detail.isEmpty ? "FanHelper: timed out waiting for socket \(socketPath)\n" : "\(detail)\n", stderr)
            return 1
        }

        if parentPID > 0 {
            _ = setsid()
        }
        return runLoop(
            socketPath: socketPath,
            parentPID: parentPID,
            clientUID: clientUID,
            clientGID: clientGID
        )
    }

    private static func runLoop(
        socketPath: String,
        parentPID: pid_t,
        clientUID: uid_t,
        clientGID: gid_t
    ) -> Int32 {
        let smc: AppleSMC
        do {
            smc = try AppleSMC()
        } catch {
            fputs("FanHelper: failed to open AppleSMC: \(error.localizedDescription)\n", stderr)
            return 1
        }

        defer {
            smc.setAllAutoMode()
            unlink(socketPath)
        }

        unlink(socketPath)
        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            fputs("FanHelper: socket() failed: \(String(cString: strerror(errno)))\n", stderr)
            return 1
        }
        defer { close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            fputs("FanHelper: socket path too long\n", stderr)
            return 1
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() {
                raw[i] = b
            }
            raw[pathBytes.count] = 0
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(serverFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            fputs("FanHelper: bind() failed: \(String(cString: strerror(errno)))\n", stderr)
            return 1
        }

        _ = chown(socketPath, clientUID, clientGID)
        _ = chmod(socketPath, 0o600)

        guard listen(serverFD, 8) == 0 else {
            fputs("FanHelper: listen() failed: \(String(cString: strerror(errno)))\n", stderr)
            return 1
        }

        var shouldStop = false
        while !shouldStop {
            // Watchdog only applies in temporary per-session mode (`parentPID > 1`).
            if parentPID > 1 && kill(parentPID, 0) != 0 && errno == ESRCH {
                break
            }

            var pfd = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 1000)
            if ready <= 0 {
                continue
            }

            let clientFD = accept(serverFD, nil, nil)
            if clientFD < 0 { continue }
            defer { close(clientFD) }

            var buffer = [UInt8](repeating: 0, count: 512)
            let n = read(clientFD, &buffer, buffer.count - 1)
            guard n > 0 else { continue }

            let commandLine = String(decoding: buffer[..<n], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let response = handleCommand(commandLine, smc: smc, shouldStop: &shouldStop)
            let respBytes = Array((response + "\n").utf8)
            _ = write(clientFD, respBytes, respBytes.count)
        }

        return 0
    }

    private static func handleCommand(_ line: String, smc: AppleSMC, shouldStop: inout Bool) -> String {
        let parts = line.split(separator: " ").map(String.init)
        guard let cmd = parts.first else { return "ERR empty" }

        switch cmd {
        case "PING":
            return "OK PONG"
        case "SET":
            guard parts.count == 3,
                  let fanIndex = Int(parts[1]),
                  let rpm = Double(parts[2]) else {
                return "ERR invalid SET arguments"
            }
            do {
                try smc.setManualRPM(fanIndex: fanIndex, rpm: rpm)
                return "OK"
            } catch {
                return "ERR \(error.localizedDescription)"
            }
        case "AUTO":
            guard parts.count == 2, let fanIndex = Int(parts[1]) else {
                return "ERR invalid AUTO arguments"
            }
            do {
                try smc.setAutoMode(fanIndex: fanIndex)
                return "OK"
            } catch {
                return "ERR \(error.localizedDescription)"
            }
        case "AUTO_ALL":
            smc.setAllAutoMode()
            return "OK"
        case "QUIT":
            smc.setAllAutoMode()
            shouldStop = true
            return "OK"
        default:
            return "ERR unknown command \(cmd)"
        }
    }
}

/// Client used by the MacClean GUI to talk to either:
/// 1. The persistent LaunchDaemon (`/var/run/macclean-fan.sock`) — zero password prompts!
/// 2. Or the temporary per-session root helper (`/tmp/macclean-fan-<uid>-<pid>.sock`).
public final class FanHelperClient: @unchecked Sendable {
    public let sessionSocketPath: String
    private let explicitSocketPath: String?

    public init(socketPath: String? = nil) {
        self.explicitSocketPath = socketPath
        let uid = getuid()
        let pid = getpid()
        self.sessionSocketPath = "/tmp/macclean-fan-\(uid)-\(pid).sock"
    }

    /// Prefers the persistent LaunchDaemon socket if available; otherwise uses the session socket.
    public var activeSocketPath: String {
        if let explicitSocketPath { return explicitSocketPath }
        if pingSocket(FanDaemonInstaller.daemonSocketPath) {
            return FanDaemonInstaller.daemonSocketPath
        }
        return sessionSocketPath
    }

    public var isUsingPersistentDaemon: Bool {
        explicitSocketPath == nil && pingSocket(FanDaemonInstaller.daemonSocketPath)
    }

    public var isConnected: Bool {
        if let explicitSocketPath {
            return pingSocket(explicitSocketPath)
        }
        return pingSocket(FanDaemonInstaller.daemonSocketPath) || pingSocket(sessionSocketPath)
    }

    /// Ensures a root fan helper is reachable. If the persistent LaunchDaemon is running,
    /// returns immediately with ZERO password prompt!
    public func ensureStarted() throws {
        if isConnected { return }

        guard let executablePath = Bundle.main.executablePath ?? CommandLine.arguments.first else {
            throw PrivilegeError.executableNotFound
        }

        let pid = getpid()
        let uid = getuid()
        let gid = getgid()

        let cmd = """
        \(PrivilegeHelper.shellQuote(executablePath)) --fan-helper --daemonize --socket \(PrivilegeHelper.shellQuote(sessionSocketPath)) --parent-pid \(pid) --uid \(uid) --gid \(gid)
        """

        _ = try PrivilegeHelper.runPrivilegedShell(
            cmd,
            prompt: "MacClean 需要管理员权限以控制 Mac 风扇转速（可在风扇页面安装「免密后台服务」实现开机自启免密码）"
        )

        for _ in 0..<20 {
            if isConnected { return }
            usleep(50_000)
        }

        throw FanHelperError.helperNotRunning
    }

    public func setManualRPM(fanIndex: Int, rpm: Double) throws {
        let resp = try sendCommand("SET \(fanIndex) \(Int(rpm.rounded()))")
        guard resp.hasPrefix("OK") else {
            throw FanHelperError.commandFailed(resp)
        }
    }

    public func setAutoMode(fanIndex: Int) throws {
        let resp = try sendCommand("AUTO \(fanIndex)")
        guard resp.hasPrefix("OK") else {
            throw FanHelperError.commandFailed(resp)
        }
    }

    /// Restores Auto mode on app termination.
    /// - If using persistent LaunchDaemon: sends `AUTO_ALL` (keeps daemon alive for next launch).
    /// - If using temporary session helper: sends `QUIT` (restores Auto mode and exits helper).
    public func restoreAutoOnShutdown() {
        if isUsingPersistentDaemon {
            _ = try? sendCommand("AUTO_ALL", to: FanDaemonInstaller.daemonSocketPath)
        } else if pingSocket(sessionSocketPath) {
            _ = try? sendCommand("QUIT", to: sessionSocketPath)
        }
    }

    @discardableResult
    public func sendCommand(_ command: String) throws -> String {
        try sendCommand(command, to: activeSocketPath)
    }

    @discardableResult
    public func sendCommand(_ command: String, to targetSocket: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw FanHelperError.socketFailed("socket() failed")
        }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(targetSocket.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() {
                raw[i] = b
            }
            raw[pathBytes.count] = 0
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            throw FanHelperError.helperNotRunning
        }

        let bytes = Array((command + "\n").utf8)
        _ = write(fd, bytes, bytes.count)

        var buffer = [UInt8](repeating: 0, count: 512)
        let n = read(fd, &buffer, buffer.count - 1)
        guard n > 0 else {
            throw FanHelperError.socketFailed("empty response")
        }

        return String(decoding: buffer[..<n], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pingSocket(_ path: String) -> Bool {
        (try? sendCommand("PING", to: path)) == "OK PONG"
    }
}
