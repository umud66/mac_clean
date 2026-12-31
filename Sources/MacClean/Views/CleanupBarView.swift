import MacCleanCore
import SwiftUI

struct CleanupBarView: View {
    @ObservedObject var viewModel: SpaceLensViewModel

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                Text("已勾选 \(viewModel.selectedPaths.count) 项")
                    .font(.system(size: 13, weight: .semibold))
                Text("·")
                    .foregroundStyle(.secondary)
                Text("预计释放 \(ByteFormat.string(from: viewModel.selectedTotalSize))")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
            }

            Spacer()

            Button("清空选择") {
                viewModel.clearSelection()
            }
            .buttonStyle(.bordered)

            Button {
                viewModel.requestDelete(paths: Array(viewModel.selectedPaths), mode: .moveToTrash)
            } label: {
                Label("移至废纸篓", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)

            Button(role: .destructive) {
                viewModel.requestDelete(paths: Array(viewModel.selectedPaths), mode: .permanentDelete)
            } label: {
                Label("永久删除", systemImage: "trash.slash")
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}
