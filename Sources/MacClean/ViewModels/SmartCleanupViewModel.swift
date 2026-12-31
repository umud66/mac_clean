import AppKit
import Foundation
import MacCleanCore
import SwiftUI

private final class CleanupCancelToken: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var cancelled = false

    func cancel() {
        os_unfair_lock_lock(&lock)
        cancelled = true
        os_unfair_lock_unlock(&lock)
    }

    var isCancelled: Bool {
        os_unfair_lock_lock(&lock)
        let v = cancelled
        os_unfair_lock_unlock(&lock)
        return v
    }
}

@MainActor
final class SmartCleanupViewModel: ObservableObject {
    @Published var matches: [CleanupRuleMatch] = []
    @Published var selectedRuleIDs: Set<String> = []
    @Published var isScanning: Bool = false
    @Published var isDeleting: Bool = false
    @Published var deleteProgressFraction: Double = 0
    @Published var deleteProgressText: String = ""
    @Published var hasScanned: Bool = false
    @Published var scanProgressText: String = ""
    @Published var scanProgressFraction: Double = 0
    @Published var runningBundleIDs: Set<String> = []

    // Feedback & confirmations
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var pendingPermanentDeleteRuleIDs: [String]?
    @Published var pendingRootDelete: PendingRootDelete?
    @Published var isElevating: Bool = false

    private var cancelToken = CleanupCancelToken()
    private var toastTask: Task<Void, Never>?

    var totalFoundBytes: UInt64 {
        matches.reduce(0) { $0 &+ $1.totalBytes }
    }

    var selectedBytes: UInt64 {
        matches
            .filter { selectedRuleIDs.contains($0.id) }
            .reduce(0) { $0 &+ $1.totalBytes }
    }

    var groupedMatches: [(category: CleanupCategory, items: [CleanupRuleMatch])] {
        var result: [(CleanupCategory, [CleanupRuleMatch])] = []
        for cat in CleanupCategory.allCases {
            let items = matches.filter { $0.rule.category == cat }
            if !items.isEmpty {
                result.append((cat, items))
            }
        }
        return result
    }

    func isAppRunning(for rule: CleanupRule) -> Bool {
        guard !rule.relatedBundleIDs.isEmpty else { return false }
        return !runningBundleIDs.isDisjoint(with: rule.relatedBundleIDs)
    }

    func startScan() {
        cancelScan()
        refreshRunningApps()
        isScanning = true
        hasScanned = false
        selectedRuleIDs.removeAll()
        matches = []
        scanProgressFraction = 0
        scanProgressText = "正在扫描内置清理规则..."

        let token = CleanupCancelToken()
        cancelToken = token
        let rules = CleanupRule.builtInRules

        let progressHandler: @Sendable (Int, Int, String) -> Void = { [weak self] done, total, ruleName in
            Task { @MainActor in
                guard let self, !token.isCancelled else { return }
                self.scanProgressFraction = total > 0 ? Double(done) / Double(total) : 1.0
                self.scanProgressText = "(\(done)/\(total)) \(ruleName)"
            }
        }

        Task { [weak self] in
            let scannedMatches: [CleanupRuleMatch] = await Task.detached(priority: .userInitiated) {
                CleanupScanner().scan(
                    rules: rules,
                    options: ScanOptions(),
                    isCancelled: { token.isCancelled },
                    onRuleCompleted: progressHandler
                )
            }.value

            guard let self, !token.isCancelled else { return }
            self.matches = scannedMatches
            self.isScanning = false
            self.hasScanned = true
            self.scanProgressFraction = 1.0
            self.scanProgressText = ""
            // Keep selection empty after scan so the user explicitly chooses what to clean.
            self.selectedRuleIDs.removeAll()
        }
    }

    func cancelScan() {
        cancelToken.cancel()
        isScanning = false
        scanProgressText = ""
    }

    func toggleRule(_ id: String) {
        if selectedRuleIDs.contains(id) {
            selectedRuleIDs.remove(id)
        } else {
            selectedRuleIDs.insert(id)
        }
    }

    func selectAllSafe() {
        for match in matches where match.rule.safety == .safe {
            selectedRuleIDs.insert(match.id)
        }
    }

