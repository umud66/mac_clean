import Foundation
import MacCleanCore
import SwiftUI

public enum FanCurvePresetKind: Sendable {
    case quiet
    case balanced
    case performance
}

@MainActor
final class FanControlViewModel: ObservableObject {
    @Published var fans: [FanReading] = []
    @Published var temperatures: [TemperatureReading] = []
    @Published var mode: FanControlMode = .auto
    @Published var manualTargetRPM: Double = 2000
    @Published var curveProfile: FanCurveProfile = FanCurveProfile.defaultProfile(minRPM: 1000, maxRPM: 4800)
    @Published var activeStageIndex: Int?
    @Published var currentControlTemp: Double?
    @Published var currentAppliedRPM: Double?
    @Published var isHelperConnected: Bool = false
    @Published var isDaemonInstalled: Bool = false
    @Published var isDaemonRunning: Bool = false
    @Published var isLoginItemEnabled: Bool = false
    @Published var isAuthorizing: Bool = false
    @Published var smcAvailable: Bool = true
    @Published var errorMessage: String?
    @Published var statusBanner: String?

    private var smc: AppleSMC?
    private let tempMonitor = TemperatureMonitor()
    private let helperClient = FanHelperClient()
    private var pollTimer: Timer?
    private var isPollingInFlight = false
    private var sliderSaveDebounceTask: Task<Void, Never>?
    private var hasPreviousStageState = false
    private var lastSentRPMByFan: [Int: Double] = [:]
    private var initializedProfileFromHardware = false

    private static let profileStorageKey = "MacClean.FanCurveProfile.v1"
    private static let modeStorageKey = "MacClean.FanControlMode.v1"
    private static let manualRPMStorageKey = "MacClean.ManualTargetRPM.v1"

    init() {
        loadSavedSettings()
        do {
            smc = try AppleSMC()
            smcAvailable = true
        } catch {
            smc = nil
            smcAvailable = false
            errorMessage = error.localizedDescription
        }

        // Perform initial SMC probe and LaunchDaemon check off the Main Thread so launch is instant.
        isDaemonInstalled = FanDaemonInstaller.isDaemonInstalled
        isLoginItemEnabled = FanDaemonInstaller.isLoginItemEnabled
        bootstrapAsync()
        startPolling()
    }

    private func bootstrapAsync() {
        let smcRef = smc
        let monitor = tempMonitor
        let sensorID = curveProfile.sensorID
        let savedMode = loadSavedMode()

        Task { [weak self] in
            let snapshot: (Bool, [FanReading], [TemperatureReading]) = await Task.detached(priority: .utility) {
                let daemonUp = FanDaemonInstaller.isDaemonRunning
                let fans = smcRef?.readFans() ?? []
                let temps = smcRef.map { monitor.readTemperatures(using: $0) } ?? []
                return (daemonUp, fans, temps)
            }.value

            guard let self else { return }
            let (daemonUp, readFans, readTemps) = snapshot
            self.isDaemonRunning = daemonUp
            if daemonUp { self.isHelperConnected = true }
            self.applyHardwareSnapshot(readFans: readFans, readTemps: readTemps, sensorID: sensorID)

            if daemonUp && savedMode != .auto && !readFans.isEmpty {
                self.mode = savedMode
                self.applyCurrentModeImmediately()
            }
        }
    }

    var primaryFan: FanReading? {
        fans.first
    }

    var hardwareMinRPM: Double {
        primaryFan?.minRPM ?? 1000
    }

    var hardwareMaxRPM: Double {
        primaryFan?.maxRPM ?? 4900
    }

    /// Concise status bar readout for macOS MenuBarExtra (e.g. "36° · 1000").
    var menuBarLabel: String {
        let tempPart = currentControlTemp.map { "\(Int($0.rounded()))°C" } ?? "--°C"
        if let fan = primaryFan {
            return "\(tempPart)  \(Int(fan.currentRPM.rounded())) RPM"
        }
        return tempPart
    }

