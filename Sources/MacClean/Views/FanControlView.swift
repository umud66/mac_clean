import MacCleanCore
import SwiftUI

struct FanControlView: View {
    @ObservedObject var viewModel: FanControlViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection

                if !viewModel.smcAvailable {
                    unavailableCard("未检测到 AppleSMC 服务", subtitle: "当前环境不支持直接读取硬件风扇与温度传感器。")
                } else {
                    // Top metrics: Fans + Live Temperature
                    HStack(alignment: .top, spacing: 14) {
                        fansOverviewCard
                            .frame(maxWidth: .infinity)
                        temperatureOverviewCard
                            .frame(maxWidth: .infinity)
                    }

                    // Persistent background daemon & Launch at Login bar
                    daemonAndStartupCard

                    // Mode selector + controls
                    controlModeSection
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("风扇控制提示", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("风扇与多阶段温控")
                        .font(.system(size: 20, weight: .bold))
                    statusPill
                }
                Text("通过 AppleSMC 实时监测芯片温度，支持自定义多个温度区间自动阶梯调速；退出应用时自动恢复系统温控。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                viewModel.restoreAutoMode()
            } label: {
                Label("恢复自动", systemImage: "arrow.uturn.backward.circle")
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.mode == .auto)

            Button {
                viewModel.setMaxSpeedNow()
            } label: {
                Label("一键满速", systemImage: "wind")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(viewModel.fans.isEmpty || viewModel.isAuthorizing)
        }
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(viewModel.mode == .auto ? Color.green : (viewModel.isHelperConnected ? Color.blue : Color.orange))
                .frame(width: 7, height: 7)
            Text(viewModel.isAuthorizing ? "等待管理员授权..." : viewModel.mode.displayName)
                .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.07), in: Capsule())
    }

    // MARK: - Top Cards

    private var fansOverviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("风扇状态", systemImage: "fan.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if viewModel.isHelperConnected {
                    Text("已授权控制")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.15), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            if viewModel.fans.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "fan.slash")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text("未检测到物理风扇（如 MacBook Air 为无风扇设计）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                ForEach(viewModel.fans) { fan in
                    HStack(spacing: 16) {
                        // Circular RPM Gauge
                        ZStack {
                            Circle()
                                .stroke(Color.primary.opacity(0.08), lineWidth: 8)
                            Circle()
                                .trim(from: 0, to: fan.speedFraction)
                                .stroke(
                                    LinearGradient(
                                        colors: [.cyan, .blue, .purple],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    style: StrokeStyle(lineWidth: 8, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .animation(.easeInOut(duration: 0.4), value: fan.currentRPM)

                            VStack(spacing: 1) {
                                Text("\(Int(fan.currentRPM.rounded()))")
                                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                                Text("RPM")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 82, height: 82)

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(fan.name)
                                    .font(.system(size: 14, weight: .semibold))
                                Text(fan.isManual ? "手动接管" : "系统托管")
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((fan.isManual ? Color.blue : Color.green).opacity(0.15), in: Capsule())
                                    .foregroundStyle(fan.isManual ? .blue : .green)
                            }

                            Text("转速范围：\(Int(fan.minRPM)) – \(Int(fan.maxRPM)) RPM")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)

                            Text("目标转速：\(Int(fan.targetRPM.rounded())) RPM (\(Int(fan.speedFraction * 100))%)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.85))
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var temperatureOverviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("实时温度", systemImage: "thermometer.medium")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Picker("测温源", selection: Binding(
                    get: { viewModel.curveProfile.sensorID },
                    set: { newVal in
                        viewModel.curveProfile.sensorID = newVal
                        viewModel.saveProfile()
                        viewModel.pollHardware()
                    }
                )) {
                    Text("SoC 最高温度").tag("max_soc")
                    Text("CPU 平均温度").tag("avg_cpu")
                    Text("GPU 最高温度").tag("max_gpu")
                    if !viewModel.temperatures.isEmpty {
                        Divider()
                        ForEach(viewModel.temperatures.prefix(12)) { sensor in
                            Text("\(sensor.name) (\(sensor.id))").tag(sensor.id)
                        }
                    }
                }
                .labelsHidden()
                .frame(width: 155)
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                let temp = viewModel.currentControlTemp
                Text(temp.map { String(format: "%.1f°C", $0) } ?? "--.-°C")
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(tempColor(temp ?? 40))

                VStack(alignment: .leading, spacing: 2) {
                    Text("当前控温参考")
                        .font(.system(size: 11.5, weight: .medium))
                    if viewModel.mode == .stagedCurve, let applied = viewModel.currentAppliedRPM {
                        Text("曲线目标：\(Int(applied)) RPM")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.blue)
                    } else {
                        Text("共检测到 \(viewModel.temperatures.count) 个传感器")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            if !viewModel.temperatures.isEmpty {
                let topSensors = Array(viewModel.temperatures.sorted { $0.celsius > $1.celsius }.prefix(4))
                HStack(spacing: 8) {
                    ForEach(topSensors) { sensor in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sensor.name)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(String(format: "%.1f°", sensor.celsius))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(tempColor(sensor.celsius))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    // MARK: - Persistent LaunchDaemon & Login Item Card

    private var daemonAndStartupCard: some View {
        HStack(spacing: 14) {
            Image(systemName: viewModel.isDaemonRunning ? "checkmark.seal.fill" : "key.radiowaves.forward.fill")
                .font(.system(size: 20))
                .foregroundStyle(viewModel.isDaemonRunning ? .green : .orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("免密后台温控服务 (LaunchDaemon)")
                        .font(.system(size: 13, weight: .semibold))
                    Text(viewModel.isDaemonRunning ? "运行中 · 免密生效" : (viewModel.isDaemonInstalled ? "已安装未运行" : "未安装"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((viewModel.isDaemonRunning ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                        .foregroundStyle(viewModel.isDaemonRunning ? .green : .orange)
                }
                Text(
                    viewModel.isDaemonRunning
                        ? "已安装系统级后台服务，开机自启与调速均无需再输入密码。"
                        : "安装一次后（仅需输一次密码），以后重启电脑、开机自启与温控调速将全程免密。"
                )
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("开机自启 (常驻菜单栏)", isOn: Binding(
                get: { viewModel.isLoginItemEnabled },
                set: { viewModel.setLoginItem(enabled: $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12))

            if viewModel.isDaemonInstalled || viewModel.isDaemonRunning {
                Button("卸载服务", role: .destructive) {
                    viewModel.uninstallPersistentDaemon()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isAuthorizing)
            } else {
                Button {
                    viewModel.installPersistentDaemon()
                } label: {
                    Label("安装免密服务", systemImage: "shield.lefthalf.filled")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.isAuthorizing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder((viewModel.isDaemonRunning ? Color.green : Color.orange).opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: - Control Mode & Multi-Stage Editor

    private var controlModeSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("控制模式", selection: Binding(
                    get: { viewModel.mode },
                    set: { viewModel.switchMode(to: $0) }
                )) {
                    ForEach(FanControlMode.allCases, id: \.self) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
                .disabled(viewModel.isAuthorizing)

                Spacer()

                if viewModel.mode == .stagedCurve {
                    HStack(spacing: 6) {
                        Button("静音阶梯") { viewModel.applyPreset(.quiet) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("均衡阶梯") { viewModel.applyPreset(.balanced) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("强冷阶梯") { viewModel.applyPreset(.performance) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            switch viewModel.mode {
            case .auto:
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("当前由 macOS 原生温控系统自动管理风扇")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("切换到「多阶段温控」或「手动定速」时，系统会弹出一次管理员授权，之后即可按你的温度区间自动调速。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .background(Color.green.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            case .manual:
                manualSpeedCard

            case .stagedCurve:
                stagedCurveSection
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var manualSpeedCard: some View {
        let minR = viewModel.hardwareMinRPM
        let maxR = viewModel.hardwareMaxRPM
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("手动设定目标转速")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("\(Int(viewModel.manualTargetRPM.rounded())) RPM")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(.blue)
            }

            Slider(
                value: Binding(
                    get: { viewModel.manualTargetRPM },
                    set: { viewModel.applyManualRPM($0) }
                ),
                in: minR...maxR,
                step: 50
            )

            HStack(spacing: 8) {
                ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { frac in
                    let rpm = (minR + (maxR - minR) * frac).rounded()
                    Button("\(Int(frac * 100))% (\(Int(rpm)))") {
                        viewModel.applyManualRPM(rpm)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var stagedCurveSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Live visual curve chart
            FanCurveChartView(
                profile: viewModel.curveProfile,
                currentTemp: viewModel.currentControlTemp,
                minRPM: viewModel.hardwareMinRPM,
                maxRPM: viewModel.hardwareMaxRPM
            )
            .frame(height: 170)

            // Curve behavior options
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Text("过渡方式")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { viewModel.curveProfile.interpolation },
                        set: {
                            viewModel.curveProfile.interpolation = $0
                            viewModel.sortAndSaveStages()
                        }
                    )) {
                        ForEach(CurveInterpolation.allCases, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                HStack(spacing: 6) {
                    Text("降温滞回防抖")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Stepper(
                        String(format: "%.1f°C", viewModel.curveProfile.hysteresisCelsius),
                        value: Binding(
                            get: { viewModel.curveProfile.hysteresisCelsius },
                            set: {
                                viewModel.curveProfile.hysteresisCelsius = $0
                                viewModel.saveProfile()
                            }
                        ),
                        in: 0...6,
                        step: 0.5
                    )
                    .font(.system(size: 12, design: .monospaced))
                }

                Spacer()

                Button {
                    viewModel.addStage()
                } label: {
                    Label("添加温度区间", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            // Editable temperature interval rows
            VStack(spacing: 8) {
                ForEach(Array(viewModel.curveProfile.stages.enumerated()), id: \.element.id) { idx, stage in
                    stageRow(index: idx, stage: stage)
                }

                // Overflow safety row (> highest stage)
                overflowRow
            }
        }
    }

    private func stageRow(index: Int, stage: TemperatureStage) -> some View {
        let prevTemp = index > 0 ? viewModel.curveProfile.stages[index - 1].upperTempCelsius : nil
        let rangeLabel = prevTemp == nil
            ? "≤ \(Int(stage.upperTempCelsius))°C"
            : "\(Int(prevTemp!))°C – \(Int(stage.upperTempCelsius))°C"
        let isActive = viewModel.activeStageIndex == index
        let minR = viewModel.hardwareMinRPM
        let maxR = viewModel.hardwareMaxRPM

        return HStack(spacing: 12) {
            // Stage index + interval label
            HStack(spacing: 6) {
                Text("阶段 \(index + 1)")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((isActive ? Color.blue : Color.secondary).opacity(0.18), in: Capsule())
                    .foregroundStyle(isActive ? .blue : .secondary)

                Text(rangeLabel)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .frame(width: 96, alignment: .leading)

                if isActive {
                    Text("当前生效")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.2), in: Capsule())
                        .foregroundStyle(.green)
                }
            }
            .frame(width: 215, alignment: .leading)

            // Upper temperature stepper
            HStack(spacing: 4) {
                Text("上限")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Stepper(
                    "\(Int(stage.upperTempCelsius))°C",
                    value: Binding(
                        get: { viewModel.curveProfile.stages[index].upperTempCelsius },
                        set: { newVal in
                            viewModel.curveProfile.stages[index].upperTempCelsius = newVal
                            viewModel.sortAndSaveStages()
                        }
                    ),
                    in: 30...100,
                    step: 1
                )
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 95)
            }

            // Target RPM slider + readout
            Slider(
                value: Binding(
                    get: { viewModel.curveProfile.stages[index].targetRPM },
                    set: { newVal in
                        viewModel.curveProfile.stages[index].targetRPM = newVal.rounded()
                        viewModel.sortAndSaveStages()
                    }
                ),
                in: minR...maxR,
                step: 50
            )

            Text("\(Int(stage.targetRPM.rounded())) RPM")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .frame(width: 78, alignment: .trailing)

            Button(role: .destructive) {
                viewModel.removeStage(id: stage.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.curveProfile.stages.count <= 1)
            .help("删除此温度区间")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isActive ? Color.blue.opacity(0.10) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isActive ? Color.blue.opacity(0.45) : Color.clear, lineWidth: 1.2)
        )
    }

    private var overflowRow: some View {
        let highest = Int(viewModel.curveProfile.stages.last?.upperTempCelsius ?? 85)
        let isActive = viewModel.mode == .stagedCurve && viewModel.activeStageIndex == nil && viewModel.currentControlTemp != nil
        let minR = viewModel.hardwareMinRPM
        let maxR = viewModel.hardwareMaxRPM

        return HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("超温保护")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.18), in: Capsule())
                    .foregroundStyle(.red)

                Text("> \(highest)°C")
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .frame(width: 82, alignment: .leading)

                if isActive {
                    Text("当前生效")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.2), in: Capsule())
                        .foregroundStyle(.red)
                }
            }
            .frame(width: 215, alignment: .leading)

            Text("兜底转速")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 95, alignment: .leading)

            Slider(
                value: Binding(
                    get: { viewModel.curveProfile.overflowRPM },
                    set: { newVal in
                        viewModel.curveProfile.overflowRPM = newVal.rounded()
                        viewModel.sortAndSaveStages()
                    }
                ),
                in: minR...maxR,
                step: 50
            )

            Text("\(Int(viewModel.curveProfile.overflowRPM.rounded())) RPM")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.red)
                .frame(width: 78, alignment: .trailing)

            Spacer().frame(width: 18)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isActive ? Color.red.opacity(0.12) : Color.red.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isActive ? Color.red.opacity(0.5) : Color.red.opacity(0.15), lineWidth: 1)
        )
    }

    private func unavailableCard(_ title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tempColor(_ celsius: Double) -> Color {
        switch celsius {
        case ..<55: return .cyan
        case 55..<70: return .green
        case 70..<84: return .orange
        default: return .red
        }
    }
}

private struct FanCurveChartView: View {
    let profile: FanCurveProfile
    let currentTemp: Double?
    let minRPM: Double
    let maxRPM: Double

    private let minTemp: Double = 30
    private let maxTemp: Double = 100

    var body: some View {
        GeometryReader { geo in
            let rect = CGRect(x: 46, y: 12, width: max(40, geo.size.width - 62), height: max(40, geo.size.height - 34))

            ZStack(alignment: .topLeading) {
                // Grid lines & labels
                Canvas { ctx, _ in
                    // Horizontal RPM grid
                    for step in 0...4 {
                        let frac = Double(step) / 4.0
                        let y = rect.maxY - rect.height * frac
                        var p = Path()
                        p.move(to: CGPoint(x: rect.minX, y: y))
                        p.addLine(to: CGPoint(x: rect.maxX, y: y))
                        ctx.stroke(p, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                        let rpm = Int((minRPM + (maxRPM - minRPM) * frac).rounded())
                        ctx.draw(
                            Text("\(rpm)").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary),
                            at: CGPoint(x: 22, y: y)
                        )
                    }

                    // Vertical Temp grid (30..100 every 10°C)
                    for t in stride(from: 30, through: 100, by: 10) {
                        let x = xPos(for: Double(t), in: rect)
                        var p = Path()
                        p.move(to: CGPoint(x: x, y: rect.minY))
                        p.addLine(to: CGPoint(x: x, y: rect.maxY))
                        ctx.stroke(p, with: .color(.primary.opacity(0.06)), lineWidth: 1)

                        ctx.draw(
                            Text("\(t)°").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary),
                            at: CGPoint(x: x, y: rect.maxY + 11)
                        )
                    }

                    // Curve path sampled across 30..100°C
                    var curvePath = Path()
                    var fillPath = Path()
                    let samples = 140
                    for i in 0...samples {
                        let temp = minTemp + (maxTemp - minTemp) * (Double(i) / Double(samples))
                        let eval = FanCurveEvaluator.evaluate(
                            temperature: temp,
                            profile: profile,
                            previousStageIndex: nil,
                            hasPreviousState: false,
                            minRPM: minRPM,
                            maxRPM: maxRPM
                        )
                        let pt = CGPoint(x: xPos(for: temp, in: rect), y: yPos(for: eval.targetRPM, in: rect))
                        if i == 0 {
                            curvePath.move(to: pt)
                            fillPath.move(to: CGPoint(x: pt.x, y: rect.maxY))
                            fillPath.addLine(to: pt)
                        } else {
                            curvePath.addLine(to: pt)
                            fillPath.addLine(to: pt)
                        }
                    }
                    fillPath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    fillPath.closeSubpath()

                    ctx.fill(
                        fillPath,
                        with: .linearGradient(
                            Gradient(colors: [Color.blue.opacity(0.28), Color.blue.opacity(0.02)]),
                            startPoint: CGPoint(x: rect.midX, y: rect.minY),
                            endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                        )
                    )
                    ctx.stroke(curvePath, with: .color(.blue), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

                    // Stage boundary dots
                    for stage in profile.stages {
                        let pt = CGPoint(
                            x: xPos(for: stage.upperTempCelsius, in: rect),
                            y: yPos(for: stage.targetRPM, in: rect)
                        )
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)), with: .color(.white))
                        ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)), with: .color(.blue), lineWidth: 2)
                    }

                    // Live temperature vertical indicator
                    if let currentTemp {
                        let clampedT = min(maxTemp, max(minTemp, currentTemp))
                        let eval = FanCurveEvaluator.evaluate(
                            temperature: currentTemp,
                            profile: profile,
                            previousStageIndex: nil,
                            hasPreviousState: false,
                            minRPM: minRPM,
                            maxRPM: maxRPM
                        )
                        let cx = xPos(for: clampedT, in: rect)
                        let cy = yPos(for: eval.targetRPM, in: rect)

                        var vLine = Path()
                        vLine.move(to: CGPoint(x: cx, y: rect.minY))
                        vLine.addLine(to: CGPoint(x: cx, y: rect.maxY))
                        ctx.stroke(vLine, with: .color(.orange.opacity(0.8)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

                        ctx.fill(Path(ellipseIn: CGRect(x: cx - 5.5, y: cy - 5.5, width: 11, height: 11)), with: .color(.orange))
                        ctx.stroke(Path(ellipseIn: CGRect(x: cx - 5.5, y: cy - 5.5, width: 11, height: 11)), with: .color(.white), lineWidth: 2)
                    }
                }
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func xPos(for temp: Double, in rect: CGRect) -> CGFloat {
        let frac = (min(maxTemp, max(minTemp, temp)) - minTemp) / (maxTemp - minTemp)
        return rect.minX + rect.width * frac
    }

    private func yPos(for rpm: Double, in rect: CGRect) -> CGFloat {
        let span = max(1, maxRPM - minRPM)
        let frac = (min(maxRPM, max(minRPM, rpm)) - minRPM) / span
        return rect.maxY - rect.height * frac
    }
}
