import Foundation

/// One reading on a graph. `t` is the charger's own session time in seconds.
struct Sample: Codable, Equatable {
    var t: Int
    var mv: Int
    var ma: Int
    var mah: Int
}

/// The charge of one cell in one slot.
struct ChargeRecord: Codable, Identifiable, Equatable {
    enum Result: String, Codable {
        case charging, done, removed, error

        var label: String {
            switch self {
            case .charging: "Charging"
            case .done: "Fully charged"
            case .removed: "Taken out early"
            case .error: "Error"
            }
        }
    }

    var id = UUID()
    var device: UUID
    var slot: Int
    var started: Date
    var lastSeen: Date
    var seconds = 0
    var chemistry: String
    var mah = 0
    var mwh = 0
    var ir: Double?
    var weak = false
    var result = Result.charging
    var closed = false // the cell has left the bay; later readings belong to another record
    var samples: [Sample] = []
    var seenFinished: Bool? // it was over before the app first saw it, so `started` is when it was seen

    var when: String {
        let time = started.formatted(date: .abbreviated, time: .shortened)
        return seenFinished == true ? "Finished by \(time)" : time
    }
}

struct History: Codable, Equatable {
    var records: [ChargeRecord] = []

    static let limit = 300          // records kept
    static let sampleLimit = 360    // per record; beyond this every other one is dropped
    static let sampleSpacing = 10   // seconds

    /// Takes a reading of all slots. Returns true when something worth saving at once has happened.
    mutating func update(_ slots: [Slot], device: UUID, now: Date) -> Bool {
        var important = false
        let weak = weakSlots(slots)
        for s in slots {
            let latest = records.lastIndex { $0.device == device && $0.slot == s.slot }

            if s.isEmpty {
                if let i = latest, !records[i].closed {
                    close(i)
                    important = true
                }
                continue
            }
            guard s.isActive || s.state == "done" || s.state == "error", s.seconds > 0 || s.mah > 0 else { continue }

            var index: Int
            if let i = latest, continues(records[i], s, now: now) {
                index = i
            } else {
                if let i = latest, !records[i].closed { close(i) }
                records.append(ChargeRecord(device: device, slot: s.slot,
                                            started: s.isActive ? now.addingTimeInterval(-Double(s.seconds)) : now,
                                            lastSeen: now, chemistry: s.type))
                index = records.count - 1
                if !s.isActive { records[index].seenFinished = true }
                important = true
            }

            var r = records[index]
            let before = r.result
            r.lastSeen = now
            r.seconds = s.seconds
            r.mah = s.mah
            r.mwh = s.mwh
            r.chemistry = s.type
            if let ir = s.irMOhm { r.ir = ir }
            if weak.contains(s.slot) { r.weak = true }
            if s.state == "done" { r.result = .done }
            if s.state == "error" { r.result = .error }

            let finished = r.result != before
            let due = r.samples.last.map { s.seconds >= $0.t + Self.sampleSpacing } ?? true
            if due && (s.isActive || r.samples.isEmpty) || finished && s.seconds > (r.samples.last?.t ?? -1) {
                r.samples.append(Sample(t: s.seconds, mv: s.mv, ma: s.ma, mah: s.mah))
                if r.samples.count > Self.sampleLimit {
                    r.samples = r.samples.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
                }
            }
            records[index] = r
            if finished { important = true }
        }
        if records.count > Self.limit { records.removeFirst(records.count - Self.limit) }
        return important
    }

    /// The charger's counters only go up during one charge, and no faster than the clock.
    private func continues(_ r: ChargeRecord, _ s: Slot, now: Date) -> Bool {
        !r.closed && s.seconds >= r.seconds - 2 && s.mah >= r.mah - 1
            && Double(s.seconds - r.seconds) <= now.timeIntervalSince(r.lastSeen) + 15
    }

    private mutating func close(_ i: Int) {
        records[i].closed = true
        if records[i].result == .charging { records[i].result = .removed }
    }
}

private func median(_ values: [Double]) -> Double {
    let v = values.sorted()
    return v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
}

/// Slots whose cell has much more internal resistance than the other cells of its type now in the charger,
/// or, for NiMH, a high value on its own. A rough hint: a dirty contact reads high too.
func weakSlots(_ slots: [Slot]) -> Set<Int> {
    let measured = slots.filter { !$0.isEmpty && $0.irMOhm != nil }
    var weak: Set<Int> = []
    for s in measured {
        let ir = s.irMOhm!
        let others = measured.filter { $0.slot != s.slot && $0.type == s.type }.compactMap(\.irMOhm)
        if others.count >= 2, ir >= median(others) * 1.8, ir - median(others) >= 20 { weak.insert(s.slot) }
        if s.type == "NiMH/Cd", ir >= 150 { weak.insert(s.slot) }
    }
    return weak
}
