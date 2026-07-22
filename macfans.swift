import Foundation
import IOKit

// MARK: - SMC Constants

private let SMC_CMD_READ_BYTES: UInt8 = 5
private let SMC_CMD_WRITE_BYTES: UInt8 = 6
private let SMC_CMD_READ_KEYINFO: UInt8 = 9
private let KERNEL_INDEX_SMC: UInt32 = 2

// Flattened SMC struct — 80 bytes, matches kernel's C layout exactly.
// Nested Swift structs have different trailing-padding rules than C,
// so every sub-struct is inlined with explicit padding bytes.
struct SMCKeyData {
    var key: UInt32 = 0
    var versMajor: UInt8 = 0
    var versMinor: UInt8 = 0
    var versBuild: UInt8 = 0
    var versReserved: UInt8 = 0
    var versRelease: UInt16 = 0
    var _pad0: UInt16 = 0
    var pLimitVersion: UInt16 = 0
    var pLimitLength: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var _pad1: UInt8 = 0
    var _pad2: UInt8 = 0
    var _pad3: UInt8 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var _pad4: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
              = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
}

// MARK: - Byte helpers

private func readByte(from data: SMCKeyData, at index: Int) -> UInt8 {
    withUnsafePointer(to: data.bytes) { ptr in
        UnsafeRawPointer(ptr).load(fromByteOffset: index, as: UInt8.self)
    }
}

private func setBytes(_ bytes: [UInt8], on data: inout SMCKeyData) {
    withUnsafeMutablePointer(to: &data.bytes) { ptr in
        let raw = UnsafeMutableRawPointer(ptr)
        for (i, b) in bytes.enumerated() {
            raw.storeBytes(of: b, toByteOffset: i, as: UInt8.self)
        }
    }
}

// MARK: - Codec helpers

private func fourCC(_ s: String) -> UInt32 {
    var v: UInt32 = 0
    for c in s.utf8.prefix(4) { v = (v << 8) | UInt32(c) }
    return v
}

private func decodeFLT(_ d: SMCKeyData) -> Double {
    withUnsafePointer(to: d.bytes) { ptr in
        Double(UnsafeRawPointer(ptr).load(as: Float32.self))
    }
}

private func encodeFLT(_ value: Double) -> [UInt8] {
    var f = Float32(value)
    return withUnsafePointer(to: &f) { ptr in
        let raw = UnsafeRawPointer(ptr)
        return (0..<4).map { raw.load(fromByteOffset: $0, as: UInt8.self) }
    }
}

private func decodeFPE2(_ d: SMCKeyData) -> Double {
    let raw = (UInt16(readByte(from: d, at: 0)) << 8) | UInt16(readByte(from: d, at: 1))
    return Double(raw) / 4.0
}

private func encodeFPE2(_ value: Double) -> [UInt8] {
    let raw = UInt16(max(0, min(65535, value * 4.0)))
    return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
}

private func decodeSP78(_ d: SMCKeyData) -> Double {
    let raw = Int16(bitPattern: (UInt16(readByte(from: d, at: 0)) << 8) | UInt16(readByte(from: d, at: 1)))
    return Double(raw) / 256.0
}

// MARK: - SMC Error

enum SMCError: Error, CustomStringConvertible {
    case serviceNotFound
    case openFailed(kern_return_t)
    case callFailed(String, String)

    var description: String {
        switch self {
        case .serviceNotFound:
            return "SMC service not found"
        case .openFailed(let r):
            return "Failed to open SMC (0x\(String(r, radix: 16))). Try running with sudo."
        case .callFailed(let key, let detail):
            return "SMC key \"\(key)\": \(detail)"
        }
    }
}

// MARK: - SMC Connection

final class SMC {
    private let conn: io_connect_t

    init() throws {
        assert(MemoryLayout<SMCKeyData>.stride == 80, "SMCKeyData layout mismatch")

        var service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSMCKeysEndpoint"))
        if service == 0 {
            service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSMC"))
        }
        guard service != 0 else { throw SMCError.serviceNotFound }

        var c: io_connect_t = 0
        let r = IOServiceOpen(service, mach_task_self_, 0, &c)
        IOObjectRelease(service)
        guard r == kIOReturnSuccess else { throw SMCError.openFailed(r) }
        self.conn = c
    }

