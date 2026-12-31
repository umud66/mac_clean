#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT_DIR}"

BUILD_TMP="${TMPDIR:-/tmp}/macclean-test-cache"
mkdir -p "${BUILD_TMP}/clang"

VFS_FLAGS=()
if [[ -f "/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap" && -f "/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap" ]]; then
    : > "${BUILD_TMP}/empty.modulemap"
    cat > "${BUILD_TMP}/fix-clt-vfs.yaml" <<EOF
version: 0
roots:
  - name: /Library/Developer/CommandLineTools/usr/include/swift
    type: directory
    contents:
      - name: module.modulemap
        type: file
        external-contents: ${BUILD_TMP}/empty.modulemap
EOF
    VFS_FLAGS=(-vfsoverlay "${BUILD_TMP}/fix-clt-vfs.yaml" -Xcc -ivfsoverlay -Xcc "${BUILD_TMP}/fix-clt-vfs.yaml")
fi

echo "==> Building MacCleanCore for testing..."
CLANG_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
SWIFT_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
swiftc ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
    -target arm64-apple-macosx14.0 \
    -emit-module -emit-library \
    -module-name MacCleanCore \
    -o "${BUILD_TMP}/libMacCleanCore.dylib" \
    -emit-module-path "${BUILD_TMP}/MacCleanCore.swiftmodule" \
    -framework IOKit \
    Sources/MacCleanCore/Models/FileNode.swift \
    Sources/MacCleanCore/Scanner/DiskScanner.swift \
    Sources/MacCleanCore/Layout/BubbleLayout.swift \
    Sources/MacCleanCore/Privilege/PrivilegeHelper.swift \
    Sources/MacCleanCore/Deletion/FileDeleter.swift \
    Sources/MacCleanCore/Fan/FanModels.swift \
    Sources/MacCleanCore/Fan/AppleSMC.swift \
    Sources/MacCleanCore/Fan/TemperatureMonitor.swift \
    Sources/MacCleanCore/Fan/FanCurveEvaluator.swift \
    Sources/MacCleanCore/Fan/FanControlHelper.swift \
    Sources/MacCleanCore/Cleanup/CleanupRule.swift \
    Sources/MacCleanCore/Cleanup/CleanupScanner.swift \
    Sources/MacCleanCore/Cleanup/APFSSnapshotManager.swift

cat > "${BUILD_TMP}/test_main.swift" <<'SWIFT'
import CoreGraphics
import Foundation
import MacCleanCore

func assert(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition {
        fputs("FAIL (\(file):\(line)): \(message)\n", stderr)
        exit(1)
    }
}

func runTest(_ name: String, _ block: () throws -> Void) {
    do {
        try block()
        print("PASS: \(name)")
    } catch {
        fputs("FAIL: \(name) threw \(error)\n", stderr)
        exit(1)
    }
}

let tempBase = FileManager.default.temporaryDirectory
    .appendingPathComponent("MacCleanVerify-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempBase) }

runTest("Symlink loop never followed & broken symlink detected") {
    let dir = tempBase.appendingPathComponent("symtest", isDirectory: true)
    let sub = dir.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: 65_536).write(to: sub.appendingPathComponent("payload.bin"))
    try FileManager.default.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: dir)
    try FileManager.default.createSymbolicLink(atPath: sub.appendingPathComponent("broken").path, withDestinationPath: "/nonexistent/macclean/target")

    let result = try DiskScanner().scan(path: dir.path)
    assert(result.stats.symlinkCount == 2, "Expected 2 symlinks, got \(result.stats.symlinkCount)")
    assert(result.stats.brokenSymlinkCount == 1, "Expected 1 broken symlink, got \(result.stats.brokenSymlinkCount)")
    let scannedSub = result.root.findNode(at: sub.path)!
    let loopNode = scannedSub.children.first { $0.name == "loop" }!
    let brokenNode = scannedSub.children.first { $0.name == "broken" }!
    assert(loopNode.isSymlink && !loopNode.isBrokenSymlink && loopNode.children.isEmpty, "Loop symlink invalid")
    assert(brokenNode.isSymlink && brokenNode.isBrokenSymlink, "Broken symlink not detected")
}

