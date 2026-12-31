import MacCleanCore
import SwiftUI

struct SidebarView: View {
    @ObservedObject var viewModel: SpaceLensViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // App Brand Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.25, green: 0.56, blue: 0.98), Color(red: 0.48, green: 0.30, blue: 0.96)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: "circle.hexagongrid.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("MacClean")
                        .font(.system(size: 15, weight: .bold))
                    Text("空间透镜 Space Lens")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            // Disk Capacity Card
            diskOverviewCard
                .padding(.horizontal, 12)

            // Custom Directory Picker Button
            Button {
                viewModel.chooseFolderAndScan()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13, weight: .medium))
                    Text("选择任意目录扫描...")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text("⌘O")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)

            // Quick Scan Presets
            Text("快速扫描入口")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 2)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(viewModel.presets) { preset in
                        presetRow(preset)
                    }
                }
                .padding(.horizontal, 10)
            }

            Divider()
                .padding(.horizontal, 12)

            // Scan Options
            VStack(alignment: .leading, spacing: 8) {
                Text("扫描引擎选项")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Toggle(isOn: $viewModel.scanOptions.stayOnSameVolume) {
                    Text("同卷保护 (跳过 /Volumes 等挂载点)")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.checkbox)

                Toggle(isOn: $viewModel.scanOptions.deduplicateHardlinks) {
                    Text("硬链接去重 (按 inode 去重)")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.checkbox)

                Toggle(isOn: $viewModel.scanOptions.useAllocatedSize) {
                    Text("按磁盘实际占用计算 (Blocks)")
                        .font(.system(size: 11.5))
                }
                .toggleStyle(.checkbox)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .frame(width: 248)
        .background(.ultraThinMaterial)
    }

    private var diskOverviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "internaldrive.fill")
                    .foregroundStyle(.blue)
                Text(viewModel.diskInfo.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(Int(viewModel.diskInfo.usedFraction * 100))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(viewModel.diskInfo.usedFraction > 0.85 ? .orange : .secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: viewModel.diskInfo.usedFraction > 0.85
                                    ? [.orange, .red]
                                    : [Color(red: 0.25, green: 0.62, blue: 0.99), Color(red: 0.56, green: 0.36, blue: 0.96)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, geo.size.width * viewModel.diskInfo.usedFraction))
                }
            }
            .frame(height: 6)

            HStack {
                Text("已用 \(ByteFormat.string(from: viewModel.diskInfo.usedBytes))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("可用 \(ByteFormat.string(from: viewModel.diskInfo.availableBytes))")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func presetRow(_ preset: QuickScanPreset) -> some View {
        let isActive = viewModel.rootNode?.path == preset.path
        return Button {
            viewModel.startScan(path: preset.path)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: preset.systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(isActive ? Color.white : Color.accentColor)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(preset.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if preset.requiresElevationHint {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 10))
                                .foregroundStyle(isActive ? .white.opacity(0.85) : .orange)
                        }
                    }
                    Text(preset.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isActive ? .white.opacity(0.8) : .secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isActive ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .foregroundStyle(isActive ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
