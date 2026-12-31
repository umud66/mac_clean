import Foundation
import MacCleanCore

// Headless CLI mode for privileged scanning invoked via PrivilegeHelper.scanAsRoot(...)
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

MacCleanApp.main()
