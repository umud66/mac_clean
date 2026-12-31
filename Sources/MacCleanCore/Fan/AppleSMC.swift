import Foundation
import IOKit

public enum SMCError: LocalizedError {
    case serviceNotFound
    case openFailed(kern_return_t)
    case callFailed(String, kern_return_t)
    case keyNotFound(String)
    case invalidData(String)
    case notAuthorized

    public var errorDescription: String? {
        switch self {
        case .serviceNotFound:
            return "未找到 AppleSMC 服务（当前硬件可能不支持）"
        case .openFailed(let kr):
            return "打开 AppleSMC 连接失败 (kern_return=\(kr))"
        case .callFailed(let key, let kr):
            return "读写 SMC 键 \(key) 失败 (kern_return=\(kr))"
        case .keyNotFound(let key):
            return "SMC 键不存在：\(key)"
        case .invalidData(let detail):
            return "SMC 数据格式异常：\(detail)"
        case .notAuthorized:
            return "修改风扇转速需要管理员 (Root) 权限"
        }
    }
}

/// Low-level IOKit bridge to AppleSMC supporting both Apple Silicon (`flt `, `F0Md`, `Ftst`)
/// and Intel (`fpe2`, `FS! `) Macs.
public final class AppleSMC: @unchecked Sendable {
    private static let kKernelIndexSMC: UInt32 = 2
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCWriteKey: UInt8 = 6
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let kSMCParamStructSize = 80

    /// Exact 80-byte AppleSMC `SMCParamStruct` layout (immune to Swift struct reordering/padding):
    /// - 0..3:   key (UInt32, host endian)
    /// - 4..11:  vers (6 bytes + 2 pad)
    /// - 12..27: pLimitData (16 bytes)
    /// - 28..31: keyInfo.dataSize (UInt32, host endian)
    /// - 32..35: keyInfo.dataType (UInt32, host endian)
    /// - 36:     keyInfo.dataAttributes (UInt8)
    /// - 40:     result (UInt8)
    /// - 41:     status (UInt8)
    /// - 42:     data8 (UInt8)
    /// - 44..47: data32 (UInt32, host endian)
    /// - 48..79: bytes (32 bytes)
    private struct SMCBuffer {
        var raw = [UInt8](repeating: 0, count: AppleSMC.kSMCParamStructSize)

        var key: UInt32 {
            get { readUInt32(at: 0) }
            set { writeUInt32(newValue, at: 0) }
        }
        var dataSize: UInt32 {
            get { readUInt32(at: 28) }
            set { writeUInt32(newValue, at: 28) }
        }
        var dataType: UInt32 {
            get { readUInt32(at: 32) }
            set { writeUInt32(newValue, at: 32) }
        }
        var result: UInt8 {
            get { raw[40] }
            set { raw[40] = newValue }
        }
        var data8: UInt8 {
            get { raw[42] }
            set { raw[42] = newValue }
        }
        var data32: UInt32 {
            get { readUInt32(at: 44) }
            set { writeUInt32(newValue, at: 44) }
        }

        func payloadBytes(count: Int) -> [UInt8] {
            let n = min(32, max(0, count))
            return Array(raw[48..<(48 + n)])
        }

        mutating func setPayloadBytes(_ bytes: [UInt8], count: Int) {
            let n = min(32, min(bytes.count, max(0, count)))
            for i in 0..<n {
                raw[48 + i] = bytes[i]
            }
        }

        private func readUInt32(at offset: Int) -> UInt32 {
            UInt32(raw[offset])
                | (UInt32(raw[offset + 1]) << 8)
                | (UInt32(raw[offset + 2]) << 16)
                | (UInt32(raw[offset + 3]) << 24)
        }

        private mutating func writeUInt32(_ value: UInt32, at offset: Int) {
            raw[offset] = UInt8(value & 0xFF)
            raw[offset + 1] = UInt8((value >> 8) & 0xFF)
            raw[offset + 2] = UInt8((value >> 16) & 0xFF)
            raw[offset + 3] = UInt8((value >> 24) & 0xFF)
        }
    }

    public struct SMCValue: Sendable {
        public let key: String
        public let dataType: String
        public let dataSize: UInt32
        public let bytes: [UInt8]

        public init(key: String, dataType: String, dataSize: UInt32, bytes: [UInt8]) {
            self.key = key
            self.dataType = dataType
            self.dataSize = dataSize
            self.bytes = bytes
        }
    }

    private var connection: io_connect_t = 0
    private let lock = NSLock()

