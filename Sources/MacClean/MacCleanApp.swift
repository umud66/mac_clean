import AppKit
import SwiftUI

struct MacCleanApp: App {
    @StateObject private var viewModel = SpaceLensViewModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 1080, minHeight: 680)
                .onAppear {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("扫描") {
                Button("选择目录扫描...") {
                    viewModel.chooseFolderAndScan()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("重新扫描当前目录") {
                    viewModel.rescanCurrent()
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("使用 Root 权限扫描当前目录") {
                    viewModel.rescanAsRoot(path: viewModel.currentPath)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("返回上一级") {
                    viewModel.navigateUp()
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!viewModel.canNavigateUp)
            }
        }
    }
}
