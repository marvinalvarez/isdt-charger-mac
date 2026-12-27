import Foundation

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL: \(what)"); exit(1) }
}

func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * $0)) & 0xFF) } }

// state, percent, mAh, mWh, ms, chemistry, mA, mV, resistance, error
var record: [UInt8] = [2, 57]
record += le(1234, 4)
record += le(1500, 4)
record += le(289_500, 4)
record += [4]
record += le(463, 4)
record += le(1376, 2)
record += le(2600, 2)
record += le(0, 2)
var frame: [UInt8] = [0x31, 0xE7, 8]
for _ in 0..<8 { frame += record }

check(frame.count == 203, "slot frame is 203 bytes")
let slots = parseSlots(Data(frame))
check(slots?.count == 8, "8 slots")
let s = slots![7]
check(s.slot == 8 && s.state == "cc" && s.percent == 57, "state and percent")
check(s.mah == 1234 && s.mwh == 1500 && s.seconds == 289, "charge and time")
check(s.type == "NiMH/Cd" && s.ma == 463 && s.mv == 1376, "chemistry, current, voltage")
check(s.irMOhm == 26 && s.error == 0 && !s.isEmpty && s.isActive, "resistance and flags")
check(parseSlots(Data(frame.dropLast())) == nil, "a short frame waits for the rest")

var program: [UInt8] = [0, 6]
program += le(500, 4)
program += le(1900, 2)
program += le(2000, 4)
var programFrame: [UInt8] = [0x31, 0xED, 8]
for _ in 0..<8 { programFrame += program }
let p = parsePrograms(Data(programFrame))
check(p?.first == Program(task: "charge", chemistry: "Auto", setMA: 500, cutoffMV: 1900, capMAh: 2000), "program")

var inputFrame: [UInt8] = [0x31, 0xE5, 0]
inputFrame += le(9080, 2)
inputFrame += le(197, 4)
let i = parseInput(Data(inputFrame))
check(i?.volts == 9.08 && i?.amps == 0.197, "input")

// A packet recorded from a real A8 Air.
let h = parseHardware(Data([0xE1, 0x01, 0x00, 0x02, 0x02, 0x41, 0x38, 0x41, 0x69, 0x72, 0x20, 0x20, 0x20]))
check(h?.hardware == "1.0" && h?.firmware == "2.2" && h?.model == "A8Air", "hardware")

// status.json keeps these keys.
var withProgram = slots!
withProgram[0].program = p![0]
withProgram[0].irMOhm = nil
let status = Status(updated: Status.timestamp(Date(timeIntervalSince1970: 0), zone: TimeZone(secondsFromGMT: 8 * 3600)!), hardware: "1.0", firmware: "2.2",
                    inputV: 9.08, inputA: 0.197, slots: withProgram)
let json = try! JSONSerialization.jsonObject(with: status.json()) as! [String: Any]
check(Set(json.keys) == ["updated", "model", "hardware", "firmware", "input_v", "input_a", "slots"], "top keys")
let first = (json["slots"] as! [[String: Any]])[0]
check(Set(first.keys) == ["slot", "state", "percent", "mah", "mwh", "seconds", "type", "ma", "mv", "ir_mohm", "error", "program"], "slot keys")
check(first["ir_mohm"] is NSNull, "missing resistance is null")
check(Set((first["program"] as! [String: Any]).keys) == ["task", "chemistry", "set_ma", "cutoff_mv", "cap_mah"], "program keys")
check(json["updated"] as? String == "1970-01-01T08:00:00+08:00", "time with its zone")
check(looksLikeISDT(name: "0000A8Air", services: []), "A8 Air name")
check(looksLikeISDT(name: "ISDT BLE DEVICE", services: []), "ISDT name")
check(looksLikeISDT(name: "", services: ["AF00"]), "ISDT service")
check(!looksLikeISDT(name: "AirPods", services: ["180F"]), "other devices are left out")