    public init() throws {
        let matching = IOServiceMatching("AppleSMC")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            throw SMCError.serviceNotFound
        }
        defer { IOObjectRelease(service) }

        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == kIOReturnSuccess else {
            throw SMCError.openFailed(result)
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    // MARK: - Raw Key Operations

    public func readKey(_ key: String) throws -> SMCValue {
        lock.lock()
        defer { lock.unlock() }

        let keyCode = Self.fourCharCode(key)
        var input = SMCBuffer()
        input.key = keyCode
        input.data8 = Self.kSMCGetKeyInfo

        let infoOut = try callSMC(input, keyLabel: key)
        if infoOut.result == 132 { // kSMCKeyNotFound
            throw SMCError.keyNotFound(key)
        }
        let dataSize = infoOut.dataSize
        let dataType = Self.fourCharString(infoOut.dataType)
        guard dataSize > 0, dataSize <= 32 else {
            throw SMCError.invalidData("\(key) size=\(dataSize)")
        }

        var readInput = SMCBuffer()
        readInput.key = keyCode
        readInput.dataSize = dataSize
        readInput.data8 = Self.kSMCReadKey

        let readOut = try callSMC(readInput, keyLabel: key)
        let bytes = readOut.payloadBytes(count: Int(dataSize))
        return SMCValue(key: key, dataType: dataType, dataSize: dataSize, bytes: bytes)
    }

    public func writeKey(_ key: String, bytes: [UInt8]) throws {
        lock.lock()
        defer { lock.unlock() }

        let keyCode = Self.fourCharCode(key)
        var infoIn = SMCBuffer()
        infoIn.key = keyCode
        infoIn.data8 = Self.kSMCGetKeyInfo
        let infoOut = try callSMC(infoIn, keyLabel: key)
        if infoOut.result == 132 {
            throw SMCError.keyNotFound(key)
        }

        let expectedSize = Int(infoOut.dataSize)
        guard expectedSize > 0, expectedSize <= 32 else {
            throw SMCError.invalidData("\(key) size=\(expectedSize)")
        }

        var writeIn = SMCBuffer()
        writeIn.key = keyCode
        writeIn.dataSize = UInt32(expectedSize)
        writeIn.data8 = Self.kSMCWriteKey
        writeIn.setPayloadBytes(bytes, count: expectedSize)

        let out = try callSMC(writeIn, keyLabel: key)
        if out.result != 0 {
            if out.result == 133 { // not privileged
                throw SMCError.notAuthorized
            }
            throw SMCError.callFailed(key, kern_return_t(out.result))
        }
    }

    private func callSMC(_ input: SMCBuffer, keyLabel: String) throws -> SMCBuffer {
        var output = SMCBuffer()
        var outSize = Self.kSMCParamStructSize

        let kr = input.raw.withUnsafeBytes { inPtr in
            output.raw.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(
                    connection,
                    Self.kKernelIndexSMC,
                    inPtr.baseAddress,
                    Self.kSMCParamStructSize,
                    outPtr.baseAddress,
                    &outSize
                )
            }
        }
        guard kr == kIOReturnSuccess else {
            throw SMCError.callFailed(keyLabel, kr)
        }
        return output
    }

    // MARK: - Typed Decoding & Encoding

    public func readNumber(_ key: String) throws -> Double {
        let val = try readKey(key)
        return try Self.decodeNumber(val)
    }

    public func writeNumber(_ key: String, value: Double) throws {
        let current = try readKey(key)
        let bytes = try Self.encodeNumber(value, dataType: current.dataType, dataSize: Int(current.dataSize))
        try writeKey(key, bytes: bytes)
    }

    public static func decodeNumber(_ val: SMCValue) throws -> Double {
        switch val.dataType {
        case "flt ":
            guard val.bytes.count >= 4 else { throw SMCError.invalidData(val.key) }
            let bits = UInt32(val.bytes[0])
                | (UInt32(val.bytes[1]) << 8)
                | (UInt32(val.bytes[2]) << 16)
                | (UInt32(val.bytes[3]) << 24)
            return Double(Float(bitPattern: bits))
        case "fpe2":
            guard val.bytes.count >= 2 else { throw SMCError.invalidData(val.key) }
            let raw = (UInt16(val.bytes[0]) << 8) | UInt16(val.bytes[1])
            return Double(raw) / 4.0
        case "sp78":
            guard val.bytes.count >= 2 else { throw SMCError.invalidData(val.key) }
            let raw = Int16(bitPattern: (UInt16(val.bytes[0]) << 8) | UInt16(val.bytes[1]))
            return Double(raw) / 256.0
        case "ui8 ":
            guard let first = val.bytes.first else { throw SMCError.invalidData(val.key) }
            return Double(first)
        case "ui16":
            guard val.bytes.count >= 2 else { throw SMCError.invalidData(val.key) }
            return Double((UInt16(val.bytes[0]) << 8) | UInt16(val.bytes[1]))
        case "ui32":
            guard val.bytes.count >= 4 else { throw SMCError.invalidData(val.key) }
            let raw = (UInt32(val.bytes[0]) << 24)
                | (UInt32(val.bytes[1]) << 16)
                | (UInt32(val.bytes[2]) << 8)
                | UInt32(val.bytes[3])
            return Double(raw)
        default:
            throw SMCError.invalidData("unsupported type \(val.dataType) for \(val.key)")
        }
    }

