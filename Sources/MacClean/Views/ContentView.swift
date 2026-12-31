import MacCleanCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: SpaceLensViewModel
    @ObservedObject var cleanupViewModel: SmartCleanupViewModel
    @ObservedObject var snapshotViewModel: SnapshotViewModel
    @ObservedObject var fanViewModel: FanControlViewModel
    @State private var selectedSection: AppSection = .spaceLens

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(
                viewModel: viewModel,
                fanViewModel: fanViewModel,
                selectedSection: $selectedSection
            )

            Divider()

            if selectedSection == .fanControl {
                FanControlView(viewModel: fanViewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedSection == .smartCleanup {
                SmartCleanupView(
                    viewModel: cleanupViewModel,
                    snapshotViewModel: snapshotViewModel
                ) { path in
                    selectedSection = .spaceLens
                    viewModel.startScan(path: path)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    topNavigationBar
                    Divider()

                    // Main Space Lens split: Left File List + Right Bubble Map
                    ZStack {
                        HSplitView {
                            FileListView(viewModel: viewModel)
                                .frame(minWidth: 340, idealWidth: 410, maxWidth: 540)

                            BubbleCanvasView(viewModel: viewModel)
                                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                        }

                        if viewModel.isScanning {
                            scanningOverlay
                        } else if viewModel.isDeleting {
                            deletingOverlay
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
                                    .shadow(radius: 8)
                                    .padding(.bottom, viewModel.selectedPaths.isEmpty ? 18 : 66)
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .animation(.easeInOut(duration: 0.2), value: viewModel.toastMessage)
                        }
                    }

                    if !viewModel.selectedPaths.isEmpty {
                        CleanupBarView(viewModel: viewModel)
                    }
                }
            }
        }
        .alert("操作提示", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("确认永久删除？", isPresented: Binding(
            get: { viewModel.pendingPermanentDeletePaths != nil },
            set: { if !$0 { viewModel.pendingPermanentDeletePaths = nil } }
        )) {
            Button("取消", role: .cancel) {
                viewModel.pendingPermanentDeletePaths = nil
            }
            Button("永久删除", role: .destructive) {
                viewModel.confirmPermanentDelete()
            }
        } message: {
            let count = viewModel.pendingPermanentDeletePaths?.count ?? 0
            Text("将永久删除 \(count) 个项目且无法从废纸篓恢复。软链接仅删除链接本身，不会影响目标文件。")
        }
        .alert("需要管理员 (Root) 权限", isPresented: Binding(
            get: { viewModel.pendingRootDelete != nil },
            set: { if !$0 { viewModel.pendingRootDelete = nil } }
        )) {
            Button("取消", role: .cancel) {
                viewModel.pendingRootDelete = nil
            }
            Button("授权并继续") {
                viewModel.confirmRootDelete()
            }
        } message: {
            let count = viewModel.pendingRootDelete?.paths.count ?? 0
            let action = viewModel.pendingRootDelete?.mode == .permanentDelete ? "永久删除" : "移至废纸篓"
            Text("有 \(count) 个项目因权限不足无法\(action)。是否弹出系统管理员授权窗口以 Root 权限执行？")
        }
        .alert("目录受权限保护", isPresented: Binding(
            get: { viewModel.pendingRootScanPath != nil },
            set: { if !$0 { viewModel.pendingRootScanPath = nil } }
        )) {
            Button("取消", role: .cancel) {
                viewModel.pendingRootScanPath = nil
            }
            Button("以 Root 权限扫描") {
                if let path = viewModel.pendingRootScanPath {
                    viewModel.pendingRootScanPath = nil
                    viewModel.rescanAsRoot(path: path)
                }
            }
        } message: {
            Text("当前账户没有权限读取目录：\n\(viewModel.pendingRootScanPath ?? "")\n\n是否使用管理员权限扫描此目录？")
        }
    }

    private var topNavigationBar: some View {
        HStack(spacing: 10) {
            // Back / Up button
            Button {
                viewModel.navigateUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.bordered)
            .disabled(!viewModel.canNavigateUp)
            .help("返回上一级目录 (⌘↑)")

            // Breadcrumbs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(viewModel.breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            viewModel.navigateToPath(crumb.path)
                        } label: {
                            Text(crumb.name)
                                .font(.system(size: 12.5, weight: idx == viewModel.breadcrumbs.count - 1 ? .semibold : .regular))
                                .foregroundStyle(idx == viewModel.breadcrumbs.count - 1 ? .primary : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    idx == viewModel.breadcrumbs.count - 1
                                        ? Color.primary.opacity(0.07)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            // Scan metadata chips
            if let stats = viewModel.scanStats {
                HStack(spacing: 8) {
                    if stats.symlinkCount > 0 {
                        statChip(
                            icon: "link",
                            text: "\(stats.symlinkCount) 软链接",
                            color: stats.brokenSymlinkCount > 0 ? .red : .teal
                        )
                    }
                    if stats.hardlinkDuplicateCount > 0 {
                        statChip(
                            icon: "square.on.square",
                            text: "去重 \(stats.hardlinkDuplicateCount)",
                            color: .purple
                        )
                    }
                    if stats.scannedAsRoot {
                        statChip(icon: "checkmark.shield.fill", text: "Root 模式", color: .green)
                    }
                }
            }

            // Root Rescan Button (highlighted when restricted directories exist)
            Button {
                viewModel.rescanAsRoot(path: viewModel.currentPath)
            } label: {
                Label(
                    viewModel.hasPermissionDeniedInCurrentView ? "Root 权限扫描 (发现受限)" : "Root 扫描",
                    systemImage: "lock.shield.fill"
                )
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .tint(viewModel.hasPermissionDeniedInCurrentView ? .orange : .secondary)
            .disabled(viewModel.isScanning)
            .help("以管理员 (Root) 权限重新扫描当前目录 (⇧⌘R)")

            // Normal Rescan
            Button {
                viewModel.rescanCurrent()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isScanning)
            .help("重新扫描当前目录 (⌘R)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func statChip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }

    private var deletingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                if viewModel.isElevating {
                    ProgressView()
                        .scaleEffect(1.15)
                } else {
                    ProgressView(value: viewModel.deleteProgressFraction)
                        .frame(width: 300)
                }

                Text(viewModel.isElevating ? "正在以 Root 权限清理..." : "正在后台异步清理...")
                    .font(.system(size: 15, weight: .semibold))

                Text(viewModel.deleteProgressText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 380)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(radius: 20)
        }
    }

    private var scanningOverlay: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.25)
                    .controlSize(.large)

                Text(viewModel.isElevating ? "正在以 Root 权限扫描..." : "正在扫描磁盘空间...")
                    .font(.system(size: 16, weight: .semibold))

                if let progress = viewModel.scanProgress {
                    VStack(spacing: 5) {
                        if !viewModel.isElevating {
                            Text("已扫描 \(progress.scannedItems) 项 · \(ByteFormat.string(from: progress.scannedBytes))")
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text(progress.currentPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 420)
                    }
                }

                if !viewModel.isElevating {
                    Button("取消扫描") {
                        viewModel.cancelScan()
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
                }
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(radius: 24)
        }
    }
}
