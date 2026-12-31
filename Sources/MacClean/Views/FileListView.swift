import MacCleanCore
import SwiftUI

struct FileListView: View {
    @ObservedObject var viewModel: SpaceLensViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Search & summary strip
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("过滤当前目录...", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !viewModel.searchText.isEmpty {
                        Button {
                            viewModel.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                if let current = viewModel.currentNode {
                    if !viewModel.selectableDisplayedPaths.isEmpty {
                        Button(viewModel.isAllDisplayedSelected ? "取消全选" : "全选") {
                            viewModel.toggleSelectAllInCurrentDirectory()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Text("\(viewModel.displayedChildren.count) 项")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(ByteFormat.string(from: current.displaySize(useAllocated: viewModel.scanOptions.useAllocatedSize)))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            // File rows
            if viewModel.displayedChildren.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(viewModel.searchText.isEmpty ? "当前目录为空" : "没有匹配的文件或目录")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let parentTotal = max(
                    1,
                    viewModel.currentNode?.displaySize(useAllocated: viewModel.scanOptions.useAllocatedSize) ?? 1
                )

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(viewModel.displayedChildren) { node in
                            FileRowView(
                                node: node,
                                parentTotalSize: parentTotal,
                                useAllocatedSize: viewModel.scanOptions.useAllocatedSize,
                                isSelected: viewModel.selectedPaths.contains(node.path),
                                isHovered: viewModel.hoveredNodeID == node.id,
                                onToggleSelect: {
                                    viewModel.toggleSelection(for: node.path)
                                },
                                onOpen: {
                                    viewModel.navigateTo(node)
                                },
                                onRootScan: {
                                    viewModel.rescanAsRoot(path: node.path)
                                },
                                onRevealInFinder: {
                                    viewModel.revealInFinder(path: node.path)
                                },
                                onCopyPath: {
                                    viewModel.copyPath(node.path)
                                },
                                onTrash: {
                                    viewModel.requestDelete(paths: [node.path], mode: .moveToTrash)
                                },
                                onPermanentDelete: {
                                    viewModel.requestDelete(paths: [node.path], mode: .permanentDelete)
                                }
                            )
                            .onHover { hovering in
                                if hovering {
                                    viewModel.hoveredNodeID = node.id
                                } else if viewModel.hoveredNodeID == node.id {
                                    viewModel.hoveredNodeID = nil
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }
}

private struct FileRowView: View {
    let node: FileNode
    let parentTotalSize: UInt64
    let useAllocatedSize: Bool
    let isSelected: Bool
    let isHovered: Bool
    let onToggleSelect: () -> Void
    let onOpen: () -> Void
    let onRootScan: () -> Void
    let onRevealInFinder: () -> Void
    let onCopyPath: () -> Void
    let onTrash: () -> Void
    let onPermanentDelete: () -> Void

    private var nodeSize: UInt64 {
        node.displaySize(useAllocated: useAllocatedSize)
    }

    private var sizeFraction: Double {
        guard parentTotalSize > 0 else { return 0 }
        return min(1.0, Double(nodeSize) / Double(parentTotalSize))
    }

    var body: some View {
        HStack(spacing: 8) {
                // Selection checkbox (disabled for mount points or protected paths)
                let canSelect = !node.isMountPoint && !FileDeleter.isProtectedPath(node.path)
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(canSelect ? 0.6 : 0.2))
                }
                .buttonStyle(.plain)
                .disabled(!canSelect)

                // Node icon
                nodeIcon
                    .frame(width: 20, height: 20)

                // Name + badges + symlink target
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(node.name)
                            .font(.system(size: 12.5, weight: node.isDirectory ? .medium : .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if node.isPermissionDenied {
                            badge("需 Root 权限", color: .orange)
                        }
                        if node.isSymlink {
                            badge(node.isBrokenSymlink ? "失效软链接" : "软链接", color: node.isBrokenSymlink ? .red : .teal)
                        }
                        if node.isHardlinkDuplicate {
                            badge("硬链接去重", color: .purple)
                        }
                        if node.isMountPoint {
                            badge("挂载卷", color: .gray)
                        }
                    }

                    if let target = node.symlinkTarget {
                        Text("→ \(target)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(node.isBrokenSymlink ? .red.opacity(0.85) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if node.isDirectory && !node.isPermissionDenied {
                        Text("\(node.children.count) 项")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                // Size + chevron
                HStack(spacing: 6) {
                    Text(node.isPermissionDenied ? "受限" : ByteFormat.string(from: nodeSize))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(node.isPermissionDenied ? .orange : .primary)

                    if node.isDirectory {
                        Image(systemName: node.isPermissionDenied ? "lock.fill" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(node.isPermissionDenied ? .orange : .secondary)
                            .frame(width: 12)
                    } else {
                        Spacer().frame(width: 12)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        .background {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(barColor.opacity(isHovered ? 0.22 : 0.11))
                    .scaleEffect(x: max(0.001, sizeFraction), y: 1.0, anchor: .leading)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isHovered ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if node.isDirectory {
                onOpen()
            }
        }
        .onTapGesture(count: 1) {
            if node.isDirectory {
                onOpen()
            } else if !node.isMountPoint && !FileDeleter.isProtectedPath(node.path) {
                onToggleSelect()
            }
        }
        .contextMenu {
            if node.isDirectory {
                Button(node.isPermissionDenied ? "使用 Root 权限扫描此目录" : "进入此目录") {
                    if node.isPermissionDenied {
                        onRootScan()
                    } else {
                        onOpen()
                    }
                }
                if !node.isPermissionDenied {
                    Button("使用 Root 权限重新扫描此目录") {
                        onRootScan()
                    }
                }
                Divider()
            }

            Button("在访达中显示") {
                onRevealInFinder()
            }
            Button("复制完整路径") {
                onCopyPath()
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

    private var barColor: Color {
        if node.isPermissionDenied { return .orange }
        if node.isSymlink { return node.isBrokenSymlink ? .red : .teal }
        if node.isDirectory { return .blue }
        return .purple
    }

    @ViewBuilder
    private var nodeIcon: some View {
        switch node.kind {
        case .directory:
            Image(systemName: node.isPermissionDenied ? "folder.fill.badge.questionmark" : "folder.fill")
                .font(.system(size: 15))
                .foregroundStyle(node.isPermissionDenied ? .orange : Color(red: 0.28, green: 0.62, blue: 0.98))
        case .file:
            Image(systemName: "doc.fill")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        case .symlink(_, let isBroken):
            Image(systemName: isBroken ? "link.badge.plus" : "arrow.triangle.turn.up.right.diamond.fill")
                .font(.system(size: 14))
                .foregroundStyle(isBroken ? .red : .teal)
        case .mountPoint:
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 14))
                .foregroundStyle(.gray)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}
