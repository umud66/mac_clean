import AppKit
import Foundation
import MacCleanCore
import SwiftUI

public struct PendingRootDelete: Identifiable, Sendable {
    public let id = UUID()
    public let paths: [String]
    public let mode: DeletionMode
}

private final class ScanCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

@MainActor
final class SpaceLensViewModel: ObservableObject {
    @Published var rootNode: FileNode? {
        didSet { rebuildViewCache() }
    }
    @Published var currentPath: String = FileManager.default.homeDirectoryForCurrentUser.path {
        didSet { rebuildViewCache() }
    }
    @Published var scanStats: ScanStats?
    @Published var isScanning: Bool = false
    @Published var isDeleting: Bool = false
    @Published var deleteProgressFraction: Double = 0
    @Published var deleteProgressText: String = ""
    @Published var isElevating: Bool = false
    @Published var scanProgress: ScanProgress?
    @Published var scanOptions: ScanOptions = ScanOptions() {
        didSet {
            if oldValue.useAllocatedSize != scanOptions.useAllocatedSize {
                rebuildViewCache()
                recomputeSelectedTotalSize()
            }
        }
    }
    @Published var selectedPaths: Set<String> = [] {
        didSet { recomputeSelectedTotalSize() }
    }
    @Published var hoveredNodeID: String?
    @Published var searchText: String = "" {
        didSet { rebuildFilteredChildren() }
    }
    @Published var presets: [QuickScanPreset] = QuickScanPreset.defaultPresets()
    @Published var diskInfo: DiskVolumeInfo = DiskVolumeInfo.mainVolume()

    // Cached derived state (avoids recursive tree lookups & sorting on every hover/redraw)
    @Published private(set) var currentNode: FileNode?
    @Published private(set) var displayedChildren: [FileNode] = []
    @Published private(set) var breadcrumbs: [(name: String, path: String)] = []
    @Published private(set) var selectedTotalSize: UInt64 = 0
    @Published private(set) var hasPermissionDeniedInCurrentView: Bool = false
    @Published private(set) var childrenRevision: Int = 0

    // Alerts & feedback
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var pendingPermanentDeletePaths: [String]?
    @Published var pendingRootDelete: PendingRootDelete?
    @Published var pendingRootScanPath: String?

    private var scanTask: Task<Void, Never>?
    private var cancellationToken = ScanCancellationToken()
    private var toastTask: Task<Void, Never>?

    var canNavigateUp: Bool {
        guard let root = rootNode else { return false }
        return currentPath != root.path && currentPath != "/"
    }

    private func rebuildViewCache() {
        let node = rootNode?.findNode(at: currentPath) ?? rootNode
        currentNode = node

        // Rebuild breadcrumbs
        if let root = rootNode {
            if currentPath == root.path {
                breadcrumbs = [(root.name, root.path)]
            } else {
                var items: [(String, String)] = [(root.name, root.path)]
                let relative: String
                if root.path == "/" {
                    relative = String(currentPath.dropFirst())
                } else if currentPath.hasPrefix(root.path + "/") {
                    relative = String(currentPath.dropFirst(root.path.count + 1))
                } else {
                    relative = ""
                }
                if !relative.isEmpty {
                    var running = root.path
                    for component in relative.split(separator: "/").map(String.init) {
                        running = running == "/" ? "/\(component)" : "\(running)/\(component)"
                        items.append((component, running))
                    }
                }
                breadcrumbs = items
            }
        } else {
            breadcrumbs = []
        }

        if let node {
            hasPermissionDeniedInCurrentView = node.isPermissionDenied
                || node.children.contains { $0.isPermissionDenied }
                || (scanStats?.permissionDeniedCount ?? 0) > 0
        } else {
            hasPermissionDeniedInCurrentView = false
        }

        rebuildFilteredChildren()
    }