    var isAllSelected: Bool {
        !matches.isEmpty && matches.allSatisfy { selectedRuleIDs.contains($0.id) }
    }

    func toggleSelectAll() {
        if isAllSelected {
            selectedRuleIDs.removeAll()
        } else {
            selectedRuleIDs = Set(matches.map(\.id))
        }
    }

    func clearSelection() {
        selectedRuleIDs.removeAll()
    }

    func requestCleanup(mode: DeletionMode) {
        let ids = Array(selectedRuleIDs)
        guard !ids.isEmpty else { return }
        if mode == .permanentDelete {
            pendingPermanentDeleteRuleIDs = ids
        } else {
            performCleanup(ruleIDs: ids, mode: .moveToTrash)
        }
    }

    func confirmPermanentDelete() {
        guard let ids = pendingPermanentDeleteRuleIDs else { return }
        pendingPermanentDeleteRuleIDs = nil
        performCleanup(ruleIDs: ids, mode: .permanentDelete)
    }

    private func performCleanup(ruleIDs: [String], mode: DeletionMode) {
        guard !isDeleting else { return }
        let targetMatches = matches.filter { ruleIDs.contains($0.id) }
        let allPaths = targetMatches.flatMap(\.matchedPaths)
        guard !allPaths.isEmpty else { return }

        let bytesByRule = Dictionary(uniqueKeysWithValues: targetMatches.map { ($0.id, $0.totalBytes) })
        let actionLabel = mode == .moveToTrash ? "正在移至废纸篓" : "正在永久删除"
        isDeleting = true
        deleteProgressFraction = 0
        deleteProgressText = "\(actionLabel) (0/\(allPaths.count))..."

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
                    try FileDeleter.delete(paths: allPaths, mode: mode, onProgress: progressHandler)
                }.value

                guard let self else { return }
                switch outcome {
                case .succeeded(let deleted):
                    self.applyDeletedPaths(Set(deleted), bytesByRule: bytesByRule, mode: mode)
                case .needsElevation(let deleted, let restricted):
                    if !deleted.isEmpty {
                        self.applyDeletedPaths(Set(deleted), bytesByRule: bytesByRule, mode: mode)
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
        isElevating = true
        isDeleting = true
        deleteProgressFraction = 0
        deleteProgressText = "正在以 Root 权限清理 \(pending.paths.count) 个受限项目..."

        Task { [weak self] in
            do {
                let deleted = try await Task.detached(priority: .userInitiated) {
                    try FileDeleter.deleteAsRoot(paths: pending.paths, mode: pending.mode)
                }.value
                guard let self else { return }
                self.isElevating = false
                self.isDeleting = false
                self.deleteProgressText = ""
                self.applyDeletedPaths(Set(deleted), bytesByRule: [:], mode: pending.mode)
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

    private func applyDeletedPaths(_ deletedSet: Set<String>, bytesByRule: [String: UInt64], mode: DeletionMode) {
        var freedBytes: UInt64 = 0
        var updatedMatches: [CleanupRuleMatch] = []

        for match in matches {
            let remaining = match.matchedPaths.filter { !deletedSet.contains($0) }
            if remaining.isEmpty {
                freedBytes &+= bytesByRule[match.id] ?? match.totalBytes
                selectedRuleIDs.remove(match.id)
            } else if remaining.count < match.matchedPaths.count {
                // Partially cleaned (e.g. awaiting root for remaining items)
                updatedMatches.append(CleanupRuleMatch(
                    rule: match.rule,
                    matchedPaths: remaining,
                    totalBytes: match.totalBytes,
                    itemCount: remaining.count,
                    permissionDeniedCount: match.permissionDeniedCount,
                    primaryInspectPath: match.primaryInspectPath
                ))
            } else {
                updatedMatches.append(match)
            }
        }

        matches = updatedMatches
        let verb = mode == .moveToTrash ? "已移至废纸篓" : "已永久删除"
        showToast("\(verb) \(deletedSet.count) 个项目，释放约 \(ByteFormat.string(from: freedBytes))")
    }

    private func refreshRunningApps() {
        let ids = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        runningBundleIDs = Set(ids)
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}