    deinit { IOServiceClose(conn) }

    func read(_ key: String) throws -> SMCKeyData {
        var input = SMCKeyData()
        var output = SMCKeyData()

        input.key = fourCC(key)
        input.data8 = SMC_CMD_READ_KEYINFO
        try call(&input, &output)

        let savedDataType = output.dataType
        let savedDataSize = output.dataSize

        input.dataSize = output.dataSize
        input.dataType = output.dataType
        input.dataAttributes = output.dataAttributes
        input.data8 = SMC_CMD_READ_BYTES
        try call(&input, &output)

        output.dataType = savedDataType
        output.dataSize = savedDataSize
        return output
    }

    func write(_ key: String, bytes: [UInt8]) throws {
        var input = SMCKeyData()
        var output = SMCKeyData()

        input.key = fourCC(key)
        input.data8 = SMC_CMD_READ_KEYINFO
        try call(&input, &output)

        input.dataSize = output.dataSize
        input.dataType = output.dataType
        input.dataAttributes = output.dataAttributes
        input.data8 = SMC_CMD_WRITE_BYTES
        setBytes(bytes, on: &input)
        try call(&input, &output)
    }

    private func call(_ input: inout SMCKeyData, _ output: inout SMCKeyData) throws {
        var outSize = MemoryLayout<SMCKeyData>.stride
        let r = IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC,
                                          &input, MemoryLayout<SMCKeyData>.stride,
                                          &output, &outSize)
        guard r == kIOReturnSuccess else {
            let k = input.key
            let s = String(bytes: [UInt8((k>>24)&0xFF), UInt8((k>>16)&0xFF),
                                   UInt8((k>>8)&0xFF), UInt8(k&0xFF)], encoding: .ascii) ?? "????"
            if UInt32(bitPattern: r) == 0xE00002C1 { // kIOReturnNotPrivileged
                throw SMCError.callFailed(s, "permission denied — run with sudo")
            }
            throw SMCError.callFailed(s, "error 0x\(String(UInt32(bitPattern: r), radix: 16))")
        }
    }
}

// MARK: - Value decoding (type-aware)

func decodeFloat(_ smc: SMC, _ key: String) -> Double? {
    guard let d = try? smc.read(key) else { return nil }
    switch d.dataType {
    case fourCC("flt "):
        return decodeFLT(d)
    case fourCC("fpe2"):
        return decodeFPE2(d)
    case fourCC("sp78"):
        return decodeSP78(d)
    default:
        return nil
    }
}

func encodeForKey(_ smc: SMC, _ key: String, value: Double) throws -> [UInt8] {
    let info = try smc.read(key)
    switch info.dataType {
    case fourCC("flt "):
        return encodeFLT(value)
    case fourCC("fpe2"):
        return encodeFPE2(value)
    default:
        return encodeFLT(value)
    }
}

// MARK: - Fan info

struct FanInfo {
    let index: Int
    let actual: Double
    let minimum: Double
    let maximum: Double
    let target: Double
    let forced: Bool
}

func fanCount(_ smc: SMC) -> Int {
    guard let d = try? smc.read("FNum") else { return 0 }
    return Int(readByte(from: d, at: 0))
}

func fanInfo(_ smc: SMC, _ i: Int) throws -> FanInfo {
    let actual  = decodeFloat(smc, "F\(i)Ac") ?? 0
    let minimum = decodeFloat(smc, "F\(i)Mn") ?? 0
    let maximum = decodeFloat(smc, "F\(i)Mx") ?? 0
    let target  = decodeFloat(smc, "F\(i)Tg") ?? 0
    let mode = (try? smc.read("F\(i)Md")).map { readByte(from: $0, at: 0) } ?? 0
    return FanInfo(index: i, actual: actual, minimum: minimum,
                   maximum: maximum, target: target, forced: mode == 1)
}

