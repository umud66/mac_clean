import AppKit
import MacCleanCore
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case spaceLens = "空间透镜"
    case smartCleanup = "智能清理"
    case fanControl = "风扇温控"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .spaceLens: return "circle.hexagongrid.fill"
        case .smartCleanup: return "sparkles"
        case .fanControl: return "fan.fill"
        }
    }
}

struct MacCleanApp: App {
    @StateObject private var spaceLensVM = SpaceLensViewModel()
    @StateObject private var smartCleanupVM = SmartCleanupViewModel()
    @StateObject private var snapshotVM = SnapshotViewModel()
    @StateObject private var fanControlVM = FanControlViewModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("MacClean", id: "main") {
            ContentView(
                viewModel: spaceLensVM,
                cleanupViewModel: smartCleanupVM,
                snapshotViewModel: snapshotVM,
                fanViewModel: fanControlVM
            )
                .frame(minWidth: 1080, minHeight: 680)
                .onAppear {
                    if CommandLine.arguments.contains("--background") {
                        NSApplication.shared.windows.first?.orderOut(nil)
                    } else {
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    fanControlVM.shutdownAndRestoreAuto()
                }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("扫描") {
                Button("选择目录扫描...") {
                    spaceLensVM.chooseFolderAndScan()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("重新扫描当前目录") {
                    spaceLensVM.rescanCurrent()
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("使用 Root 权限扫描当前目录") {
                    spaceLensVM.rescanAsRoot(path: spaceLensVM.currentPath)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("返回上一级") {
                    spaceLensVM.navigateUp()
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!spaceLensVM.canNavigateUp)
            }
            CommandMenu("风扇") {
                Button("恢复系统自动温控") {
                    fanControlVM.restoreAutoMode()
                }
                Button("多阶段温控模式") {
                    fanControlVM.switchMode(to: .stagedCurve)
                }
                Button("一键风扇满速") {
                    fanControlVM.setMaxSpeedNow()
                }
            }
        }

        // Persistent macOS top status bar item showing live temperature & fan RPM
        MenuBarExtra {
            FanMenuBarMenuView(fanViewModel: fanControlVM)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "fan.fill")
                Text(fanControlVM.menuBarLabel)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct FanMenuBarMenuView: View {
    @ObservedObject var fanViewModel: FanControlViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Live hardware summary
        if let temp = fanViewModel.currentControlTemp {
            Text(String(format: "当前参考温度：%.1f°C", temp))
        }
        if let fan = fanViewModel.primaryFan {
            Text("风扇转速：\(Int(fan.currentRPM.rounded())) RPM (\(Int(fan.speedFraction * 100))%)")
        } else {
            Text("未检测到物理风扇")
        }
        Text("当前模式：\(fanViewModel.mode.displayName)\(fanViewModel.isDaemonRunning ? " · 免密服务运行中" : "")")

        Divider()

        Button {
            fanViewModel.restoreAutoMode()
        } label: {
            Text(fanViewModel.mode == .auto ? "✓ 系统自动温控" : "系统自动温控")
        }

        Button {
            fanViewModel.switchMode(to: .stagedCurve)
        } label: {
            Text(fanViewModel.mode == .stagedCurve ? "✓ 多阶段温控曲线" : "多阶段温控曲线")
        }
        .disabled(fanViewModel.fans.isEmpty)

        Button("一键满速散热") {
            fanViewModel.setMaxSpeedNow()
        }
        .disabled(fanViewModel.fans.isEmpty)

        if fanViewModel.mode == .stagedCurve {
            Divider()
            Button("预设：静音阶梯") { fanViewModel.applyPreset(.quiet) }
            Button("预设：均衡阶梯") { fanViewModel.applyPreset(.balanced) }
            Button("预设：强冷阶梯") { fanViewModel.applyPreset(.performance) }
        }

        Divider()

        Button("打开 MacClean 主窗口") {
            openWindow(id: "main")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }

        Button("退出 MacClean（恢复自动温控）") {
            fanViewModel.shutdownAndRestoreAuto()
            NSApplication.shared.terminate(nil)
        }
    }
}
