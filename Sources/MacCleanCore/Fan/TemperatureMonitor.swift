import Foundation

/// Reads Mac temperature sensors from AppleSMC (both Apple Silicon M1–M4 and Intel keys).
/// Does not require Root privileges.
public final class TemperatureMonitor: @unchecked Sendable {
    private struct SensorSpec {
        let key: String
        let name: String
        let category: String
    }

    /// Well-known SMC temperature keys across Apple Silicon (M1/M2/M3/M4) and Intel Macs.
    private static let candidateSensors: [SensorSpec] = [
        // Apple Silicon SoC / CPU performance & efficiency cores
        SensorSpec(key: "Tp09", name: "CPU 性能核 #1", category: "CPU"),
        SensorSpec(key: "Tp0T", name: "CPU 性能核 #2", category: "CPU"),
        SensorSpec(key: "Tp01", name: "CPU 性能核 #3", category: "CPU"),
        SensorSpec(key: "Tp05", name: "CPU 性能核 #4", category: "CPU"),
        SensorSpec(key: "Tp0D", name: "CPU 性能核 #5", category: "CPU"),
        SensorSpec(key: "Tp0H", name: "CPU 性能核 #6", category: "CPU"),
        SensorSpec(key: "Tp0L", name: "CPU 性能核 #7", category: "CPU"),
        SensorSpec(key: "Tp0P", name: "CPU 性能核 #8", category: "CPU"),
        SensorSpec(key: "Tp0X", name: "CPU 能效核 #1", category: "CPU"),
        SensorSpec(key: "Tp0b", name: "CPU 能效核 #2", category: "CPU"),
        SensorSpec(key: "Te05", name: "CPU 能效核 A", category: "CPU"),
        SensorSpec(key: "Te0L", name: "CPU 能效核 B", category: "CPU"),
        SensorSpec(key: "Te0P", name: "CPU 能效核 C", category: "CPU"),
        SensorSpec(key: "Te0S", name: "CPU 能效核 D", category: "CPU"),
        SensorSpec(key: "Tf04", name: "SoC 核心 #1", category: "CPU"),
        SensorSpec(key: "Tf09", name: "SoC 核心 #2", category: "CPU"),
        SensorSpec(key: "Tf0A", name: "SoC 核心 #3", category: "CPU"),
        SensorSpec(key: "Tf0B", name: "SoC 核心 #4", category: "CPU"),
        SensorSpec(key: "Tf0D", name: "SoC 核心 #5", category: "CPU"),
        SensorSpec(key: "Tf0E", name: "SoC 核心 #6", category: "CPU"),
        // Apple Silicon GPU
        SensorSpec(key: "Tg05", name: "GPU 核心 #1", category: "GPU"),
        SensorSpec(key: "Tg0D", name: "GPU 核心 #2", category: "GPU"),
        SensorSpec(key: "Tg0L", name: "GPU 核心 #3", category: "GPU"),
        SensorSpec(key: "Tg0T", name: "GPU 核心 #4", category: "GPU"),
        SensorSpec(key: "Tg0f", name: "GPU 集群 #1", category: "GPU"),
        SensorSpec(key: "Tg0j", name: "GPU 集群 #2", category: "GPU"),
        SensorSpec(key: "Tf14", name: "GPU 芯片 #1", category: "GPU"),
        SensorSpec(key: "Tf18", name: "GPU 芯片 #2", category: "GPU"),
        SensorSpec(key: "Tf19", name: "GPU 芯片 #3", category: "GPU"),
        SensorSpec(key: "Tf1A", name: "GPU 芯片 #4", category: "GPU"),
        // Intel CPU & GPU
        SensorSpec(key: "TC0P", name: "CPU 封装", category: "CPU"),
        SensorSpec(key: "TC0D", name: "CPU 核心", category: "CPU"),
        SensorSpec(key: "TC0E", name: "CPU 核心 E", category: "CPU"),
        SensorSpec(key: "TC0F", name: "CPU 核心 F", category: "CPU"),
        SensorSpec(key: "TG0D", name: "GPU 核心", category: "GPU"),
        SensorSpec(key: "TG0P", name: "GPU 封装", category: "GPU"),
        // SSD / NAND & System
        SensorSpec(key: "TH0a", name: "SSD 固态硬盘 #1", category: "存储"),
        SensorSpec(key: "TH0b", name: "SSD 固态硬盘 #2", category: "存储"),
        SensorSpec(key: "TH0x", name: "NAND 闪存", category: "存储"),
        SensorSpec(key: "TaLP", name: "进风口 / 主板", category: "系统"),
        SensorSpec(key: "TaRF", name: "出风口 / 主板", category: "系统"),
        SensorSpec(key: "Ts0P", name: "机身温度", category: "系统"),
        SensorSpec(key: "TB0T", name: "电池温度", category: "电池")
    ]

    private var discoveredSpecs: [SensorSpec]?

    public init() {}

    public func readTemperatures(using smc: AppleSMC) -> [TemperatureReading] {
        let specsToRead: [SensorSpec]
        if let cached = discoveredSpecs {
            specsToRead = cached
        } else {
            var valid: [SensorSpec] = []
            for spec in Self.candidateSensors {
                if let val = try? smc.readNumber(spec.key), val > 10.0 && val < 125.0 {
                    valid.append(spec)
                }
            }
            discoveredSpecs = valid
            specsToRead = valid
        }

        var readings: [TemperatureReading] = []
        readings.reserveCapacity(specsToRead.count)
        for spec in specsToRead {
            if let val = try? smc.readNumber(spec.key), val > 5.0 && val < 130.0 {
                readings.append(TemperatureReading(
                    id: spec.key,
                    name: spec.name,
                    celsius: val,
                    category: spec.category
                ))
            }
        }
        return readings
    }

    /// Computes aggregate temperature for a given sensorID (`max_soc`, `avg_cpu`, `max_gpu`, or a specific SMC key).
    public static func resolveControlTemperature(sensorID: String, readings: [TemperatureReading]) -> Double? {
        guard !readings.isEmpty else { return nil }
        switch sensorID {
        case "max_soc":
            let soc = readings.filter { $0.category == "CPU" || $0.category == "GPU" }
            let pool = soc.isEmpty ? readings : soc
            return pool.map(\.celsius).max()
        case "avg_cpu":
            let cpu = readings.filter { $0.category == "CPU" }
            let pool = cpu.isEmpty ? readings : cpu
            return pool.map(\.celsius).reduce(0, +) / Double(pool.count)
        case "max_gpu":
            let gpu = readings.filter { $0.category == "GPU" }
            return gpu.map(\.celsius).max() ?? readings.map(\.celsius).max()
        default:
            return readings.first(where: { $0.id == sensorID })?.celsius ?? readings.map(\.celsius).max()
        }
    }
}
