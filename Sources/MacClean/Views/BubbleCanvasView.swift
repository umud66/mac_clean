import MacCleanCore
import SwiftUI

struct BubbleCanvasView: View {
    @ObservedObject var viewModel: SpaceLensViewModel
    @State private var cachedBubbles: [BubbleItem] = []
    @State private var lastCanvasSize: CGSize = .zero

    var body: some View {
        ZStack {
            // CleanMyMac Space Lens atmospheric backdrop
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.11, blue: 0.20),
                    Color(red: 0.11, green: 0.13, blue: 0.26),
                    Color(red: 0.07, green: 0.09, blue: 0.17)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Subtle radial spotlight
            RadialGradient(
                colors: [Color(red: 0.25, green: 0.45, blue: 0.95).opacity(0.18), .clear],
                center: .center,
                startRadius: 20,
                endRadius: 380
            )

            if viewModel.displayedChildren.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "circle.hexagongrid")
                        .font(.system(size: 52, weight: .thin))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(viewModel.rootNode == nil ? "空间透镜已就绪" : "此目录下没有可展示的项目")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    if viewModel.rootNode == nil {
                        Text("从左侧选择一个快速扫描入口，或点击下方按钮手动开始扫描")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.62))
                        HStack(spacing: 10) {
                            Button {
                                viewModel.startScan(path: FileManager.default.homeDirectoryForCurrentUser.path)
                            } label: {
                                Label("扫描个人主目录 (~)", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)

                            Button {
                                viewModel.chooseFolderAndScan()
                            } label: {
                                Label("选择目录...", systemImage: "folder.badge.plus")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                        .padding(.top, 4)
                    }
                }
            } else {
                GeometryReader { geo in
                    ZStack {
                        ForEach(cachedBubbles) { bubble in
                            BubbleNodeView(
                                bubble: bubble,
                                isHovered: viewModel.hoveredNodeID == bubble.id,
                                isSelected: bubble.node.map { viewModel.selectedPaths.contains($0.path) } ?? false,
                                onHover: { hovering in
                                    if hovering {
                                        viewModel.hoveredNodeID = bubble.id
                                    } else if viewModel.hoveredNodeID == bubble.id {
                                        viewModel.hoveredNodeID = nil
                                    }
                                },
                                onPrimaryTap: {
                                    guard let node = bubble.node else { return }
                                    if node.isDirectory {
                                        viewModel.navigateTo(node)
                                    } else if !node.isMountPoint && !FileDeleter.isProtectedPath(node.path) {
                                        viewModel.toggleSelection(for: node.path)
                                    }
                                },
                                onToggleSelect: {
                                    guard let node = bubble.node,
                                          !node.isMountPoint,
                                          !FileDeleter.isProtectedPath(node.path) else { return }
                                    viewModel.toggleSelection(for: node.path)
                                },
                                onRootScan: {
                                    if let node = bubble.node {
                                        viewModel.rescanAsRoot(path: node.path)
                                    }
                                },
                                onRevealInFinder: {
                                    if let node = bubble.node {
                                        viewModel.revealInFinder(path: node.path)
                                    }
                                },
                                onTrash: {
                                    if let node = bubble.node {
                                        viewModel.requestDelete(paths: [node.path], mode: .moveToTrash)
                                    }
                                },
                                onPermanentDelete: {
                                    if let node = bubble.node {
                                        viewModel.requestDelete(paths: [node.path], mode: .permanentDelete)
                                    }
                                }
                            )
                            .position(bubble.center)
                        }
                    }
                    .animation(.spring(response: 0.36, dampingFraction: 0.84), value: viewModel.currentPath)
                    .onAppear {
                        recomputeBubbles(size: geo.size)
                    }
                    .onChange(of: geo.size) { _, newSize in
                        if abs(newSize.width - lastCanvasSize.width) > 2 || abs(newSize.height - lastCanvasSize.height) > 2 {
                            recomputeBubbles(size: newSize)
                        }
                    }
                    .onChange(of: viewModel.childrenRevision) { _, _ in
                        recomputeBubbles(size: geo.size)
                    }
                }
            }

            // Legend overlay at bottom-right
            VStack {
                Spacer()
                HStack {
                    if let hoveredID = viewModel.hoveredNodeID,
                       let hovered = viewModel.displayedChildren.first(where: { $0.id == hoveredID }) {
                        hoveredInspectorPill(hovered)
                    }
                    Spacer()
                    legendPill
                }
                .padding(14)
            }
        }
        .clipped()
    }

    private func recomputeBubbles(size: CGSize) {
        lastCanvasSize = size
        cachedBubbles = BubbleLayout.layout(
            nodes: viewModel.displayedChildren,
            in: size,
            useAllocatedSize: viewModel.scanOptions.useAllocatedSize,
            maxBubbles: 22
        )
    }

    private func hoveredInspectorPill(_ node: FileNode) -> some View {
        HStack(spacing: 8) {
            Text(node.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(ByteFormat.string(from: node.displaySize(useAllocated: viewModel.scanOptions.useAllocatedSize)))
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(red: 0.62, green: 0.84, blue: 1.0))
            if let target = node.symlinkTarget {
                Text("→ \(target)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(node.isBrokenSymlink ? .red : .teal)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.55), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .frame(maxWidth: 420, alignment: .leading)
    }

    private var legendPill: some View {
        HStack(spacing: 10) {
            legendDot(color: Color(red: 0.30, green: 0.62, blue: 1.0), label: "目录 (点击进入)")
            legendDot(color: Color(red: 0.65, green: 0.44, blue: 0.98), label: "文件")
            legendDot(color: .teal, label: "软链接")
            legendDot(color: .orange, label: "需 Root")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
        }
    }
}

private struct BubbleNodeView: View {
    let bubble: BubbleItem
    let isHovered: Bool
    let isSelected: Bool
    let onHover: (Bool) -> Void
    let onPrimaryTap: () -> Void
    let onToggleSelect: () -> Void
    let onRootScan: () -> Void
    let onRevealInFinder: () -> Void
    let onTrash: () -> Void
    let onPermanentDelete: () -> Void

    private var diameter: CGFloat { bubble.radius * 2 }

    var body: some View {
        ZStack {
            // Main glowing sphere
            Circle()
                .fill(
                    RadialGradient(
                        colors: gradientColors,
                        center: UnitPoint(x: 0.32, y: 0.28),
                        startRadius: diameter * 0.05,
                        endRadius: diameter * 0.65
                    )
                )
                .shadow(
                    color: glowColor.opacity(isHovered ? 0.55 : 0.24),
                    radius: isHovered ? 16 : 8,
                    x: 0,
                    y: 4
                )

            // Rim / dashed ring for symlinks
            if bubble.node?.isSymlink == true {
                Circle()
                    .strokeBorder(
                        (bubble.node?.isBrokenSymlink == true ? Color.red : Color.teal).opacity(0.9),
                        style: StrokeStyle(lineWidth: 2, dash: [5, 4])
                    )
            } else {
                Circle()
                    .strokeBorder(
                        isSelected
                            ? Color.white
                            : (isHovered ? Color.white.opacity(0.85) : Color.white.opacity(0.24)),
                        lineWidth: isSelected ? 2.5 : (isHovered ? 2 : 1)
                    )
            }

            // Content inside bubble (adapts to radius)
            VStack(spacing: 2) {
                if bubble.radius >= 34 {
                    bubbleIcon
                        .font(.system(size: min(22, bubble.radius * 0.28), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }

                if bubble.radius >= 28 {
                    Text(bubble.title)
                        .font(.system(size: min(13, max(9.5, bubble.radius * 0.17)), weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(bubble.radius >= 55 ? 2 : 1)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                }

                if bubble.radius >= 24 {
                    Text(bubble.node?.isPermissionDenied == true ? "需 Root" : ByteFormat.string(from: bubble.size))
                        .font(.system(size: min(11.5, max(8.5, bubble.radius * 0.145)), weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }
            }

            // Selection checkmark badge
            if isSelected {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white, Color.accentColor)
                            .shadow(radius: 2)
                    }
                    Spacer()
                }
                .padding(max(4, bubble.radius * 0.14))
            }
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(isHovered ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .onHover(perform: onHover)
        .onTapGesture {
            onPrimaryTap()
        }
        .contextMenu {
            if let node = bubble.node {
                if node.isDirectory {
                    Button(node.isPermissionDenied ? "使用 Root 权限扫描此目录" : "进入此目录") {
                        if node.isPermissionDenied {
                            onRootScan()
                        } else {
                            onPrimaryTap()
                        }
                    }
                    if !node.isPermissionDenied {
                        Button("使用 Root 权限重新扫描此目录") {
                            onRootScan()
                        }
                    }
                    Divider()
                }
                if !node.isMountPoint && !FileDeleter.isProtectedPath(node.path) {
                    Button(isSelected ? "取消勾选清理" : "勾选加入清理列表") {
                        onToggleSelect()
                    }
                }
                Button("在访达中显示") {
                    onRevealInFinder()
                }
                if !node.isMountPoint && !FileDeleter.isProtectedPath(node.path) {
                    Divider()
                    Button("移至废纸篓") {
                        onTrash()
                    }
                    Button("永久删除...", role: .destructive) {
                        onPermanentDelete()
                    }
                }
            }
        }
    }

    private var gradientColors: [Color] {
        guard let node = bubble.node else {
            return [Color.white.opacity(0.28), Color.gray.opacity(0.32)]
        }
        if node.isPermissionDenied {
            return [Color(red: 0.98, green: 0.65, blue: 0.24), Color(red: 0.78, green: 0.36, blue: 0.10)]
        }
        switch node.kind {
        case .directory:
            return [Color(red: 0.30, green: 0.68, blue: 1.0), Color(red: 0.14, green: 0.34, blue: 0.80)]
        case .file:
            return [Color(red: 0.68, green: 0.48, blue: 1.0), Color(red: 0.38, green: 0.22, blue: 0.74)]
        case .symlink(_, let isBroken):
            if isBroken {
                return [Color(red: 0.95, green: 0.35, blue: 0.38), Color(red: 0.62, green: 0.14, blue: 0.20)]
            }
            return [Color(red: 0.18, green: 0.78, blue: 0.74), Color(red: 0.08, green: 0.44, blue: 0.50)]
        case .mountPoint:
            return [Color.gray.opacity(0.65), Color.gray.opacity(0.35)]
        }
    }

    private var glowColor: Color {
        gradientColors.first ?? .blue
    }

    @ViewBuilder
    private var bubbleIcon: some View {
        if let node = bubble.node {
            if node.isPermissionDenied {
                Image(systemName: "lock.fill")
            } else {
                switch node.kind {
                case .directory:
                    Image(systemName: "folder.fill")
                case .file:
                    Image(systemName: "doc.fill")
                case .symlink:
                    Image(systemName: "link")
                case .mountPoint:
                    Image(systemName: "externaldrive.fill")
                }
            }
        } else {
            Image(systemName: "ellipsis.circle.fill")
        }
    }
}