    func refreshServiceStatus() {
        isDaemonInstalled = FanDaemonInstaller.isDaemonInstalled
        isLoginItemEnabled = FanDaemonInstaller.isLoginItemEnabled
        Task { [weak self] in
            let running = await Task.detached(priority: .utility) {
                FanDaemonInstaller.isDaemonRunning
            }.value
            guard let self else { return }
            self.isDaemonRunning = running
            if running {
                self.isHelperConnected = true
            }
        }
    }

    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollHardware()
            }
        }
    }

    func pollHardware() {
        guard let smc, !isPollingInFlight else { return }
        isPollingInFlight = true
        let monitor = tempMonitor
        let sensorID = curveProfile.sensorID

        Task { [weak self] in
            let result: ([FanReading], [TemperatureReading]) = await Task.detached(priority: .utility) {
                let readFans = smc.readFans()
                let readTemps = monitor.readTemperatures(using: smc)
                return (readFans, readTemps)
            }.value

            guard let self else { return }
            self.isPollingInFlight = false
            self.applyHardwareSnapshot(readFans: result.0, readTemps: result.1, sensorID: sensorID)
        }
    }

    private func applyHardwareSnapshot(
        readFans: [FanReading],
        readTemps: [TemperatureReading],
        sensorID: String
    ) {
        // Only mutate @Published properties when values meaningfully changed to prevent unnecessary redraws.
        if readFans != fans {
            fans = readFans
        }
        let newControlTemp = TemperatureMonitor.resolveControlTemperature(
            sensorID: sensorID,
            readings: readTemps
        )
        if let newControlTemp, let oldTemp = currentControlTemp {
            if abs(newControlTemp - oldTemp) >= 0.2 {
                currentControlTemp = newControlTemp
                temperatures = readTemps
            }
        } else if newControlTemp != currentControlTemp || temperatures.isEmpty {
            currentControlTemp = newControlTemp
            temperatures = readTemps
        }

        if !initializedProfileFromHardware, let fan = readFans.first {
            initializedProfileFromHardware = true
            if UserDefaults.standard.object(forKey: Self.manualRPMStorageKey) == nil {
                manualTargetRPM = min(fan.maxRPM, max(fan.minRPM, fan.currentRPM)).rounded()
            }
            if UserDefaults.standard.data(forKey: Self.profileStorageKey) == nil {
                curveProfile = FanCurveProfile.defaultProfile(minRPM: fan.minRPM, maxRPM: fan.maxRPM)
            }
        }

        if mode == .stagedCurve {
            evaluateAndApplyCurveIfNeeded()
        }
    }

    func switchMode(to newMode: FanControlMode) {
        guard newMode != mode else { return }

        if newMode == .auto {
            restoreAutoMode()
            return
        }

        guard !fans.isEmpty else {
            errorMessage = "当前 Mac 未检测到可控物理风扇（如 MacBook Air 为无风扇机型）"
            return
        }

        if helperClient.isConnected {
            isHelperConnected = true
            isDaemonRunning = helperClient.isUsingPersistentDaemon
            mode = newMode
            saveMode(newMode)
            hasPreviousStageState = false
            lastSentRPMByFan.removeAll()
            applyCurrentModeImmediately()
            return
        }

        isAuthorizing = true
        let client = helperClient
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try client.ensureStarted()
                }.value
                guard let self else { return }
                self.isAuthorizing = false
                self.isHelperConnected = true
                self.isDaemonRunning = client.isUsingPersistentDaemon
                self.mode = newMode
                self.saveMode(newMode)
                self.hasPreviousStageState = false
                self.lastSentRPMByFan.removeAll()
                self.statusBanner = "已获取风扇控制权限"
                self.applyCurrentModeImmediately()
            } catch PrivilegeError.userCancelled {
                self?.isAuthorizing = false
            } catch {
                self?.isAuthorizing = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func restoreAutoMode() {
        mode = .auto
        saveMode(.auto)
        activeStageIndex = nil
        currentAppliedRPM = nil
        hasPreviousStageState = false
        lastSentRPMByFan.removeAll()

        if isHelperConnected || helperClient.isConnected {
            let client = helperClient
            let fanIndices = fans.map(\.index)
            Task { [weak self] in
                await Task.detached(priority: .userInitiated) {
                    for idx in fanIndices {
                        try? client.setAutoMode(fanIndex: idx)
                    }
                }.value
                self?.statusBanner = "已恢复 macOS 系统自动温控"
                self?.pollHardware()
            }
        } else {
            statusBanner = "当前为 macOS 系统自动温控"
        }
    }

    func setMaxSpeedNow() {
        manualTargetRPM = hardwareMaxRPM
        saveManualRPM(hardwareMaxRPM)
        if mode == .manual && isHelperConnected {
            applyManualRPM(hardwareMaxRPM)
        } else {
            switchMode(to: .manual)
        }
    }

    func applyManualRPM(_ rpm: Double) {
        let clamped = min(hardwareMaxRPM, max(hardwareMinRPM, rpm)).rounded()
        manualTargetRPM = clamped
        guard mode == .manual, isHelperConnected else {
            saveManualRPM(clamped)
            return
        }
        // Debounce SMC writes and disk persistence while dragging slider
        sliderSaveDebounceTask?.cancel()
        sliderSaveDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveManualRPM(clamped)
            self.sendRPMToAllFans(clamped, force: true)
        }
    }

    func installPersistentDaemon() {
        isAuthorizing = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FanDaemonInstaller.installDaemon()
                }.value
                guard let self else { return }
                self.isAuthorizing = false
                self.refreshServiceStatus()
                self.statusBanner = "免密后台服务安装成功，以后开机自启与调速无需再输入密码"
                if self.mode != .auto {
                    self.applyCurrentModeImmediately()
                }
            } catch PrivilegeError.userCancelled {
                self?.isAuthorizing = false
            } catch {
                self?.isAuthorizing = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func uninstallPersistentDaemon() {
        isAuthorizing = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FanDaemonInstaller.uninstallDaemon()
                }.value
                guard let self else { return }
                self.isAuthorizing = false
                self.mode = .auto
                self.saveMode(.auto)
                self.isHelperConnected = false
                self.refreshServiceStatus()
                self.statusBanner = "已卸载免密后台服务并恢复系统自动温控"
            } catch PrivilegeError.userCancelled {
                self?.isAuthorizing = false
            } catch {
                self?.isAuthorizing = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func setLoginItem(enabled: Bool) {
        do {
            try FanDaemonInstaller.setLoginItem(enabled: enabled)
            isLoginItemEnabled = FanDaemonInstaller.isLoginItemEnabled
            statusBanner = enabled ? "已开启登录自启动（将常驻顶部菜单栏）" : "已关闭登录自启动"
        } catch {
            errorMessage = "设置开机自启动失败：\(error.localizedDescription)"
            isLoginItemEnabled = FanDaemonInstaller.isLoginItemEnabled
        }
    }

    func applyPreset(_ preset: FanCurvePresetKind) {
        let minR = hardwareMinRPM
        let maxR = hardwareMaxRPM
        let sensor = curveProfile.sensorID
        switch preset {
        case .quiet:
            curveProfile = FanCurveProfile.quietProfile(minRPM: minR, maxRPM: maxR)
        case .balanced:
            curveProfile = FanCurveProfile.defaultProfile(minRPM: minR, maxRPM: maxR)
        case .performance:
            curveProfile = FanCurveProfile.performanceProfile(minRPM: minR, maxRPM: maxR)
        }
        curveProfile.sensorID = sensor
        saveProfile()
        hasPreviousStageState = false
        if mode == .stagedCurve {
            evaluateAndApplyCurveIfNeeded(forceSend: true)
        }
    }

    func addStage() {
        let sorted = curveProfile.stages.sorted { $0.upperTempCelsius < $1.upperTempCelsius }
        let newTemp: Double
        let newRPM: Double
        if let last = sorted.last {
            newTemp = min(98, last.upperTempCelsius + 8)
            newRPM = min(hardwareMaxRPM, last.targetRPM + 500)
        } else {
            newTemp = 55
            newRPM = (hardwareMinRPM + hardwareMaxRPM) / 2
        }
        curveProfile.stages.append(TemperatureStage(upperTempCelsius: newTemp, targetRPM: newRPM.rounded()))
        sortAndSaveStages()
    }

    func removeStage(id: UUID) {
        guard curveProfile.stages.count > 1 else { return }
        curveProfile.stages.removeAll { $0.id == id }
        sortAndSaveStages()
    }

    func sortAndSaveStages() {
        curveProfile.stages.sort { $0.upperTempCelsius < $1.upperTempCelsius }
        // Debounce UserDefaults encoding & SMC dispatch while user drags sliders
        sliderSaveDebounceTask?.cancel()
        sliderSaveDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveProfile()
            if self.mode == .stagedCurve {
                self.evaluateAndApplyCurveIfNeeded(forceSend: true)
            }
        }
    }

    func saveProfile() {
        if let data = try? JSONEncoder().encode(curveProfile) {
            UserDefaults.standard.set(data, forKey: Self.profileStorageKey)
        }
    }

    func shutdownAndRestoreAuto() {
        pollTimer?.invalidate()
        pollTimer = nil
        helperClient.restoreAutoOnShutdown()
    }

    // MARK: - Private Helpers

    private func applyCurrentModeImmediately() {
        switch mode {
        case .auto:
            restoreAutoMode()
        case .manual:
            sendRPMToAllFans(manualTargetRPM, force: true)
        case .stagedCurve:
            evaluateAndApplyCurveIfNeeded(forceSend: true)
        }
    }

    private func evaluateAndApplyCurveIfNeeded(forceSend: Bool = false) {
        guard let temp = currentControlTemp else { return }
        let eval = FanCurveEvaluator.evaluate(
            temperature: temp,
            profile: curveProfile,
            previousStageIndex: activeStageIndex,
            hasPreviousState: hasPreviousStageState,
            minRPM: hardwareMinRPM,
            maxRPM: hardwareMaxRPM
        )
        activeStageIndex = eval.activeStageIndex
        hasPreviousStageState = true
        currentAppliedRPM = eval.targetRPM

        if isHelperConnected {
            sendRPMToAllFans(eval.targetRPM, force: forceSend)
        }
    }

    private func sendRPMToAllFans(_ rpm: Double, force: Bool) {
        let client = helperClient
        let fanList = fans
        guard !fanList.isEmpty else { return }

        var fansToUpdate: [(Int, Double)] = []
        for fan in fanList {
            let clamped = min(fan.maxRPM, max(fan.minRPM, rpm)).rounded()
            let last = lastSentRPMByFan[fan.index]
            if force || last == nil || abs((last ?? 0) - clamped) >= 25 {
                fansToUpdate.append((fan.index, clamped))
                lastSentRPMByFan[fan.index] = clamped
            }
        }
        guard !fansToUpdate.isEmpty else { return }
        currentAppliedRPM = rpm

        let updates = fansToUpdate
        Task { [weak self] in
            let failure: (String, Bool)? = await Task.detached(priority: .userInitiated) {
                for (idx, target) in updates {
                    do {
                        try client.setManualRPM(fanIndex: idx, rpm: target)
                    } catch {
                        return (error.localizedDescription, client.isConnected)
                    }
                }
                return nil
            }.value

            if let (message, connected) = failure {
                self?.errorMessage = message
                self?.isHelperConnected = connected
            }
        }
    }

    private func saveMode(_ m: FanControlMode) {
        UserDefaults.standard.set(m.rawValue, forKey: Self.modeStorageKey)
    }

    private func loadSavedMode() -> FanControlMode {
        if let raw = UserDefaults.standard.string(forKey: Self.modeStorageKey),
           let decoded = FanControlMode(rawValue: raw) {
            return decoded
        }
        return .auto
    }

    private func saveManualRPM(_ rpm: Double) {
        UserDefaults.standard.set(rpm, forKey: Self.manualRPMStorageKey)
    }

    private func loadSavedSettings() {
        if let data = UserDefaults.standard.data(forKey: Self.profileStorageKey),
           let decoded = try? JSONDecoder().decode(FanCurveProfile.self, from: data) {
            curveProfile = decoded
        }
        if UserDefaults.standard.object(forKey: Self.manualRPMStorageKey) != nil {
            manualTargetRPM = UserDefaults.standard.double(forKey: Self.manualRPMStorageKey)
        }
    }
}
