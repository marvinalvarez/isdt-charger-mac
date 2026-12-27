import CoreBluetooth
import Foundation
import UserNotifications

private let service = CBUUID(string: "AF00")
private let af01 = CBUUID(string: "AF01")
private let af02 = CBUUID(string: "AF02")

/// The 16 bytes this Mac introduces itself with: random, made on first launch and then kept.
private let clientID: Data = {
    let key = "clientID"
    if let saved = UserDefaults.standard.data(forKey: key), saved.count == 16 { return saved }
    let new = withUnsafeBytes(of: UUID().uuid) { Data($0) }
    UserDefaults.standard.set(new, forKey: key)
    return new
}()

/// Holds the Bluetooth link and polls the charger. All callbacks arrive on the main queue.
final class Charger: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Link: Equatable {
        case starting, unauthorized, bluetoothOff, searching, connecting, connected, unsupported, paused

        var label: String {
            switch self {
            case .starting: "Starting…"
            case .unauthorized: "Bluetooth not allowed"
            case .bluetoothOff: "Bluetooth is off"
            case .searching: "Looking for the charger…"
            case .connecting: "Connecting…"
            case .connected: "Connected"
            case .unsupported: "This model isn't supported"
            case .paused: "Disconnected"
            }
        }
    }

    @Published private(set) var link: Link = .starting { didSet { if link != oldValue { log(link.label) } } }
    @Published private(set) var slots: [Slot] = []
    @Published private(set) var inputV: Double?
    @Published private(set) var inputA: Double?
    @Published private(set) var hardware: String?
    @Published private(set) var firmware: String?
    @Published private(set) var updated: Date?

    @Published private(set) var devices: [Device] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var notificationsBlocked = false
    @Published private(set) var history = History()

    private var central: CBCentralManager!
    private var found: [UUID: CBPeripheral] = [:]
    private var chosenID: UUID?      // clicked in the sidebar
    private var dataID: UUID?        // the device the readings on screen came from
    private var announcer = Announcer()
    private var historySaved = Date()
    private var historyURL: URL { Self.folder.appendingPathComponent("history.json") }
    private var testSent = false
    private var searchStart = Date()
    private static let lastKey = "lastDevice"
    private var peripheral: CBPeripheral?
    private var write01: CBCharacteristic?
    private var write02: CBCharacteristic?
    private var notifying: Set<CBUUID> = []
    private var buffers: [CBUUID: Data] = [:]
    private var programs: [Program] = []
    private var bound = false
    private var timer: Timer?
    private var tick = 0
    private var lastReply = Date()

    static let folder: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ISDT Charger")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    override init() {
        super.init()
        if let data = try? Data(contentsOf: historyURL) {
            if let saved = try? JSONDecoder().decode(History.self, from: data) {
                history = saved
            } else {
                // Keep a file that can't be read, instead of writing over it.
                try? FileManager.default.moveItem(at: historyURL, to: Self.folder
                    .appendingPathComponent("history-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
        central = CBCentralManager(delegate: self, queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.step() }
    }

    func disconnect() {
        drop()
        link = .paused // scanning goes on, so the sidebar stays current
    }

    /// A click on a device or on its Connect button.
    func select(_ id: UUID?) {
        guard let id, id != selectedID || link == .paused || link == .unsupported else { return }
        drop()
        chosenID = id
        if let i = devices.firstIndex(where: { $0.id == id }) { devices[i].unsupported = false }
        connect(id)
    }

    // MARK: - Connection

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            if link != .paused { search() }
        case .unauthorized: reset(); link = .unauthorized
        case .poweredOff: reset(); devices = []; found = [:]; link = .bluetoothOff
        default: break
        }
    }

    private func search() {
        reset()
        searchStart = Date()
        link = .searching
    }

    private func connect(_ id: UUID) {
        guard central.state == .poweredOn, let p = found[id] else { return }
        reset()
        if id != dataID {
            slots = []
            programs = []
            announcer = Announcer()
            (inputV, inputA, hardware, firmware, updated) = (nil, nil, nil, nil, nil)
            dataID = id
        }
        selectedID = id
        peripheral = p
        p.delegate = self
        link = .connecting
        lastReply = Date()
        central.connect(p)
    }

    private func reset() {
        // A connected device doesn't advertise: restart its clock so it isn't pruned as soon as it is let go.
        if let i = devices.firstIndex(where: { $0.id == peripheral?.identifier }) { devices[i].lastSeen = Date() }
        peripheral = nil
        write01 = nil
        write02 = nil
        notifying = []
        buffers = [:]
        bound = false
        tick = 0
    }

    private func drop() {
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        reset()
    }

    /// The current device can't be read. Stay on it if the user clicked it, otherwise look further.
    private func reject(_ reason: String) {
        guard let id = peripheral?.identifier else { return }
        log(reason)
        if let i = devices.firstIndex(where: { $0.id == id }) { devices[i].unsupported = true }
        drop()
        if chosenID == id { link = .unsupported } else { search() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        let id = p.identifier
        guard found[id] != nil || looksLikeISDT(name: name, services: services) else { return }
        found[id] = p
        let rssi = RSSI.intValue == 127 ? -100 : RSSI.intValue // 127 means unknown
        if let i = devices.firstIndex(where: { $0.id == id }) {
            guard Date().timeIntervalSince(devices[i].lastSeen) > 2 else { return }
            if !name.isEmpty { devices[i].name = name.trimmingCharacters(in: .whitespaces) }
            if !services.isEmpty { devices[i].services = services }
            devices[i].rssi = rssi
            devices[i].lastSeen = Date()
        } else {
            let maker = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?
                .map { String(format: "%02x", $0) }.joined() ?? "none"
            log("Seen \(name) \(id.uuidString.suffix(4)), services \(services), maker data \(maker)")
            devices.append(Device(id: id, name: name.isEmpty ? "ISDT device" : name.trimmingCharacters(in: .whitespaces),
                                  rssi: rssi, lastSeen: Date(), services: services,
                                  makerData: maker == "none" ? "" : maker))
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral == self.peripheral { search() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral == self.peripheral { search() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral == self.peripheral, error == nil else { return }
        guard let s = peripheral.services?.first(where: { $0.uuid == service }) else {
            return reject("No charger service on this device")
        }
        peripheral.discoverCharacteristics([af01, af02], for: s) // never touch the FFE* ones
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard peripheral == self.peripheral else { return }
        for c in s.characteristics ?? [] {
            if c.uuid == af01 { write01 = c }
            if c.uuid == af02 { write02 = c }
            peripheral.setNotifyValue(true, for: c)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard peripheral == self.peripheral, c.isNotifying else { return }
        notifying.insert(c.uuid)
        guard notifying.count == 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.peripheral == peripheral, let w = self.write02 else { return }
            peripheral.writeValue(Command.bind(clientID), for: w, type: .withResponse)
        }
    }

    // MARK: - Polling

    private func step() {
        // A connected charger stops advertising, so the current one is never pruned.
        let cutoff = Date().addingTimeInterval(-20)
        let gone = devices.filter { $0.lastSeen < cutoff && $0.id != peripheral?.identifier }.map(\.id)
        if !gone.isEmpty {
            devices.removeAll { gone.contains($0.id) }
            for id in gone { found[id] = nil }
            if let chosenID, gone.contains(chosenID) { self.chosenID = nil }
            if let selectedID, gone.contains(selectedID) {
                self.selectedID = nil
                if link == .unsupported { search() }
            }
        }

        if link == .searching,
           let id = autoPick(devices, chosen: chosenID,
                             last: UserDefaults.standard.string(forKey: Self.lastKey).flatMap(UUID.init),
                             searching: Date().timeIntervalSince(searchStart)) {
            connect(id)
        }

        guard link == .connecting || link == .connected else { return }
        if Date().timeIntervalSince(lastReply) > 12 {
            if let d = devices.first(where: { $0.id == selectedID }), !d.mayBeA8Air {
                return reject("No reply from this device")
            }
            log("No reply from the charger, reconnecting")
            drop()
            search()
            return
        }
        guard bound, let p = peripheral, let w1 = write01, let w2 = write02 else { return }
        if tick % 6 == 4 { p.readRSSI() }
        // One command per half second, in a 3 second cycle. The model is confirmed before anything else is asked.
        if firmware == nil {
            if tick % 4 == 0 { p.writeValue(Command.hardware, for: w2, type: .withResponse) }
        } else {
            switch tick % 6 {
            case 0: p.writeValue(Command.slots, for: w1, type: .withResponse)
            case 1: p.writeValue(Command.input, for: w1, type: .withResponse)
            case 2: p.writeValue(Command.programs, for: w1, type: .withResponse)
            default: break
            }
        }
        tick += 1
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard peripheral == self.peripheral, let value = c.value, !value.isEmpty else { return }
        // A reply longer than the MTU arrives in pieces: a piece that starts with 0x31 opens a new one.
        if value.first == 0x31 { buffers[c.uuid] = value } else if buffers[c.uuid] != nil { buffers[c.uuid]!.append(value) }

        if !bound, value.first == 0x19, value != Data([0x19, 0x00]) {
            log("Charger answered the introduction with " + value.map { String(format: "%02x", $0) }.joined())
        }
        if !bound, value.prefix(2) == Data([0x19, 0x00]) {
            bound = true
            lastReply = Date()
        } else if let h = parseHardware(value) {
            if let i = devices.firstIndex(where: { $0.id == selectedID }), !h.model.isEmpty {
                devices[i].model = h.model
            }
            if !h.model.isEmpty, !h.model.contains("A8Air") {
                return reject("Found \(h.model), not an A8 Air")
            }
            lastReply = Date()
            if let selectedID { UserDefaults.standard.set(selectedID.uuidString, forKey: Self.lastKey) }
            hardware = h.hardware
            firmware = h.firmware
        } else if let whole = buffers[c.uuid] {
            if let parsed = parseSlots(whole) {
                buffers[c.uuid] = nil
                receive(parsed)
            } else if let parsed = parseInput(whole) {
                buffers[c.uuid] = nil
                (inputV, inputA) = (parsed.volts, parsed.amps)
            } else if let parsed = parsePrograms(whole) {
                buffers[c.uuid] = nil
                programs = parsed
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil, RSSI.intValue != 127,
              let i = devices.firstIndex(where: { $0.id == peripheral.identifier }) else { return }
        devices[i].rssi = RSSI.intValue
    }

    private func receive(_ parsed: [Slot]) {
        var next = parsed
        for i in next.indices where i < programs.count { next[i].program = programs[i] }
        for alert in announcer.update(next) { notify(alert) }
        slots = next
        lastReply = Date()
        updated = lastReply
        link = .connected

        if let id = selectedID {
            let important = history.update(next, device: id, now: lastReply)
            if important || lastReply.timeIntervalSince(historySaved) > 30 { saveHistory() }
        }

        // The last reading, kept on disk. Waits for the other replies so it is complete.
        guard inputV != nil, !programs.isEmpty, firmware != nil else { return }
        let status = Status(updated: Status.timestamp(lastReply), hardware: hardware, firmware: firmware,
                            inputV: inputV, inputA: inputA, slots: next)
        let json = status.json()
        try? json.write(to: Self.folder.appendingPathComponent("status.json"), options: .atomic)
    }

    // MARK: - History

    func saveHistory() {
        historySaved = Date()
        try? JSONEncoder().encode(history).write(to: historyURL, options: .atomic)
    }

    func removeRecord(_ id: ChargeRecord.ID) {
        history.records.removeAll { $0.id == id }
        saveHistory()
    }

    // MARK: - Notifications

    func notify(_ alert: Alert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            DispatchQueue.main.async {
                self.log("Notified: \(alert.title)" + (error.map { " (failed: \($0.localizedDescription))" } ?? ""))
            }
        }
    }

    /// Asks once, then keeps track of whether macOS lets the notifications through.
    func checkNotifications() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            center.getNotificationSettings { settings in
                DispatchQueue.main.async { self.log("Notification setting \(settings.authorizationStatus.rawValue)") }
            }
            DispatchQueue.main.async {
                self.notificationsBlocked = !granted
                self.log("Notifications \(granted ? "allowed" : "not allowed")"
                         + (error.map { ": \($0.localizedDescription)" } ?? ""))
                if granted, CommandLine.arguments.contains("--test-notification"), !self.testSent {
                    self.testSent = true
                    self.notify(Alert(title: "Test from ISDT Charger", body: "This is how a full charge will be announced."))
                }
            }
        }
    }

    // MARK: - Log

    func log(_ message: String) {
        let url = Self.folder.appendingPathComponent("app.log")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let line = Data("\(Status.timestamp(Date())) \(message)\n".utf8)
        if size > 200_000 || !FileManager.default.fileExists(atPath: url.path) {
            try? line.write(to: url)
        } else if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
            try? h.close()
        }
    }
}
