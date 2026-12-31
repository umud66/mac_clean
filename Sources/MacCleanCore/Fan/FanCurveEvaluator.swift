import Foundation

public struct CurveEvaluationResult: Hashable, Sendable {
    public let targetRPM: Double
    /// Index into sorted stages, or `nil` when temperature is in the overflow (> highest stage) zone.
    public let activeStageIndex: Int?

    public init(targetRPM: Double, activeStageIndex: Int?) {
        self.targetRPM = targetRPM
        self.activeStageIndex = activeStageIndex
    }
}

/// Evaluates multi-stage temperature intervals with optional hysteresis and stepped/linear modes.
public enum FanCurveEvaluator {
    /// Computes the target RPM and active stage index for a given temperature.
    /// - Parameters:
    ///   - temperature: Current sensor temperature in °C.
    ///   - profile: User's multi-stage curve profile.
    ///   - previousStageIndex: Previously active stage index (`nil` means overflow zone, `-1` or `nil` when no prior state — pass `hasPreviousState: false` on first tick).
    ///   - minRPM: Hardware minimum RPM clamp.
    ///   - maxRPM: Hardware maximum RPM clamp.
    public static func evaluate(
        temperature: Double,
        profile: FanCurveProfile,
        previousStageIndex: Int?,
        hasPreviousState: Bool = false,
        minRPM: Double,
        maxRPM: Double
    ) -> CurveEvaluationResult {
        let stages = profile.stages.sorted { $0.upperTempCelsius < $1.upperTempCelsius }
        guard !stages.isEmpty else {
            let clamped = min(maxRPM, max(minRPM, profile.overflowRPM))
            return CurveEvaluationResult(targetRPM: clamped, activeStageIndex: nil)
        }

        // Determine raw stage index (first stage where temp <= upperTempCelsius; nil if > all stages)
        var rawStageIndex: Int? = nil
        for (idx, stage) in stages.enumerated() {
            if temperature <= stage.upperTempCelsius {
                rawStageIndex = idx
                break
            }
        }

        // Apply hysteresis when stepping DOWN to a cooler stage in stepped mode
        var effectiveStageIndex = rawStageIndex
        if profile.interpolation == .stepped && hasPreviousState && profile.hysteresisCelsius > 0 {
            let prevRank = previousStageIndex ?? stages.count
            let rawRank = rawStageIndex ?? stages.count

            if rawRank < prevRank {
                // Stepping down: only drop below boundary (prevRank - 1) if temp <= threshold - hysteresis
                var keptRank = prevRank
                while keptRank > rawRank {
                    let boundaryTemp = stages[keptRank - 1].upperTempCelsius
                    if temperature <= boundaryTemp - profile.hysteresisCelsius {
                        keptRank -= 1
                    } else {
                        break
                    }
                }
                effectiveStageIndex = keptRank >= stages.count ? nil : keptRank
            }
        }

        let targetRPM: Double
        switch profile.interpolation {
        case .stepped:
            if let idx = effectiveStageIndex {
                targetRPM = stages[idx].targetRPM
            } else {
                targetRPM = profile.overflowRPM
            }

        case .linear:
            if temperature <= stages[0].upperTempCelsius {
                targetRPM = stages[0].targetRPM
            } else if let last = stages.last, temperature >= last.upperTempCelsius {
                // Smooth ramp from last stage up to overflowRPM over +10°C
                let overDelta = min(1.0, max(0.0, (temperature - last.upperTempCelsius) / 10.0))
                targetRPM = last.targetRPM + (profile.overflowRPM - last.targetRPM) * overDelta
            } else {
                // Interpolate between adjacent stage thresholds
                var interpolated = stages[0].targetRPM
                for i in 0..<(stages.count - 1) {
                    let s0 = stages[i]
                    let s1 = stages[i + 1]
                    if temperature >= s0.upperTempCelsius && temperature <= s1.upperTempCelsius {
                        let span = max(0.1, s1.upperTempCelsius - s0.upperTempCelsius)
                        let t = (temperature - s0.upperTempCelsius) / span
                        interpolated = s0.targetRPM + (s1.targetRPM - s0.targetRPM) * t
                        break
                    }
                }
                targetRPM = interpolated
            }
        }

        let clamped = min(maxRPM, max(minRPM, targetRPM)).rounded()
        return CurveEvaluationResult(targetRPM: clamped, activeStageIndex: effectiveStageIndex)
    }
}