    private func rebuildFilteredChildren() {
        guard let node = currentNode else {
            displayedChildren = []
            childrenRevision &+= 1
            return
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = node.children
        let filtered: [FileNode]
        if query.isEmpty {
            filtered = list
        } else {
            filtered = list.filter { child in
                child.name.lowercased().contains(query) ||
                (child.symlinkTarget?.lowercased().contains(query) ?? false)
            }
        }
        let useAllocated = scanOptions.useAllocatedSize
        displayedChildren = filtered.sorted {
            $0.displaySize(useAllocated: useAllocated) >
            $1.displaySize(useAllocated: useAllocated)
        }
        childrenRevision &+= 1
    }

    private func recomputeSelectedTotalSize() {
        guard let root = rootNode, !selectedPaths.isEmpty else {
            selectedTotalSize = 0
            return
        }
        let useAllocated = scanOptions.useAllocatedSize
        var total: UInt64 = 0
        for path in selectedPaths {
            if let node = root.findNode(at: path) {
                total &+= node.displaySize(useAllocated: useAllocated)
            }
        }
        selectedTotalSize = total
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "开始扫描"
        panel.message = "选择要使用空间透镜分析的目录"
        if panel.runModal() == .OK, let url = panel.url {
            startScan(path: url.path)
        }
    }

    func startScan(path: String) {
        cancelScan()
        let targetPath = DiskScanner.normalizePath(path)
        let options = scanOptions

        isScanning = true
        scanProgress = ScanProgress(scannedItems: 0, scannedBytes: 0, currentPath: targetPath, permissionDeniedCount: 0)
        selectedPaths.removeAll()
        searchText = ""
        let token = ScanCancellationToken()
        cancellationToken = token

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try DiskScanner().scan(
                    path: targetPath,
                    options: options,
                    isCancelled: {
                        token.isCancelled
                    },
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.scanProgress = progress
                        }
                    }
                )

