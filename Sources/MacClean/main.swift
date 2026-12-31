import Foundation
import MacCleanCore

// 1. Headless CLI mode for privileged disk scanning invoked via PrivilegeHelper.scanAsRoot(...)
if let scanFlagIndex = CommandLine.arguments.firstIndex(of: "--privileged-scan"),
   scanFlagIndex + 1 < CommandLine.arguments.count {
    let targetPath = CommandLine.arguments[scanFlagIndex + 1]
    var outputPath: String?
    if let outIdx = CommandLine.arguments.firstIndex(of: "--output"),
       outIdx + 1 < CommandLine.arguments.count {
        outputPath = CommandLine.arguments[outIdx + 1]
    }

    let options = ScanOptions(
        stayOnSameVolume: !CommandLine.arguments.contains("--cross-volume"),
        deduplicateHardlinks: !CommandLine.arguments.contains("--no-hardlink-dedup"),
        useAllocatedSize: !CommandLine.arguments.contains("--logical-size")
    )

    do {
        let result = try DiskScanner().scan(path: targetPath, options: options)
        let data = try JSONEncoder().encode(result)
        if let outputPath {
            try data.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        } else {
            FileHandle.standardOutput.write(data)
        }
        exit(0)
    } catch {
        let msg = "MacClean privileged scan error: \(error.localizedDescription)\n"
        if let errData = msg.data(using: .utf8) {
            FileHandle.standardError.write(errData)
        }
        exit(1)
    }
}

// 2. Headless root helper daemon for SMC fan speed control (auto-restores Auto mode when parent exits)
if CommandLine.arguments.contains("--fan-helper") {
    func argValue(_ flag: String) -> String? {
        guard let idx = CommandLine.arguments.firstIndex(of: flag),
              idx + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[idx + 1]
    }

    guard let socketPath = argValue("--socket"),
          let uidStr = argValue("--uid"), let uid = uid_t(uidStr),
          let gidStr = argValue("--gid"), let gid = gid_t(gidStr) else {
        fputs("MacClean fan-helper: missing required arguments\n", stderr)
        exit(1)
    }

    // `--parent-pid` is optional: omitted when running as persistent system LaunchDaemon (0 = no watchdog exit).
    let parentPID: pid_t = argValue("--parent-pid").flatMap { pid_t($0) } ?? 0
    let daemonize = CommandLine.arguments.contains("--daemonize")
    let code = FanHelperServer.run(
        socketPath: socketPath,
        parentPID: parentPID,
        clientUID: uid,
        clientGID: gid,
        daemonize: daemonize
    )
    exit(code)
}

MacCleanApp.main()
