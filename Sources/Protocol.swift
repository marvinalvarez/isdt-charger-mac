import Foundation

// Packet formats for the ISDT A8 Air. Read-only: nothing here builds a task write (13 EA).

enum Command {
    static let slots = Data([0x13, 0xE6, 0x00])    // to AF01
    static let input = Data([0x12, 0xE4, 0x00])    // to AF01
    static let programs = Data([0x12, 0xEC, 0x00]) // to AF01
    static let hardware = Data([0xE0])             // to AF02

    static func bind(_ uuid: Data) -> Data { Data([0x18]) + uuid + Data([0x00, 0x00]) } // to AF02
}

private let chemistryNames = [0: "LiHV", 1: "LiIon", 2: "LiFe", 3: "NiZn", 4: "NiMH/Cd", 5: "LiIon 1.5V", 6: "Auto"]
private let stateNames = [0: "idle", 1: "precharge", 2: "cc", 3: "charging", 4: "topoff", 5: "error", 6: "done"]

private func le(_ b: [UInt8], _ from: Int, _ count: Int) -> Int {
    (0..<count).reduce(0) { $0 | Int(b[from + $1]) << (8 * $1) }
}

/// The coding keys are the ones used in status.json.
struct Program: Codable, Equatable {
    var task: String
    var chemistry: String
    var setMA: Int
    var cutoffMV: Int
    var capMAh: Int
    enum CodingKeys: String, CodingKey {
        case task, chemistry, setMA = "set_ma", cutoffMV = "cutoff_mv", capMAh = "cap_mah"
    }
}

struct Slot: Encodable, Equatable, Identifiable {
    var slot: Int
    var state: String
    var percent: Int
    var mah: Int
    var mwh: Int
    var seconds: Int
    var type: String
    var ma: Int
    var mv: Int
    var irMOhm: Double?
    var error: Int
    var program: Program?

    var id: Int { slot }
    var isEmpty: Bool { state == "idle" && mv < 200 }
    var isActive: Bool { ["precharge", "cc", "charging", "topoff"].contains(state) }
    var watts: Double { Double(mv) / 1000 * Double(ma) / 1000 }

    enum CodingKeys: String, CodingKey {
        case slot, state, percent, mah, mwh, seconds, type, ma, mv, irMOhm = "ir_mohm", error, program
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(slot, forKey: .slot)
        try c.encode(state, forKey: .state)
        try c.encode(percent, forKey: .percent)
        try c.encode(mah, forKey: .mah)
        try c.encode(mwh, forKey: .mwh)
        try c.encode(seconds, forKey: .seconds)
        try c.encode(type, forKey: .type)
        try c.encode(ma, forKey: .ma)
        try c.encode(mv, forKey: .mv)
        try c.encode(irMOhm, forKey: .irMOhm) // null, not missing
        try c.encode(error, forKey: .error)
        try c.encodeIfPresent(program, forKey: .program)
    }
}

/// 31 E7 count, then 25 bytes per slot.
func parseSlots(_ data: Data) -> [Slot]? {
    let b = [UInt8](data)
    guard b.count >= 28, b[0] == 0x31, b[1] == 0xE7 else { return nil }
    let count = Int(b[2])
    guard (1...8).contains(count), b.count >= 3 + count * 25 else { return nil }
    return (0..<count).map { i in
        let o = 3 + i * 25
        let resistance = le(b, o + 21, 2)
        return Slot(
            slot: i + 1,
            state: stateNames[Int(b[o])] ?? "raw\(b[o])",
            percent: Int(b[o + 1]),
            mah: le(b, o + 2, 4),
            mwh: le(b, o + 6, 4),
            seconds: le(b, o + 10, 4) / 1000,
            type: chemistryNames[Int(b[o + 14])] ?? "raw\(b[o + 14])",
            ma: le(b, o + 15, 4),
            mv: le(b, o + 19, 2),
            irMOhm: (resistance > 0 && resistance < 10000) ? Double(resistance) / 100 : nil,
            error: le(b, o + 23, 2),
            program: nil)
    }
}

/// 31 ED count, then 12 bytes per slot.
func parsePrograms(_ data: Data) -> [Program]? {
    let b = [UInt8](data)
    guard b.count >= 3, b[0] == 0x31, b[1] == 0xED else { return nil }
    let count = Int(b[2])
    guard (1...8).contains(count), b.count >= 3 + count * 12 else { return nil }
    return (0..<count).map { i in
        let o = 3 + i * 12
        return Program(
            task: b[o] == 0 ? "charge" : "raw\(b[o])",
            chemistry: chemistryNames[Int(b[o + 1])] ?? "raw\(b[o + 1])",
            setMA: le(b, o + 2, 4),
            cutoffMV: le(b, o + 6, 2),
            capMAh: le(b, o + 8, 4))
    }
}