                await MainActor.run {
                    self.rootNode = result.root
                    self.currentPath = result.root.path
                    self.scanStats = result.stats
                    self.isScanning = false
                    self.scanProgress = nil
                    self.diskInfo = DiskVolumeInfo.mainVolume()
                }
            } catch DiskScannerError.cancelled {
                await MainActor.run {
                    self.isScanning = false
                    self.scanProgress = nil
                }
            } catch {
                await MainActor.run {
                    self.isScanning = false
                    self.scanProgress = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func rescanCurrent() {
        if let root = rootNode {
            startScan(path: currentPath.isEmpty ? root.path : currentPath)
        } else {
            startScan(path: currentPath)
        }
    }

    func cancelScan() {
        cancellationToken.cancel()
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        scanProgress = nil
    }

    func rescanAsRoot(path: String? = nil) {
        let targetPath = DiskScanner.normalizePath(path ?? currentPath)
        let options = scanOptions
        isElevating = true
        isScanning = true
        scanProgress = ScanProgress(
            scannedItems: 0,
            scannedBytes: 0,
            currentPath: "正在请求管理员权限并扫描 \(targetPath)...",
            permissionDeniedCount: 0
        )

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try PrivilegeHelper.scanAsRoot(path: targetPath, options: options)
                await MainActor.run {
                    if let existingRoot = self.rootNode,
                       existingRoot.path != result.root.path,
                       result.root.path.hasPrefix(existingRoot.path == "/" ? "/" : existingRoot.path + "/") {
                        self.rootNode = existingRoot.replacing(subtree: result.root)
                        self.currentPath = result.root.path
                    } else {
                        self.rootNode = result.root
                        self.currentPath = result.root.path
                    }
                    self.scanStats = result.stats
                    self.isElevating = false
                    self.isScanning = false
                    self.scanProgress = nil
                    self.diskInfo = DiskVolumeInfo.mainVolume()
                    self.showToast("已使用管理员权限完成扫描：\(result.root.name)")
                }
            } catch PrivilegeError.userCancelled {
                await MainActor.run {
                    self.isElevating = false
                    self.isScanning = false
                    self.scanProgress = nil
                }
            } catch {
                await MainActor.run {
                    self.isElevating = false
                    self.isScanning = false
                    self.scanProgress = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func navigateTo(_ node: FileNode) {
        if node.isPermissionDenied {
            pendingRootScanPath = node.path
            return
        }
        guard node.isDirectory else { return }
        currentPath = node.path
        searchText = ""
    }

    func navigateToPath(_ path: String) {
        guard rootNode?.findNode(at: path) != nil else { return }
        currentPath = path
        searchText = ""
    }

    func navigateUp() {
        guard canNavigateUp else { return }
        let parent = (currentPath as NSString).deletingLastPathComponent
        if let root = rootNode, parent.count < root.path.count {
            currentPath = root.path
        } else {
            currentPath = parent.isEmpty ? "/" : parent
        }
        searchText = ""
    }

    func toggleSelection(for path: String) {
        if selectedPaths.contains(path) {
            selectedPaths.remove(path)
        } else {
            selectedPaths.insert(path)
        }
    }

    func clearSelection() {
        selectedPaths.removeAll()
    }

    var selectableDisplayedPaths: [String] {
        displayedChildren
            .filter { !$0.isMountPoint && !FileDeleter.isProtectedPath($0.path) }
            .map(\.path)
    }

    var isAllDisplayedSelected: Bool {
        let selectable = selectableDisplayedPaths
        guard !selectable.isEmpty else { return false }
        return selectable.allSatisfy { selectedPaths.contains($0) }
    }

    func selectAllInCurrentDirectory() {
        selectedPaths.formUnion(selectableDisplayedPaths)
    }

    func toggleSelectAllInCurrentDirectory() {
        if isAllDisplayedSelected {
            selectedPaths.subtract(selectableDisplayedPaths)
        } else {
            selectAllInCurrentDirectory()
        }
    }

    func requestDelete(paths: [String], mode: DeletionMode) {
        guard !paths.isEmpty else { return }
        if mode == .permanentDelete {
            pendingPermanentDeletePaths = paths
        } else {
            performDelete(paths: paths, mode: .moveToTrash)
        }
    }

    func confirmPermanentDelete() {
        guard let paths = pendingPermanentDeletePaths else { return }
        pendingPermanentDeletePaths = nil
        performDelete(paths: paths, mode: .permanentDelete)
    }

    private func performDelete(paths: [String], mode: DeletionMode) {
        guard !isDeleting else { return }
        let sizeMap = collectSizeMap(for: paths)
        let actionLabel = mode == .moveToTrash ? "正在移至废纸篓" : "正在永久删除"
        isDeleting = true
        deleteProgressFraction = 0
        deleteProgressText = "\(actionLabel) (0/\(paths.count))..."

        let progressHandler: @Sendable (Int, Int, String) -> Void = { [weak self] done, total, name in
            Task { @MainActor in
                guard let self else { return }
                self.deleteProgressFraction = total > 0 ? Double(done) / Double(total) : 1.0
                self.deleteProgressText = "\(actionLabel) (\(done)/\(total)) · \(name)"
            }
        }

        Task { [weak self] in
            do {
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try FileDeleter.delete(paths: paths, mode: mode, onProgress: progressHandler)
                }.value

                guard let self else { return }
                switch outcome {
                case .succeeded(let deleted):
                    await self.applyDeletionToTreeAsync(deletedPaths: deleted, sizeMap: sizeMap, mode: mode)
                case .needsElevation(let deleted, let restricted):
                    if !deleted.isEmpty {
                        await self.applyDeletionToTreeAsync(deletedPaths: deleted, sizeMap: sizeMap, mode: mode)
                    }
                    self.pendingRootDelete = PendingRootDelete(paths: restricted, mode: mode)
                }
                self.isDeleting = false
                self.deleteProgressText = ""
            } catch {
                self?.isDeleting = false
                self?.deleteProgressText = ""
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func confirmRootDelete() {
        guard let pending = pendingRootDelete else { return }
        pendingRootDelete = nil
        let sizeMap = collectSizeMap(for: pending.paths)
        isElevating = true
        isDeleting = true
        deleteProgressFraction = 0
        deleteProgressText = "正在以 Root 权限清理 \(pending.paths.count) 个项目..."

        Task { [weak self] in
            do {
                let deleted = try await Task.detached(priority: .userInitiated) {
                    try FileDeleter.deleteAsRoot(paths: pending.paths, mode: pending.mode)
                }.value
                guard let self else { return }
                self.isElevating = false
                await self.applyDeletionToTreeAsync(deletedPaths: deleted, sizeMap: sizeMap, mode: pending.mode)
                self.isDeleting = false
                self.deleteProgressText = ""
            } catch PrivilegeError.userCancelled {
                self?.isElevating = false
                self?.isDeleting = false
                self?.deleteProgressText = ""
            } catch {
                self?.isElevating = false
                self?.isDeleting = false
                self?.deleteProgressText = ""
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    private func collectSizeMap(for paths: [String]) -> [String: UInt64] {
        var map: [String: UInt64] = [:]
        guard let root = rootNode else { return map }
        for path in paths {
            if let node = root.findNode(at: path) {
                map[path] = node.displaySize(useAllocated: scanOptions.useAllocatedSize)
            }
        }
        return map
    }

    private func applyDeletionToTreeAsync(deletedPaths: [String], sizeMap: [String: UInt64], mode: DeletionMode) async {
        let deletedSet = Set(deletedPaths)
        let currentRoot = rootNode
        let updatedRoot: FileNode? = await Task.detached(priority: .userInitiated) {
            currentRoot?.removing(paths: deletedSet)
        }.value

        rootNode = updatedRoot
        if rootNode?.findNode(at: currentPath) == nil, let newRoot = rootNode {
            currentPath = newRoot.path
        }
        selectedPaths.subtract(deletedSet)
        diskInfo = DiskVolumeInfo.mainVolume()

        let freedBytes = deletedPaths.reduce(UInt64(0)) { $0 &+ (sizeMap[$1] ?? 0) }
        let verb = mode == .moveToTrash ? "已移至废纸篓" : "已永久删除"
        showToast("\(verb) \(deletedPaths.count) 项，释放 \(ByteFormat.string(from: freedBytes))")
    }

    func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        showToast("已复制路径：\(path)")
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}