func device(_ name: String, _ rssi: Int) -> Device { Device(id: UUID(), name: name, rssi: rssi, lastSeen: Date()) }
let near = device("0000A8Air", -40), far = device("0000A8Air", -80), pack = device("ISDT Air8", -30)
let all = [far, near, pack]
check(autoPick(all, chosen: nil, last: nil, searching: 0) == near.id, "strongest A8 Air, not another model")
check(autoPick(all, chosen: nil, last: far.id, searching: 0) == far.id, "the one used last")
check(autoPick([near], chosen: nil, last: far.id, searching: 1) == nil, "wait for the one used last")
check(autoPick([near], chosen: nil, last: far.id, searching: 4) == near.id, "then take another")
check(autoPick(all, chosen: pack.id, last: near.id, searching: 9) == pack.id, "a click wins")
check(autoPick([near], chosen: far.id, last: nil, searching: 9) == nil, "wait for the clicked one")
var rejected = near
rejected.unsupported = true
check(autoPick([rejected, far], chosen: nil, last: nil, searching: 0) == far.id, "skip an unsupported device")
func cell(_ n: Int, _ state: String, _ mah: Int, mv: Int = 1450) -> Slot {
    Slot(slot: n, state: state, percent: 50, mah: mah, mwh: 0, seconds: 0, type: "NiMH/Cd", ma: 0, mv: mv,
         irMOhm: nil, error: 0, program: nil)
}
var a = Announcer()
let gone = cell(3, "idle", 0, mv: 0)
check(a.update([cell(1, "done", 90), cell(2, "charging", 10), gone]).isEmpty, "already done at start is not news")
check(a.update([cell(1, "done", 90), cell(2, "charging", 20), gone]).isEmpty, "nothing new")
check(a.update([cell(1, "done", 90), cell(2, "done", 30), gone]).map(\.title) == ["All 2 cells are fully charged"], "all done")
check(a.update([cell(1, "charging", 90), cell(2, "done", 30), gone]).isEmpty, "top-off starts")
check(a.update([cell(1, "done", 91), cell(2, "done", 30), gone]).isEmpty, "top-off is not announced again")
check(a.update([cell(1, "charging", 2), cell(2, "done", 30), gone]).isEmpty, "a new cell in slot 1")
check(a.update([cell(1, "charging", 5), cell(2, "done", 30), cell(3, "charging", 1)]).isEmpty, "both charging")
check(a.update([cell(1, "done", 80), cell(2, "done", 30), cell(3, "charging", 9)]).map(\.title) == ["Slot 1 is fully charged"], "one done")
check(a.update([cell(1, "done", 80), cell(2, "done", 30), cell(3, "error", 9)]).map(\.title) == ["Slot 3 has an error"], "error once")
check(a.update([cell(1, "done", 80), cell(2, "done", 30), cell(3, "error", 9)]).isEmpty, "not twice")
func reading(_ state: String, _ seconds: Int, _ mah: Int, ir: Double? = 12, mv: Int = 1450, slot: Int = 1) -> Slot {
    Slot(slot: slot, state: state, percent: 50, mah: mah, mwh: mah, seconds: seconds, type: "NiMH/Cd",
         ma: state == "charging" ? 500 : 0, mv: mv, irMOhm: ir, error: 0, program: nil)
}
let dev = UUID(), t0 = Date(timeIntervalSince1970: 1000)
var log = History()
check(log.update([reading("charging", 5, 1)], device: dev, now: t0), "a new charge is saved at once")
check(!log.update([reading("charging", 8, 1)], device: dev, now: t0 + 3), "nothing important")
_ = log.update([reading("charging", 16, 2)], device: dev, now: t0 + 11)
check(log.records.count == 1 && log.records[0].samples.map(\.t) == [5, 16], "a sample every 10 s")
check(log.update([reading("done", 20, 3)], device: dev, now: t0 + 15), "done")
check(log.records[0].result == .done && log.records[0].samples.last?.ma == 0, "the end is on the graph")
_ = log.update([reading("done", 20, 3)], device: dev, now: t0 + 9000)
check(log.records.count == 1, "a finished cell left in the bay stays one record")
_ = log.update([reading("idle", 20, 3, mv: 0)], device: dev, now: t0 + 9010)
check(log.records[0].closed && log.records[0].result == .done, "taken out after it finished")
_ = log.update([reading("charging", 400, 50)], device: dev, now: t0 + 9020)
_ = log.update([reading("charging", 2, 0)], device: dev, now: t0 + 9030)
check(log.records.count == 3 && log.records[1].result == .removed, "swapped between two readings")
let resumed = try! JSONDecoder().decode(History.self, from: JSONEncoder().encode(log))
check(resumed == log, "survives saving")
_ = log.update([reading("charging", 602, 80)], device: dev, now: t0 + 9630)
check(log.records.count == 3, "picked up again after the app was closed")
_ = log.update([reading("charging", 900, 90)], device: dev, now: t0 + 9640)
check(log.records.count == 4, "a counter faster than the clock is another charge")

func irs(_ values: [Double]) -> Set<Int> {
    weakSlots(values.enumerated().map { reading("charging", 60, 5, ir: $0.element, slot: $0.offset + 1) })
}
check(irs([8, 8, 16, 22]) == [], "ordinary spread")
check(irs([9, 10, 11, 45]) == [4], "one stands out")
check(irs([9, 60]) == [], "two cells are too few to compare")
check(irs([180]) == [1], "very high on its own")
var late = History()
_ = late.update([reading("done", 500, 60)], device: dev, now: t0)
check(late.records[0].seenFinished == true && late.records[0].started == t0, "start time unknown, so not guessed")
check(log.records[0].seenFinished == nil, "seen from the start")
print("All tests passed")