runTest("Hardlink deduplication by (st_dev, st_ino)") {
    let dir = tempBase.appendingPathComponent("hardlinktest", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let orig = dir.appendingPathComponent("orig.dat")
    let link = dir.appendingPathComponent("link.dat")
    try Data(repeating: 0x5A, count: 131_072).write(to: orig)
    try FileManager.default.linkItem(at: orig, to: link)

    let dedup = try DiskScanner().scan(path: dir.path, options: ScanOptions(stayOnSameVolume: true, deduplicateHardlinks: true, useAllocatedSize: false))
    assert(dedup.stats.hardlinkDuplicateCount == 1, "Expected 1 hardlink duplicate")
    assert(dedup.root.logicalSize == 131_072, "Expected deduplicated logical size 131072, got \(dedup.root.logicalSize)")

    let noDedup = try DiskScanner().scan(path: dir.path, options: ScanOptions(stayOnSameVolume: true, deduplicateHardlinks: false, useAllocatedSize: false))
    assert(noDedup.stats.hardlinkDuplicateCount == 0, "Expected 0 hardlink duplicates when disabled")
    assert(noDedup.root.logicalSize == 262_144, "Expected non-deduplicated logical size 262144")
}

runTest("Deleting symlink leaves target untouched") {
    let dir = tempBase.appendingPathComponent("deltest", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = dir.appendingPathComponent("precious.txt")
    let link = dir.appendingPathComponent("shortcut.txt")
    try Data("keep".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    let outcome = try FileDeleter.delete(paths: [link.path], mode: .permanentDelete)
    guard case .succeeded(let deleted) = outcome else {
        assert(false, "Expected symlink delete to succeed")
        return
    }
    assert(deleted == [link.path], "Deleted path mismatch")
    assert(!FileManager.default.fileExists(atPath: link.path), "Symlink should be gone")
    assert(FileManager.default.fileExists(atPath: target.path), "Target file must still exist")
}

runTest("Protected system paths are blocked") {
    assert(FileDeleter.isProtectedPath("/"), "/ must be protected")
    assert(FileDeleter.isProtectedPath("/System"), "/System must be protected")
    assert(FileDeleter.isProtectedPath(FileManager.default.homeDirectoryForCurrentUser.path), "~ must be protected")
    var blocked = false
    do {
        _ = try FileDeleter.delete(paths: ["/System"], mode: .moveToTrash)
    } catch {
        blocked = true
    }
    assert(blocked, "Deleting /System should throw")
}

runTest("Bubble layout produces non-overlapping circles") {
    let nodes = (0..<18).map { i in
        FileNode(name: "Item \(i)", path: "/tmp/i-\(i)", kind: .directory, allocatedSize: UInt64((18 - i) * 5_000_000))
    }
    let bubbles = BubbleLayout.layout(nodes: nodes, in: CGSize(width: 800, height: 600), maxBubbles: 20)
    assert(bubbles.count == 18, "Expected 18 bubbles")
    for i in 0..<bubbles.count {
        for j in (i + 1)..<bubbles.count {
            let d = hypot(bubbles[i].center.x - bubbles[j].center.x, bubbles[i].center.y - bubbles[j].center.y)
            assert(d + 0.5 >= bubbles[i].radius + bubbles[j].radius, "Overlap detected between \(i) and \(j)")
        }
    }
}

runTest("Multi-stage fan curve evaluation with hysteresis") {
    let profile = FanCurveProfile(
        stages: [
            TemperatureStage(upperTempCelsius: 50, targetRPM: 1200),
            TemperatureStage(upperTempCelsius: 60, targetRPM: 2000),
            TemperatureStage(upperTempCelsius: 75, targetRPM: 3200)
        ],
        overflowRPM: 4800,
        hysteresisCelsius: 2.0,
        interpolation: .stepped
    )

    // <= 50°C -> stage 0 (1200)
    let r1 = FanCurveEvaluator.evaluate(temperature: 48, profile: profile, previousStageIndex: nil, hasPreviousState: false, minRPM: 1000, maxRPM: 4800)
    assert(r1.activeStageIndex == 0 && r1.targetRPM == 1200, "Expected stage 0 / 1200, got \(r1)")

    // 55°C -> stage 1 (2000)
    let r2 = FanCurveEvaluator.evaluate(temperature: 55, profile: profile, previousStageIndex: 0, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
    assert(r2.activeStageIndex == 1 && r2.targetRPM == 2000, "Expected stage 1 / 2000, got \(r2)")

    // Drop to 49°C (within 2°C hysteresis of 50°C boundary) -> stays at stage 1 (2000)
    let r3 = FanCurveEvaluator.evaluate(temperature: 49, profile: profile, previousStageIndex: 1, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
    assert(r3.activeStageIndex == 1 && r3.targetRPM == 2000, "Hysteresis should keep stage 1 at 49°C, got \(r3)")

    // Drop to 47.5°C (below 50 - 2) -> drops to stage 0 (1200)
    let r4 = FanCurveEvaluator.evaluate(temperature: 47.5, profile: profile, previousStageIndex: 1, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
    assert(r4.activeStageIndex == 0 && r4.targetRPM == 1200, "Should drop to stage 0 at 47.5°C, got \(r4)")

    // Overflow (> 75°C) -> 4800
    let r5 = FanCurveEvaluator.evaluate(temperature: 82, profile: profile, previousStageIndex: 2, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
    assert(r5.activeStageIndex == nil && r5.targetRPM == 4800, "Expected overflow 4800, got \(r5)")
}

runTest("SMC flt and fpe2 encoding roundtrip") {
    let fltBytes = try AppleSMC.encodeNumber(2450.0, dataType: "flt ", dataSize: 4)
    let fltVal = AppleSMC.SMCValue(key: "F0Tg", dataType: "flt ", dataSize: 4, bytes: fltBytes)
    let fltDecoded = try AppleSMC.decodeNumber(fltVal)
    assert(abs(fltDecoded - 2450.0) < 0.01, "flt roundtrip mismatch: \(fltDecoded)")

    let fpeBytes = try AppleSMC.encodeNumber(2450.0, dataType: "fpe2", dataSize: 2)
    let fpeVal = AppleSMC.SMCValue(key: "F0Tg", dataType: "fpe2", dataSize: 2, bytes: fpeBytes)
    let fpeDecoded = try AppleSMC.decodeNumber(fpeVal)
    assert(abs(fpeDecoded - 2450.0) < 0.5, "fpe2 roundtrip mismatch: \(fpeDecoded)")
}

runTest("Built-in cleanup rules scan & glob matching") {
    let dir = tempBase.appendingPathComponent("cleantest", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(repeating: 0x22, count: 8192).write(to: dir.appendingPathComponent("a.dmg"))
    try Data(repeating: 0x33, count: 4096).write(to: dir.appendingPathComponent("b.txt"))

    let rule = CleanupRule(
        id: "test-dmg",
        name: "Test DMG",
        description: "Test",
        category: .installers,
        safety: .moderate,
        patterns: ["\(dir.path)/*.dmg"]
    )
    let matches = CleanupScanner().scan(
        rules: [rule],
        options: ScanOptions(stayOnSameVolume: true, deduplicateHardlinks: true, useAllocatedSize: false)
    )
    assert(matches.count == 1, "Expected 1 match")
    assert(matches[0].matchedPaths.count == 1 && matches[0].matchedPaths[0].hasSuffix("a.dmg"), "Should match only a.dmg")
    assert(matches[0].totalBytes == 8192, "Expected 8192 bytes, got \(matches[0].totalBytes)")
    assert(CleanupRule.builtInRules.count >= 20, "Expected at least 20 built-in rules")
}

runTest("APFS snapshot parsing & sealed system snapshot protection") {
    let sample = """
    Snapshots for disk3s5 (2 found)
    |
    +-- 11111111-2222-3333-4444-555555555555
    |   Name:        com.apple.TimeMachine.2026-12-30-120530.local
    |   XID:         98765
    |   Purgeable:   Yes
    |
    +-- AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        Name:        com.apple.os.update-ABCDEF123456
        XID:         98000
        Purgeable:   No
    """
    let parsed = APFSSnapshotManager.parseDiskutilOutput(sample)
    assert(parsed.count == 2, "Expected 2 snapshots, got \(parsed.count)")
    assert(parsed[0].isTimeMachine && parsed[0].canDelete && parsed[0].timeMachineDateToken == "2026-12-30-120530", "TM snapshot parse mismatch")
    assert(parsed[0].createdDateString == "2026-12-30 12:05:30", "TM date format mismatch: \(parsed[0].createdDateString)")
    assert(parsed[1].isSystemSealed && !parsed[1].canDelete, "Sealed OS snapshot must be protected")
}

print("All 9 test suites passed!")
SWIFT

echo "==> Compiling and running test runner..."
CLANG_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
SWIFT_MODULE_CACHE_PATH="${BUILD_TMP}/clang" \
swiftc ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
    -target arm64-apple-macosx14.0 \
    -I "${BUILD_TMP}" \
    -L "${BUILD_TMP}" \
    -lMacCleanCore \
    -Xlinker -rpath -Xlinker "${BUILD_TMP}" \
    -o "${BUILD_TMP}/MacCleanTestsRunner" \
    "${BUILD_TMP}/test_main.swift"

"${BUILD_TMP}/MacCleanTestsRunner"