/// 31 E5: millivolts at bytes 3-4, milliamps at bytes 5-8.
func parseInput(_ data: Data) -> (volts: Double, amps: Double)? {
    let b = [UInt8](data)
    guard b.count >= 9, b[0] == 0x31, b[1] == 0xE5 else { return nil }
    return (Double(le(b, 3, 2)) / 1000, Double(le(b, 5, 4)) / 1000)
}

/// E1, hardware major/minor, software major/minor, then the model name.
func parseHardware(_ data: Data) -> (hardware: String, firmware: String, model: String)? {
    var b = [UInt8](data)
    if b.first != 0xE1 {
        guard b.count > 1, b[1] == 0xE1 else { return nil }
        b.removeFirst()
    }
    guard b.count >= 5 else { return nil }
    let model = String(decoding: b.dropFirst(5).filter { $0 > 0x20 && $0 < 0x7F }, as: UTF8.self)
    return ("\(b[1]).\(b[2])", "\(b[3]).\(b[4])", model)
}

/// A device in the sidebar.
struct Device: Identifiable, Equatable {
    var id: UUID
    var name: String
    var model: String?       // known once it has been connected to
    var rssi: Int
    var lastSeen: Date
    var unsupported = false
    var services: [String] = []
    var makerData = ""       // manufacturer data from the advertisement, in hex

    /// The two names the A8 Air advertises. The second may be shared by other ISDT models.
    var mayBeA8Air: Bool { name.lowercased().contains("a8air") || name == "ISDT BLE DEVICE" }
    var title: String { model ?? (name == "ISDT BLE DEVICE" ? "ISDT device" : name) }
    var shortID: String { String(id.uuidString.suffix(4)) }
}

/// Whether an advertisement looks like an ISDT device: by its name, or by the service they use.
func looksLikeISDT(name: String, services: [String]) -> Bool {
    let n = name.lowercased()
    return n.contains("isdt") || n.contains("a8air") || services.contains("AF00")
}

/// The device to connect to on its own, or nil to keep waiting.
/// A device the user clicked wins; then the one used last, which gets 3 s to show up before any other.
func autoPick(_ devices: [Device], chosen: UUID?, last: UUID?, searching: TimeInterval) -> UUID? {
    if let chosen { return devices.contains { $0.id == chosen && !$0.unsupported } ? chosen : nil }
    let usable = devices.filter { $0.mayBeA8Air && !$0.unsupported }
    if let last, usable.contains(where: { $0.id == last }) { return last }
    if last != nil, searching < 3 { return nil }
    return usable.max { $0.rssi < $1.rssi }?.id
}

struct Alert: Equatable {
    var title: String
    var body: String
}

/// Decides what to notify. Each cell is announced once, however often the charger tops it off.
struct Announcer {
    private var done: Set<Int> = []
    private var failed: Set<Int> = []
    private var last: [Slot] = []

    mutating func update(_ slots: [Slot]) -> [Alert] {
        let first = last.isEmpty // what had already finished before we were watching is not news
        var finished: [Slot] = []
        var alerts: [Alert] = []
        for s in slots {
            let before = last.first { $0.slot == s.slot }
            // Taken out, or swapped for another cell between two readings (the counter starts again).
            if s.isEmpty || (s.isActive && s.mah < (before?.mah ?? 0)) {
                done.remove(s.slot)
                failed.remove(s.slot)
            }
            if s.state == "done", done.insert(s.slot).inserted, !first { finished.append(s) }
            if s.state == "error", failed.insert(s.slot).inserted, !first {
                alerts.append(Alert(title: "Slot \(s.slot) has an error", body: "Error \(s.error)"))
            }
        }
        last = slots
        guard !finished.isEmpty else { return alerts }

        let cells = slots.filter { !$0.isEmpty }
        if cells.count > 1, cells.allSatisfy({ $0.state == "done" }) {
            alerts.append(Alert(title: "All \(cells.count) cells are fully charged", body: "You can take them out."))
        } else if finished.count == 1, let s = finished.first {
            alerts.append(Alert(title: "Slot \(s.slot) is fully charged",
                                body: "\(s.mah) mAh added, " + String(format: "%.2f V", Double(s.mv) / 1000)))
        } else {
            let list = finished.map { String($0.slot) }.joined(separator: ", ")
            alerts.append(Alert(title: "Slots \(list) are fully charged", body: "\(cells.filter(\.isActive).count) still charging"))
        }
        return alerts
    }
}

struct Status: Encodable {
    var updated: String
    var model = "ISDT A8 Air"
    var hardware: String?
    var firmware: String?
    var inputV: Double?
    var inputA: Double?
    var slots: [Slot]

    enum CodingKeys: String, CodingKey {
        case updated, model, hardware, firmware, inputV = "input_v", inputA = "input_a", slots
    }

    static func timestamp(_ date: Date, zone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = zone
        return f.string(from: date)
    }

    func json() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data()
    }
}
