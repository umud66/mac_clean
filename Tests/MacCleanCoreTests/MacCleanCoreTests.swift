import CoreGraphics
import Foundation
import MacCleanCore
import XCTest

final class MacCleanCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacCleanTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testSymlinkLoopIsNeverFollowedAndBrokenSymlinkDetected() throws {
        let subDir = tempDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x41, count: 65_536)
        let dataFile = subDir.appendingPathComponent("payload.bin")
        try payload.write(to: dataFile)

        // Create a symlink loop pointing back to tempDir
        let loopLink = subDir.appendingPathComponent("loop_to_root")
        try FileManager.default.createSymbolicLink(at: loopLink, withDestinationURL: tempDir)

        // Create a broken symlink
        let brokenLink = subDir.appendingPathComponent("broken_link")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "/nonexistent/macclean/target")

        let result = try DiskScanner().scan(path: tempDir.path)

        XCTAssertEqual(result.stats.symlinkCount, 2)
        XCTAssertEqual(result.stats.brokenSymlinkCount, 1)

        let scannedSub = try XCTUnwrap(result.root.findNode(at: subDir.path))
        let scannedLoop = try XCTUnwrap(scannedSub.children.first { $0.name == "loop_to_root" })
        let scannedBroken = try XCTUnwrap(scannedSub.children.first { $0.name == "broken_link" })

        XCTAssertTrue(scannedLoop.isSymlink)
        XCTAssertFalse(scannedLoop.isBrokenSymlink)
        XCTAssertEqual(scannedLoop.symlinkTarget, tempDir.path)
        XCTAssertTrue(scannedLoop.children.isEmpty)

        XCTAssertTrue(scannedBroken.isSymlink)
        XCTAssertTrue(scannedBroken.isBrokenSymlink)
    }

    func testHardlinkDeduplicationByInode() throws {
        let original = tempDir.appendingPathComponent("original.dat")
        let hardlink = tempDir.appendingPathComponent("hardlink.dat")
        let payload = Data(repeating: 0x5A, count: 131_072) // 128 KB
        try payload.write(to: original)
        try FileManager.default.linkItem(at: original, to: hardlink)

        let dedupResult = try DiskScanner().scan(
            path: tempDir.path,
            options: ScanOptions(stayOnSameVolume: true, deduplicateHardlinks: true, useAllocatedSize: false)
        )
        XCTAssertEqual(dedupResult.stats.hardlinkDuplicateCount, 1)
        XCTAssertEqual(dedupResult.root.logicalSize, 131_072)

        let noDedupResult = try DiskScanner().scan(
            path: tempDir.path,
            options: ScanOptions(stayOnSameVolume: true, deduplicateHardlinks: false, useAllocatedSize: false)
        )
        XCTAssertEqual(noDedupResult.stats.hardlinkDuplicateCount, 0)
        XCTAssertEqual(noDedupResult.root.logicalSize, 262_144)
    }

    func testDeletingSymlinkDoesNotDeleteTarget() throws {
        let target = tempDir.appendingPathComponent("precious.txt")
        try Data("keep me".utf8).write(to: target)

        let link = tempDir.appendingPathComponent("shortcut.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let outcome = try FileDeleter.delete(paths: [link.path], mode: .permanentDelete)
        if case .succeeded(let deleted) = outcome {
            XCTAssertEqual(deleted, [link.path])
        } else {
            XCTFail("Expected symlink deletion to succeed without elevation")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testProtectedSystemPathsAreBlocked() {
        XCTAssertTrue(FileDeleter.isProtectedPath("/"))
        XCTAssertTrue(FileDeleter.isProtectedPath("/System"))
        XCTAssertTrue(FileDeleter.isProtectedPath("/Users"))
        XCTAssertTrue(FileDeleter.isProtectedPath(FileManager.default.homeDirectoryForCurrentUser.path))
        XCTAssertFalse(FileDeleter.isProtectedPath(tempDir.appendingPathComponent("safe.txt").path))

        XCTAssertThrowsError(try FileDeleter.delete(paths: ["/System"], mode: .moveToTrash))
    }

    func testBubbleLayoutProducesNonOverlappingCirclesInsideCanvas() {
        var nodes: [FileNode] = []
        for idx in 0..<15 {
            let size: UInt64 = UInt64(15 - idx) * 10_000_000
            nodes.append(FileNode(
                name: "Folder \(idx)",
                path: "/tmp/folder-\(idx)",
                kind: .directory,
                allocatedSize: size,
                logicalSize: size
            ))
        }
        let canvas = CGSize(width: 800, height: 600)
        let bubbles = BubbleLayout.layout(nodes: nodes, in: canvas, maxBubbles: 20)

        XCTAssertEqual(bubbles.count, 15)
        for i in 0..<bubbles.count {
            let b = bubbles[i]
            XCTAssertGreaterThan(b.radius, 0)
            for j in (i + 1)..<bubbles.count {
                let other = bubbles[j]
                let dist = hypot(b.center.x - other.center.x, b.center.y - other.center.y)
                XCTAssertGreaterThanOrEqual(dist + 0.5, b.radius + other.radius)
            }
        }
    }

    func testMultiStageFanCurveAndHysteresis() {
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

        let r1 = FanCurveEvaluator.evaluate(temperature: 48, profile: profile, previousStageIndex: nil, hasPreviousState: false, minRPM: 1000, maxRPM: 4800)
        XCTAssertEqual(r1.activeStageIndex, 0)
        XCTAssertEqual(r1.targetRPM, 1200)

        let r2 = FanCurveEvaluator.evaluate(temperature: 55, profile: profile, previousStageIndex: 0, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
        XCTAssertEqual(r2.activeStageIndex, 1)
        XCTAssertEqual(r2.targetRPM, 2000)

        let r3 = FanCurveEvaluator.evaluate(temperature: 49, profile: profile, previousStageIndex: 1, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
        XCTAssertEqual(r3.activeStageIndex, 1)
        XCTAssertEqual(r3.targetRPM, 2000)

        let r4 = FanCurveEvaluator.evaluate(temperature: 47.5, profile: profile, previousStageIndex: 1, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
        XCTAssertEqual(r4.activeStageIndex, 0)
        XCTAssertEqual(r4.targetRPM, 1200)

        let r5 = FanCurveEvaluator.evaluate(temperature: 82, profile: profile, previousStageIndex: 2, hasPreviousState: true, minRPM: 1000, maxRPM: 4800)
        XCTAssertNil(r5.activeStageIndex)
        XCTAssertEqual(r5.targetRPM, 4800)
    }

    func testSMCEncodingRoundtrip() throws {
        let fltBytes = try AppleSMC.encodeNumber(2450.0, dataType: "flt ", dataSize: 4)
        let fltVal = AppleSMC.SMCValue(key: "F0Tg", dataType: "flt ", dataSize: 4, bytes: fltBytes)
        XCTAssertEqual(try AppleSMC.decodeNumber(fltVal), 2450.0, accuracy: 0.01)

        let fpeBytes = try AppleSMC.encodeNumber(2450.0, dataType: "fpe2", dataSize: 2)
        let fpeVal = AppleSMC.SMCValue(key: "F0Tg", dataType: "fpe2", dataSize: 2, bytes: fpeBytes)
        XCTAssertEqual(try AppleSMC.decodeNumber(fpeVal), 2450.0, accuracy: 0.5)
    }

    func testCleanupRuleGlobScanning() throws {
        let dir = tempDir.appendingPathComponent("cleanup_glob", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0x22, count: 8192).write(to: dir.appendingPathComponent("installer.dmg"))
        try Data(repeating: 0x33, count: 4096).write(to: dir.appendingPathComponent("notes.txt"))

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
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].matchedPaths.count, 1)
        XCTAssertEqual(matches[0].totalBytes, 8192)
        XCTAssertGreaterThanOrEqual(CleanupRule.builtInRules.count, 20)
    }

    func testAPFSSnapshotParsingAndProtection() {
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
        XCTAssertEqual(parsed.count, 2)
        XCTAssertTrue(parsed[0].isTimeMachine)
        XCTAssertTrue(parsed[0].canDelete)
        XCTAssertEqual(parsed[0].timeMachineDateToken, "2026-12-30-120530")
        XCTAssertEqual(parsed[0].createdDateString, "2026-12-30 12:05:30")
        XCTAssertTrue(parsed[1].isSystemSealed)
        XCTAssertFalse(parsed[1].canDelete)
    }
}