func setFanSpeed(_ smc: SMC, fan: Int, rpm: Double) throws {
    try smc.write("F\(fan)Md", bytes: [1])
    let bytes = try encodeForKey(smc, "F\(fan)Tg", value: rpm)
    try smc.write("F\(fan)Tg", bytes: bytes)
}

func setAutoMode(_ smc: SMC, fan: Int) throws {
    try smc.write("F\(fan)Md", bytes: [0])
}

// MARK: - Temperatures

func readTemp(_ smc: SMC, _ key: String) -> Double? {
    guard let v = decodeFloat(smc, key), v > 5 && v < 130 else { return nil }
    return v
}

// MARK: - Display

func printStatus(_ smc: SMC) {
    let count = fanCount(smc)
    guard count > 0 else {
        print("No fans detected.")
        return
    }

    // Apple Silicon keys, then Intel fallbacks
    let tempSets: [[(String, String)]] = [
        [("Tp1C", "CPU die"), ("Tg0f", "GPU"), ("Th0P", "SoC")],
        [("TC0P", "CPU"), ("TG0D", "GPU")],
    ]

    for keys in tempSets {
        var found: [(String, Double)] = []
        for (k, label) in keys {
            if let t = readTemp(smc, k) { found.append((label, t)) }
        }
        if !found.isEmpty {
            print("Temperatures:")
            for (label, t) in found {
                print("  \(label): \(String(format: "%.1f", t))\u{00B0}C")
            }
            print()
            break
        }
    }

    print("Fans:")
    for i in 0..<count {
        guard let f = try? fanInfo(smc, i) else { continue }
        print("  Fan \(i):  \(String(format: "%4.0f", f.actual)) RPM  " +
              "[min \(String(format: "%.0f", f.minimum)) / " +
              "max \(String(format: "%.0f", f.maximum)) / " +
              "target \(String(format: "%.0f", f.target))]  " +
              "(\(f.forced ? "forced" : "auto"))")
    }
}

func usage() {
    let name = (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? "macfans"
    print("""
    \(name) — Mac fan control

    Usage:
      \(name)                Show fan speeds & temperatures
      \(name) set <rpm>      Set all fans to <rpm>
      \(name) set <n> <rpm>  Set fan <n> to <rpm>
      \(name) max            Set all fans to maximum
      \(name) auto           Restore automatic control

    Fan speed changes require sudo.
    """)
}

// MARK: - Main

do {
    let smc = try SMC()
    let args = Array(CommandLine.arguments.dropFirst())

    guard let cmd = args.first else {
        printStatus(smc)
        exit(0)
    }

    switch cmd {
    case "status", "s":
        printStatus(smc)

    case "set":
        if args.count == 2, let rpm = Double(args[1]) {
            for i in 0..<fanCount(smc) {
                try setFanSpeed(smc, fan: i, rpm: rpm)
                print("Fan \(i) \u{2192} \(String(format: "%.0f", rpm)) RPM (forced)")
            }
        } else if args.count == 3, let fan = Int(args[1]), let rpm = Double(args[2]) {
            try setFanSpeed(smc, fan: fan, rpm: rpm)
            print("Fan \(fan) \u{2192} \(String(format: "%.0f", rpm)) RPM (forced)")
        } else {
            fputs("Usage: macfans set [fan] <rpm>\n", stderr)
            exit(1)
        }

    case "max":
        for i in 0..<fanCount(smc) {
            let f = try fanInfo(smc, i)
            try setFanSpeed(smc, fan: i, rpm: f.maximum)
            print("Fan \(i) \u{2192} \(String(format: "%.0f", f.maximum)) RPM (max)")
        }

    case "auto":
        for i in 0..<fanCount(smc) {
            try setAutoMode(smc, fan: i)
            print("Fan \(i) \u{2192} auto")
        }

    case "-h", "--help", "help":
        usage()

    default:
        fputs("Unknown command: \(cmd)\n", stderr)
        usage()
        exit(1)
    }
} catch {
    fputs("Error: \(error)\n", stderr)
    exit(1)
}
