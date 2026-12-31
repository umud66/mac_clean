import MacCleanCore
import SwiftUI

enum CleanupSubTab: String, CaseIterable, Identifiable {
    case rules = "内置规则清理"
    case snapshots = "APFS 快照与可清除空间"
    var id: String { rawValue }
}

struct SmartCleanupView: View {
    @ObservedObject var viewModel: SmartCleanupViewModel
    @ObservedObject var snapshotViewModel: SnapshotViewModel
    @State private var selectedTab: CleanupSubTab = .rules
    let onInspectInSpaceLens: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if selectedTab == .snapshots {
                APFSSnapshotView(viewModel: snapshotViewModel)
            } else {
                ZStack {
                    if !viewModel.hasScanned && !viewModel.isScanning {
                        readyView
                    } else if viewModel.isScanning {
                        scanningView
                    } else if viewModel.matches.isEmpty {
                        emptyResultView
                    } else {
                        resultsListView
                    }

                    if viewModel.isDeleting {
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
                                .padding(.bottom, viewModel.selectedRuleIDs.isEmpty ? 18 : 66)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .animation(.easeInOut(duration: 0.2), value: viewModel.toastMessage)
                    }
                }

                if !viewModel.selectedRuleIDs.isEmpty {
                    cleanupActionBar
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("操作提示", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("确认永久删除？", isPresented: Binding(
            get: { viewModel.pendingPermanentDeleteRuleIDs != nil },
            set: { if !$0 { viewModel.pendingPermanentDeleteRuleIDs = nil } }
        )) {
            Button("取消", role: .cancel) { viewModel.pendingPermanentDeleteRuleIDs = nil }
            Button("永久删除", role: .destructive) { viewModel.confirmPermanentDelete() }
        } message: {
            Text("将永久删除已勾选规则命中的文件且无法从废纸篓恢复，软链接仅移除链接本身。")
        }
        .alert("需要管理员 (Root) 权限", isPresented: Binding(
            get: { viewModel.pendingRootDelete != nil },
            set: { if !$0 { viewModel.pendingRootDelete = nil } }
        )) {
            Button("取消", role: .cancel) { viewModel.pendingRootDelete = nil }
            Button("授权并继续") { viewModel.confirmRootDelete() }
        } message: {
            let count = viewModel.pendingRootDelete?.paths.count ?? 0
            Text("有 \(count) 个受系统权限保护的缓存项目需要管理员授权才能清理，是否继续？")
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Picker("", selection: $selectedTab) {
                ForEach(CleanupSubTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 320)

            Spacer()

            if selectedTab == .rules {
                if viewModel.hasScanned && !viewModel.matches.isEmpty {
                    Button(viewModel.isAllSelected ? "取消全选" : "全选") {
                        viewModel.toggleSelectAll()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("勾选安全项") {
                        viewModel.selectAllSafe()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    viewModel.startScan()
                } label: {
                    Label(viewModel.hasScanned ? "重新扫描" : "开始智能扫描", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isScanning || viewModel.isDeleting)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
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

    private var readyView: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: 48))
                .foregroundStyle(
                    LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            Text("内置 \(CleanupRule.builtInRules.count) 条 macOS 常见缓存与开发垃圾规则")
                .font(.system(size: 16, weight: .semibold))
            Text("涵盖系统日志、Xcode、Homebrew、npm/pnpm/pip/Cargo/Gradle、浏览器缓存、微信/办公软件缓存与安装包。\n仅扫描不自动删除，全部交由你勾选确认。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            Button {
                viewModel.startScan()
            } label: {
                Label("开始智能扫描", systemImage: "play.fill")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanningView: some View {
        VStack(spacing: 14) {
            ProgressView(value: viewModel.scanProgressFraction)
                .frame(width: 320)
            Text("正在扫描内置清理规则...")
                .font(.system(size: 15, weight: .semibold))
            Text(viewModel.scanProgressText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
            Button("取消扫描") {
                viewModel.cancelScan()
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyResultView: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("非常干净！未发现可清理的缓存垃圾")
                .font(.system(size: 15, weight: .semibold))
            Text("你也可以切换到「空间透镜」逐个目录深入分析大文件。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultsListView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Summary strip
                HStack(spacing: 12) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.blue)
                    Text("共扫描到 \(viewModel.matches.count) 项可清理规则，合计占用")
                        .font(.system(size: 13))
                    Text(ByteFormat.string(from: viewModel.totalFoundBytes))
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundStyle(.blue)
                    Spacer()
                    Text("提示：带「运行中」标记的软件建议先退出再清理")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                ForEach(viewModel.groupedMatches, id: \.category.id) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: group.category.systemImage)
                                .foregroundStyle(Color.accentColor)
                            Text(group.category.rawValue)
                                .font(.system(size: 13.5, weight: .bold))
                            let catTotal = group.items.reduce(UInt64(0)) { $0 &+ $1.totalBytes }
                            Text(ByteFormat.string(from: catTotal))
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 4)

                        VStack(spacing: 6) {
                            ForEach(group.items) { match in
                                ruleRow(match)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func ruleRow(_ match: CleanupRuleMatch) -> some View {
        let isSelected = viewModel.selectedRuleIDs.contains(match.id)
        let isRunning = viewModel.isAppRunning(for: match.rule)

        return HStack(spacing: 12) {
            Button {
                viewModel.toggleRule(match.id)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(match.rule.name)
                        .font(.system(size: 13, weight: .semibold))

                    safetyBadge(match.rule.safety)

                    if isRunning {
                        Text("应用运行中")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }

                    if match.permissionDeniedCount > 0 {
                        Text("部分需 Root")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.purple.opacity(0.16), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }

                Text(match.rule.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Text("命中 \(match.matchedPaths.count) 处路径（共 \(match.itemCount) 项）")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            Spacer(minLength: 10)

            if let inspectPath = match.primaryInspectPath {
                Button {
                    onInspectInSpaceLens(inspectPath)
                } label: {
                    Label("透镜查看", systemImage: "circle.hexagongrid")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("在空间透镜中展开此目录")
            }

            Text(ByteFormat.string(from: match.totalBytes))
                .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                .frame(width: 82, alignment: .trailing)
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
            viewModel.toggleRule(match.id)
        }
    }

    private func safetyBadge(_ safety: CleanupSafetyLevel) -> some View {
        let color: Color
        switch safety {
        case .safe: color = .green
        case .moderate: color = .orange
        case .caution: color = .red
        }
        return Text(safety.displayName)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var cleanupActionBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                Text("已勾选 \(viewModel.selectedRuleIDs.count) 项规则")
                    .font(.system(size: 13, weight: .semibold))
                Text("·")
                    .foregroundStyle(.secondary)
                Text("预计释放 \(ByteFormat.string(from: viewModel.selectedBytes))")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
            }

            Spacer()

            Button(viewModel.isAllSelected ? "取消全选" : "全选") {
                viewModel.toggleSelectAll()
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isElevating || viewModel.isDeleting)

            Button("清空选择") {
                viewModel.clearSelection()
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isElevating || viewModel.isDeleting)

            Button {
                viewModel.requestCleanup(mode: .moveToTrash)
            } label: {
                Label("移至废纸篓", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.isElevating || viewModel.isDeleting)

            Button(role: .destructive) {
                viewModel.requestCleanup(mode: .permanentDelete)
            } label: {
                Label("永久删除", systemImage: "trash.slash")
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(viewModel.isElevating || viewModel.isDeleting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}
