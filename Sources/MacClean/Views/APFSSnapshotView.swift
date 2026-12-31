import MacCleanCore
import SwiftUI

struct APFSSnapshotView: View {
    @ObservedObject var viewModel: SnapshotViewModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        spaceBreakdownCard

                        if !viewModel.hasScanned && !viewModel.isScanning {
                            readyPromptCard
                        } else if viewModel.isScanning {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("正在读取 APFS 卷与 Time Machine 本地快照...")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 140)
                        } else if viewModel.snapshots.isEmpty {
                            emptySnapshotsCard
                        } else {
                            snapshotListSection
                        }
                    }
                    .padding(18)
                }

                if viewModel.isDeleting {
                    ZStack {
                        Color.black.opacity(0.35).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView().scaleEffect(1.15)
                            Text("正在以 Root 权限清理 APFS 本地快照...")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }

                if let toast = viewModel.toastMessage {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.78), in: Capsule())
                            .padding(.bottom, viewModel.selectedSnapshotIDs.isEmpty ? 18 : 66)
                    }
                }
            }

            if !viewModel.selectedSnapshotIDs.isEmpty {
                bottomActionBar
            }
        }
        .alert("操作提示", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("确认删除已选快照？", isPresented: $viewModel.pendingConfirmDelete) {
            Button("取消", role: .cancel) {}
            Button("授权并删除", role: .destructive) {
                viewModel.confirmDeleteSelected()
            }
        } message: {
            Text("将通过管理员权限删除已勾选的 \(viewModel.selectedSnapshotIDs.count) 个本地快照。不会影响你当前的任何文件，仅移除旧时间点快照以释放被占用的“系统数据”空间。")
        }
        .alert("释放全部可清除本地快照？", isPresented: $viewModel.pendingConfirmThinAll) {
            Button("取消", role: .cancel) {}
            Button("授权并释放", role: .destructive) {
                viewModel.confirmThinAllLocalSnapshots()
            }
        } message: {
            Text("将执行 `tmutil thinlocalsnapshots` 请求 macOS 立即回收可清除的 Time Machine 本地快照空间。")
        }
    }

    // MARK: - APFS Space Breakdown Card

    private var spaceBreakdownCard: some View {
        let info = viewModel.spaceBreakdown
        let total = max(1, info.totalBytes)
        let usedFrac = Double(info.strictlyUsedBytes) / Double(total)
        let purgeableFrac = Double(info.purgeableBytes) / Double(total)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("APFS 磁盘空间与“系统可清除空间”透视", systemImage: "internaldrive.fill")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Button {
                    viewModel.scanSnapshots()
                } label: {
                    Label(viewModel.hasScanned ? "刷新快照列表" : "扫描本地快照", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.isScanning || viewModel.isDeleting)
            }

            // Stacked 3-segment capacity bar
            GeometryReader { geo in
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.blue)
                        .frame(width: max(4, geo.size.width * usedFrac))
                    if info.purgeableBytes > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.orange)
                            .frame(width: max(6, geo.size.width * purgeableFrac))
                    }
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.10))
                }
            }
            .frame(height: 12)

            HStack(spacing: 20) {
                metricLegend(color: .blue, title: "实际已用", value: ByteFormat.string(from: info.strictlyUsedBytes))
                metricLegend(color: .orange, title: "可清除空间 (含本地快照/缓存)", value: ByteFormat.string(from: info.purgeableBytes))
                metricLegend(color: .gray.opacity(0.5), title: "立即可用", value: ByteFormat.string(from: info.strictFreeBytes))
                Spacer()
                if info.purgeableBytes > 0 {
                    Button {
                        viewModel.pendingConfirmThinAll = true
                    } label: {
                        Label("请求系统释放本地快照", systemImage: "sparkles")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.orange)
                    .disabled(viewModel.isDeleting)
                }
            }

            Text("说明：当“访达/系统设置”显示的可用空间与空间透镜统计不一致时，差值通常就来自橙色的「可清除空间」（Time Machine 本地快照与 APFS 暂存块）。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func metricLegend(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
            }
        }
    }

    private var readyPromptCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text("排查 APFS 本地快照与“系统数据”膨胀")
                .font(.system(size: 15, weight: .semibold))
            Text("点击上方「扫描本地快照」查看当前磁盘上的所有 Time Machine 与 APFS 快照，勾选后再安全清理。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Button {
                viewModel.scanSnapshots()
            } label: {
                Label("开始扫描本地快照", systemImage: "magnifyingglass")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var emptySnapshotsCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 38))
                .foregroundStyle(.green)
            Text("未检测到本地 APFS 快照")
                .font(.system(size: 14.5, weight: .semibold))
            Text("当前卷没有残留的 Time Machine 或第三方本地快照。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var snapshotListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("检测到的 APFS 快照（共 \(viewModel.snapshots.count) 个）")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                if !viewModel.deletableSnapshots.isEmpty {
                    Button("勾选全部可删快照") {
                        viewModel.selectAllDeletable()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            VStack(spacing: 6) {
                ForEach(viewModel.snapshots) { snap in
                    snapshotRow(snap)
                }
            }
        }
    }

    private func snapshotRow(_ snap: APFSSnapshot) -> some View {
        let isSelected = viewModel.selectedSnapshotIDs.contains(snap.id)

        return HStack(spacing: 12) {
            Button {
                viewModel.toggleSelection(snap)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(snap.canDelete ? 0.6 : 0.2))
            }
            .buttonStyle(.plain)
            .disabled(!snap.canDelete)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(snap.name)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if snap.isSystemSealed {
                        badge("系统启动快照 (受保护)", color: .gray)
                    } else if snap.isTimeMachine {
                        badge("Time Machine 本地快照", color: .orange)
                    } else {
                        badge("APFS 快照", color: .blue)
                    }

                    if snap.purgeable && !snap.isSystemSealed {
                        badge("可清除", color: .green)
                    }
                }

                HStack(spacing: 12) {
                    if !snap.createdDateString.isEmpty {
                        Text("时间：\(snap.createdDateString)")
                    }
                    if !snap.xid.isEmpty {
                        Text("XID: \(snap.xid)")
                    }
                    if !snap.uuid.isEmpty {
                        Text("UUID: \(snap.uuid.prefix(8))...")
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.toggleSelection(snap)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var bottomActionBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                Text("已勾选 \(viewModel.selectedSnapshotIDs.count) 个 APFS 本地快照")
                    .font(.system(size: 13, weight: .semibold))
            }

            Spacer()

            let allDeletableSelected = !viewModel.deletableSnapshots.isEmpty
                && viewModel.deletableSnapshots.allSatisfy { viewModel.selectedSnapshotIDs.contains($0.id) }
            Button(allDeletableSelected ? "取消全选" : "全选可删快照") {
                if allDeletableSelected {
                    viewModel.clearSelection()
                } else {
                    viewModel.selectAllDeletable()
                }
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isDeleting || viewModel.deletableSnapshots.isEmpty)

            Button("清空选择") {
                viewModel.clearSelection()
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isDeleting)

            Button(role: .destructive) {
                viewModel.pendingConfirmDelete = true
            } label: {
                Label("删除已选快照 (需 Root)", systemImage: "trash.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(viewModel.isDeleting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}
