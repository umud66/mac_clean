import Foundation
import MacCleanCore
import SwiftUI

@MainActor
final class SnapshotViewModel: ObservableObject {
    @Published var snapshots: [APFSSnapshot] = []
    @Published var selectedSnapshotIDs: Set<String> = []
    @Published var spaceBreakdown: APFSVolumeSpaceBreakdown = APFSVolumeSpaceBreakdown.current()
    @Published var isScanning: Bool = false
    @Published var isDeleting: Bool = false
    @Published var hasScanned: Bool = false
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var pendingConfirmDelete: Bool = false
    @Published var pendingConfirmThinAll: Bool = false

    private var toastTask: Task<Void, Never>?

    var deletableSnapshots: [APFSSnapshot] {
        snapshots.filter(\.canDelete)
    }

    func scanSnapshots() {
        guard !isScanning else { return }
        isScanning = true
        selectedSnapshotIDs.removeAll()

        Task { [weak self] in
            let result: ([APFSSnapshot], APFSVolumeSpaceBreakdown) = await Task.detached(priority: .userInitiated) {
                let list = APFSSnapshotManager.listSnapshots()
                let breakdown = APFSVolumeSpaceBreakdown.current()
                return (list, breakdown)
            }.value

            guard let self else { return }
            self.snapshots = result.0
            self.spaceBreakdown = result.1
            self.isScanning = false
            self.hasScanned = true
        }
    }

    func toggleSelection(_ snap: APFSSnapshot) {
        guard snap.canDelete else { return }
        if selectedSnapshotIDs.contains(snap.id) {
            selectedSnapshotIDs.remove(snap.id)
        } else {
            selectedSnapshotIDs.insert(snap.id)
        }
    }

    func selectAllDeletable() {
        selectedSnapshotIDs = Set(deletableSnapshots.map(\.id))
    }

    func clearSelection() {
        selectedSnapshotIDs.removeAll()
    }

    func confirmDeleteSelected() {
        pendingConfirmDelete = false
        let targets = snapshots.filter { selectedSnapshotIDs.contains($0.id) && $0.canDelete }
        guard !targets.isEmpty, !isDeleting else { return }
        isDeleting = true

        Task { [weak self] in
            do {
                let deleted = try await Task.detached(priority: .userInitiated) {
                    try APFSSnapshotManager.deleteSnapshots(targets)
                }.value
                let refreshed: ([APFSSnapshot], APFSVolumeSpaceBreakdown) = await Task.detached(priority: .userInitiated) {
                    (APFSSnapshotManager.listSnapshots(), APFSVolumeSpaceBreakdown.current())
                }.value

                guard let self else { return }
                self.snapshots = refreshed.0
                self.spaceBreakdown = refreshed.1
                self.selectedSnapshotIDs.removeAll()
                self.isDeleting = false
                self.showToast("已删除 \(deleted.count) 个本地快照，磁盘空间统计已刷新")
            } catch PrivilegeError.userCancelled {
                self?.isDeleting = false
            } catch {
                self?.isDeleting = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func confirmThinAllLocalSnapshots() {
        pendingConfirmThinAll = false
        guard !isDeleting else { return }
        isDeleting = true

        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try APFSSnapshotManager.thinAllLocalSnapshots()
                }.value
                let refreshed: ([APFSSnapshot], APFSVolumeSpaceBreakdown) = await Task.detached(priority: .userInitiated) {
                    (APFSSnapshotManager.listSnapshots(), APFSVolumeSpaceBreakdown.current())
                }.value

                guard let self else { return }
                self.snapshots = refreshed.0
                self.spaceBreakdown = refreshed.1
                self.selectedSnapshotIDs.removeAll()
                self.isDeleting = false
                self.showToast("已请求系统释放全部可清除的本地快照")
            } catch PrivilegeError.userCancelled {
                self?.isDeleting = false
            } catch {
                self?.isDeleting = false
                self?.errorMessage = error.localizedDescription
            }
        }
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
