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
        let nodes = (0..<15).map { idx in
            FileNode(
                name: "Folder \(idx)",
                path: "/tmp/folder-\(idx)",
                kind: .directory,
                allocatedSize: UInt64((15 - idx) * 10_000_000),
                logicalSize: UInt64((15 - idx) * 10_000_000)
            )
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
}