    public static func encodeNumber(_ value: Double, dataType: String, dataSize: Int) throws -> [UInt8] {
        switch dataType {
        case "flt ":
            let bits = Float(value).bitPattern
            return [
                UInt8(bits & 0xFF),
                UInt8((bits >> 8) & 0xFF),
                UInt8((bits >> 16) & 0xFF),
                UInt8((bits >> 24) & 0xFF)
            ]
        case "fpe2":
            let clamped = max(0, min(16383.75, value))
            let raw = UInt16((clamped * 4.0).rounded())
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
        case "ui8 ":
            let clamped = max(0, min(255, value))
            return [UInt8(clamped.rounded())]
        case "ui16":
            let clamped = max(0, min(65535, value))
            let raw = UInt16(clamped.rounded())
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
        default:
            throw SMCError.invalidData("cannot encode type \(dataType) (size \(dataSize))")
        }
    }

    // MARK: - High-Level Fan Operations

    public func readFanCount() -> Int {
        (try? Int(readNumber("FNum"))) ?? 0
    }

    public func readFans() -> [FanReading] {
        let count = readFanCount()
        guard count > 0 else { return [] }

        var result: [FanReading] = []
        for idx in 0..<count {
            let current = (try? readNumber("F\(idx)Ac")) ?? 0
            let minRPM = (try? readNumber("F\(idx)Mn")) ?? 1000
            let maxRPM = (try? readNumber("F\(idx)Mx")) ?? 5000
            let target = (try? readNumber("F\(idx)Tg")) ?? current

            let isManual: Bool
            if let md = try? readNumber("F\(idx)Md") {
                isManual = Int(md) != 0
            } else if let fs = try? readNumber("FS! ") {
                isManual = (Int(fs) & (1 << idx)) != 0
            } else {
                isManual = false
            }

            let name = count == 1 ? "主风扇" : (idx == 0 ? "左侧风扇" : "右侧风扇 #\(idx + 1)")
            result.append(FanReading(
                index: idx,
                name: name,
                currentRPM: current,
                minRPM: minRPM,
                maxRPM: maxRPM,
                targetRPM: target,
                isManual: isManual
            ))
        }
        return result
    }

    /// Sets manual target RPM for a fan (requires Root privileges).
    /// Handles both Apple Silicon (`Ftst` + `F0Md` + `F0Tg`) and Intel (`FS! ` + `F0Tg`).
    public func setManualRPM(fanIndex: Int, rpm: Double) throws {
        let minRPM = (try? readNumber("F\(fanIndex)Mn")) ?? 1000
        let maxRPM = (try? readNumber("F\(fanIndex)Mx")) ?? 6000
        let clamped = min(maxRPM, max(minRPM, rpm))

        // On Apple Silicon (M1–M4), unlock thermal diagnostic mode if `Ftst` key exists.
        if (try? readKey("Ftst")) != nil {
            try? writeNumber("Ftst", value: 1)
        }

        if (try? readKey("F\(fanIndex)Md")) != nil {
            // Apple Silicon per-fan mode key: 1 = forced/manual
            try writeNumber("F\(fanIndex)Md", value: 1)
            try writeNumber("F\(fanIndex)Tg", value: clamped)
        } else if let fsVal = try? readNumber("FS! ") {
            // Intel bitmask forced mode
            let mask = Int(fsVal) | (1 << fanIndex)
            try writeNumber("FS! ", value: Double(mask))
            try writeNumber("F\(fanIndex)Tg", value: clamped)
        } else {
            try writeNumber("F\(fanIndex)Tg", value: clamped)
        }
    }

    /// Restores automatic macOS thermal control for a single fan (requires Root privileges).
    public func setAutoMode(fanIndex: Int) throws {
        if (try? readKey("F\(fanIndex)Md")) != nil {
            try writeNumber("F\(fanIndex)Md", value: 0)
        } else if let fsVal = try? readNumber("FS! ") {
            let mask = Int(fsVal) & ~(1 << fanIndex)
            try writeNumber("FS! ", value: Double(mask))
        }
    }

    /// Restores automatic macOS thermal control for ALL fans and releases `Ftst`.
    public func setAllAutoMode() {
        let count = readFanCount()
        for idx in 0..<count {
            try? setAutoMode(fanIndex: idx)
        }
        if (try? readKey("Ftst")) != nil {
            try? writeNumber("Ftst", value: 0)
        }
    }

    // MARK: - Helpers

    private static func fourCharCode(_ str: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in str.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private static func fourCharString(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(decoding: bytes, as: UTF8.self)
    }
}
