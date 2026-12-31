import Foundation

public enum FanControlMode: String, Codable, CaseIterable, Sendable {
    case auto = "auto"
    case manual = "manual"
    case stagedCurve = "stagedCurve"

    public var displayName: String {
        switch self {
        case .auto: return "系统自动"
        case .manual: return "手动定速"
        case .stagedCurve: return "多阶段温控"
        }
    }
}

public enum CurveInterpolation: String, Codable, CaseIterable, Sendable {
    case stepped = "stepped"
    case linear = "linear"

    public var displayName: String {
        switch self {
        case .stepped: return "阶梯分段"
        case .linear: return "平滑过渡"
        }
    }
}

public struct TemperatureStage: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Upper temperature threshold in °C for this stage (e.g. 50 means ≤ 50°C).
    public var upperTempCelsius: Double
    /// Target fan speed in RPM for this stage.
    public var targetRPM: Double

    public init(id: UUID = UUID(), upperTempCelsius: Double, targetRPM: Double) {
        self.id = id
        self.upperTempCelsius = upperTempCelsius
        self.targetRPM = targetRPM
    }
}

public struct FanCurveProfile: Codable, Hashable, Sendable {
    public var stages: [TemperatureStage]
    /// Target RPM when temperature exceeds the highest stage threshold.
    public var overflowRPM: Double
    /// Hysteresis in °C to avoid rapid oscillation around stage boundaries.
    public var hysteresisCelsius: Double
    public var interpolation: CurveInterpolation
    /// Selected sensor ID to drive the curve (empty = max CPU/SoC temperature).
    public var sensorID: String

    public init(
        stages: [TemperatureStage],
        overflowRPM: Double,
        hysteresisCelsius: Double = 2.0,
        interpolation: CurveInterpolation = .stepped,
        sensorID: String = "max_soc"
    ) {
        self.stages = stages.sorted { $0.upperTempCelsius < $1.upperTempCelsius }
        self.overflowRPM = overflowRPM
        self.hysteresisCelsius = hysteresisCelsius
        self.interpolation = interpolation
        self.sensorID = sensorID
    }

    public static func defaultProfile(minRPM: Double, maxRPM: Double) -> FanCurveProfile {
        let low = max(minRPM, 1000)
        let span = max(400, maxRPM - low)
        return FanCurveProfile(
            stages: [
                TemperatureStage(upperTempCelsius: 50, targetRPM: (low + span * 0.08).rounded()),
                TemperatureStage(upperTempCelsius: 60, targetRPM: (low + span * 0.30).rounded()),
                TemperatureStage(upperTempCelsius: 72, targetRPM: (low + span * 0.58).rounded()),
                TemperatureStage(upperTempCelsius: 84, targetRPM: (low + span * 0.85).rounded())
            ],
            overflowRPM: maxRPM.rounded(),
            hysteresisCelsius: 2.0,
            interpolation: .stepped,
            sensorID: "max_soc"
        )
    }

    public static func quietProfile(minRPM: Double, maxRPM: Double) -> FanCurveProfile {
        let low = max(minRPM, 1000)
        let span = max(400, maxRPM - low)
        return FanCurveProfile(
            stages: [
                TemperatureStage(upperTempCelsius: 55, targetRPM: low.rounded()),
                TemperatureStage(upperTempCelsius: 68, targetRPM: (low + span * 0.22).rounded()),
                TemperatureStage(upperTempCelsius: 80, targetRPM: (low + span * 0.52).rounded()),
                TemperatureStage(upperTempCelsius: 90, targetRPM: (low + span * 0.85).rounded())
            ],
            overflowRPM: maxRPM.rounded(),
            hysteresisCelsius: 2.5,
            interpolation: .stepped,
            sensorID: "max_soc"
        )
    }

    public static func performanceProfile(minRPM: Double, maxRPM: Double) -> FanCurveProfile {
        let low = max(minRPM, 1000)
        let span = max(400, maxRPM - low)
        return FanCurveProfile(
            stages: [
                TemperatureStage(upperTempCelsius: 45, targetRPM: (low + span * 0.25).rounded()),
                TemperatureStage(upperTempCelsius: 55, targetRPM: (low + span * 0.50).rounded()),
                TemperatureStage(upperTempCelsius: 65, targetRPM: (low + span * 0.78).rounded()),
                TemperatureStage(upperTempCelsius: 75, targetRPM: maxRPM.rounded())
            ],
            overflowRPM: maxRPM.rounded(),
            hysteresisCelsius: 1.5,
            interpolation: .stepped,
            sensorID: "max_soc"
        )
    }
}

public struct FanReading: Identifiable, Hashable, Sendable {
    public let id: Int
    public let index: Int
    public let name: String
    public let currentRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    public let targetRPM: Double
    public let isManual: Bool

    public init(
        index: Int,
        name: String,
        currentRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        targetRPM: Double,
        isManual: Bool
    ) {
        self.id = index
        self.index = index
        self.name = name
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.isManual = isManual
    }

    public var speedFraction: Double {
        guard maxRPM > minRPM else { return 0 }
        return min(1.0, max(0.0, (currentRPM - minRPM) / (maxRPM - minRPM)))
    }
}

public struct TemperatureReading: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let celsius: Double
    public let category: String

    public init(id: String, name: String, celsius: Double, category: String) {
        self.id = id
        self.name = name
        self.celsius = celsius
        self.category = category
    }
}
