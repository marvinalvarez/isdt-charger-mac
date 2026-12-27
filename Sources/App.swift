import SwiftUI
import UserNotifications

@main
struct ChargerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var charger = Charger()

    var body: some Scene {
        Window("ISDT Charger", id: "main") {
            ContentView(charger: charger)
        }
        .defaultSize(width: 1040, height: 640)
        .commands { SidebarCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep polling on time when the window is hidden. The Mac may still sleep.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching the charger")
        UNUserNotificationCenter.current().delegate = self
    }

    // Closing the window keeps the app watching; click the Dock icon to bring it back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

struct ContentView: View {
    @ObservedObject var charger: Charger
    @AppStorage("showDevices") private var showDevices = true
    @AppStorage("page") private var page = "charger"

    private var stale: Bool { charger.link != .connected }

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { showDevices ? .all : .detailOnly },
            set: { showDevices = $0 != .detailOnly })) {
            sidebar.navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } detail: {
            Group {
                if page == "history" {
                    HistoryView(records: charger.history.records, remove: charger.removeRecord)
                        .padding(20)
                        .frame(minWidth: 680, minHeight: 560)
                } else {
                    readings
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $page) {
                        Text("Charger").tag("charger")
                        Text("History").tag("history")
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .task { charger.checkNotifications() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            charger.saveHistory()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            charger.checkNotifications()
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { charger.selectedID }, set: { charger.select($0) })) {
            Section("ISDT devices") {
                ForEach(charger.devices) { device in
                    DeviceRow(charger: charger, device: device)
                        .tag(device.id)
                }
                if charger.devices.isEmpty {
                    Text("None detected").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if charger.link == .unauthorized {
                permissionNotice
            }
            if charger.notificationsBlocked {
                notificationNotice
            }
            if charger.slots.isEmpty {
                ContentUnavailableView(charger.link.label, systemImage: "battery.100.bolt",
                                       description: Text("Power the charger and keep it near this Mac. Disconnect the phone app if it is connected."))
            } else {
                summary
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    let weak = weakSlots(charger.slots)
                    ForEach(charger.slots) { slot in
                        SlotCard(slot: slot, weak: weak.contains(slot.slot), record: record(for: slot))
                    }
                }
                .opacity(stale ? 0.45 : 1)
                Spacer(minLength: 0)
            }
        }
        .padding(20)
        .frame(minWidth: 680, minHeight: 560)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(charger.link == .connected ? .green : .orange).frame(width: 9, height: 9)
            Text(charger.link.label).font(.headline)
            if stale, let updated = charger.updated {
                Text("Last reading \(updated.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var permissionNotice: some View {
        HStack {
            Text("Allow ISDT Charger under Privacy & Security › Bluetooth.")
            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
            }
        }
    }

    private var notificationNotice: some View {
        HStack {
            Text("Notifications are off, so you won't be told when charging finishes.")
            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
            }
        }
    }

    /// The record of the cell that is in the slot now.
    private func record(for slot: Slot) -> ChargeRecord? {
        guard !slot.isEmpty, let id = charger.selectedID else { return nil }
        return charger.history.records.last { $0.device == id && $0.slot == slot.slot && !$0.closed }
    }

    private var summary: some View {
        let volts = charger.inputV ?? 0, amps = charger.inputA ?? 0
        // An empty bay keeps the count of the cell that was taken out, so it is left out.
        let cells = charger.slots.filter { !$0.isEmpty }
        let mah = cells.reduce(0) { $0 + $1.mah }
        let wh = Double(cells.reduce(0) { $0 + $1.mwh }) / 1000
        return HStack(spacing: 12) {
            Fact(label: "USB-C input", value: String(format: "%.2f V", volts), note: String(format: "%.2f A", amps))
            Fact(label: "Power", value: String(format: "%.1f W", volts * amps),
                 note: String(format: "%.1f W left of 27", max(0, 27 - volts * amps)))
            Fact(label: "Cells in charger", value: "\(mah) mAh", note: String(format: "%.2f Wh", wh))
            Fact(label: "Charging", value: "\(charger.slots.filter(\.isActive).count) of 8",
                 note: "\(charger.slots.filter { $0.state == "done" }.count) done")
            Fact(label: "Firmware", value: charger.firmware ?? "—", note: "Hardware \(charger.hardware ?? "—")")
        }
    }
}

struct DeviceRow: View {
    @ObservedObject var charger: Charger
    let device: Device

    @State private var showDetails = false
    @State private var hover: Task<Void, Never>?

    /// The state of the link, only for the selected device.
    private var link: Charger.Link? { device.id == charger.selectedID ? charger.link : nil }

    private var isLinked: Bool { link == .connected || link == .connecting || link == .searching }

    private var status: String {
        if device.unsupported { return "Not supported" }
        switch link {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .searching: return "Reconnecting…"
        case .paused: return "Disconnected"
        default: return signal
        }
    }

    private var signal: String {
        device.rssi > -60 ? "Strong signal" : device.rssi > -80 ? "Fair signal" : "Weak signal"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "battery.100.bolt")
                .foregroundStyle(link == .connected ? .green : .secondary)
            VStack(alignment: .leading) {
                Text(device.title).lineLimit(1)
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(isLinked ? "Disconnect" : "Connect") {
                showDetails = false
                if isLinked { charger.disconnect() } else { charger.select(device.id) }
            }
            .buttonStyle(PillButton(filled: !isLinked))
            .fixedSize()
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { inside in
            hover?.cancel()
            // A short wait before showing, so passing over the list doesn't flash cards.
            hover = Task {
                try? await Task.sleep(for: .milliseconds(inside ? 450 : 200))
                if !Task.isCancelled { showDetails = inside }
            }
        }
        .popover(isPresented: $showDetails, arrowEdge: .trailing) { details }
    }

    private var details: some View {
        let connected = link == .connected
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
            Text(device.title).font(.headline)
            row("Status", status)
            row("Advertised as", device.name)
            row("Signal", "\(signal), \(device.rssi) dBm")
            if !connected {
                row("Last seen", device.lastSeen.formatted(date: .omitted, time: .standard))
            }
            row("Identifier", device.id.uuidString)
            row("Services", device.services.isEmpty ? "—" : device.services.joined(separator: ", "))
            row("Maker data", device.makerData.isEmpty ? "—" : device.makerData)
            if connected {
                Divider()
                row("Firmware", charger.firmware ?? "—")
                row("Hardware", charger.hardware ?? "—")
                if let v = charger.inputV, let a = charger.inputA {
                    row("USB-C input", String(format: "%.2f V · %.2f A · %.1f W", v, a, v * a))
                }
                row("Slots", "\(charger.slots.filter { !$0.isEmpty }.count) of \(charger.slots.count) in use")
                row("Charging", "\(charger.slots.filter(\.isActive).count)")
                row("Done", "\(charger.slots.filter { $0.state == "done" }.count)")
                row("Errors", "\(charger.slots.filter { $0.state == "error" }.count)")
            }
        }
        .font(.callout)
        .monospacedDigit()
        .padding(16)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Solid in both looks, so it reads on a plain row and on the blue selected one.
struct PillButton: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(filled ? Color.white : Color.red)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(filled ? Color.green : Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? Color.clear : Color.red.opacity(0.35)))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct Fact: View {
    let label: String, value: String, note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(note).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct SlotCard: View {
    let slot: Slot
    var weak = false
    var record: ChargeRecord?
    @State private var showDetail = false

    private var level: Double { slot.isEmpty ? 0 : Double(max(0, min(100, slot.percent))) / 100 }

    private var phase: String {
        if slot.isEmpty { return "Empty" }
        switch slot.state {
        case "cc": return "Constant current"
        case "topoff": return "Top-off"
        default: return slot.state.capitalized
        }
    }

    private var tint: Color {
        if slot.state == "error" { return .red }
        // Red at 0%, amber at 50%, green at 100%, as on the web page.
        let hue = level <= 0.5 ? 4 + level * 68 : 38 + (level - 0.5) * 168
        return Color(hue: hue / 360, saturation: 0.8, brightness: 0.82)
    }

    var body: some View {
        Button { showDetail.toggle() } label: {
            VStack(spacing: 6) {
                HStack {
                    Text("Slot \(slot.slot)").font(.caption.weight(.semibold))
                    Spacer()
                    if slot.isActive { Image(systemName: "bolt.fill").foregroundStyle(.yellow).font(.caption) }
                }
                battery
                Text(phase).font(.caption.weight(.medium))
                Text(slot.isEmpty ? " " : String(format: "%.3f V · %.2f A", Double(slot.mv) / 1000, Double(slot.ma) / 1000))
                Text(slot.isEmpty ? " " : "\(slot.mah) mAh · \(clock)").foregroundStyle(.secondary)
                Label("High resistance", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .opacity(weak ? 1 : 0) // always takes its line, so the cards stay level
                    .accessibilityHidden(!weak)
            }
            .font(.caption)
            .monospacedDigit()
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(weak ? Color.orange : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showDetail) {
            HStack(alignment: .top, spacing: 0) {
                detail
                if let record {
                    ChargeGraphs(record: record).frame(width: 320).padding(16)
                }
            }
        }
    }

    private var battery: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.5)).frame(width: 16, height: 6)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 8).fill(.background)
                Rectangle().fill(tint).frame(height: 104 * (slot.state == "error" ? 1 : level))
            }
            .frame(width: 46, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.5), lineWidth: 1.5))
            .overlay {
                if !slot.isEmpty {
                    Text("\(slot.percent)%").font(.callout.weight(.bold))
                        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 2)
                }
            }
        }
    }

    private var clock: String { clockText(slot.seconds) }

    private var detail: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            row("Phase", phase)
            row("Voltage", String(format: "%.3f V", Double(slot.mv) / 1000))
            row("Current", String(format: "%.3f A of 1.00 A", Double(slot.ma) / 1000))
            row("Power", String(format: "%.2f W", slot.watts))
            row("Charged", "\(slot.mah) mAh · " + String(format: "%.3f Wh", Double(slot.mwh) / 1000))
            row("Time", clock)
            row("Chemistry", slot.type)
            row("Resistance", slot.irMOhm.map { String(format: "%.0f mΩ", $0) } ?? "—")
            row("Error", slot.error == 0 ? "None" : "\(slot.error)")
            if weak {
                Label("Weak cell? Check the contacts first.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .gridCellColumns(2)
            }
            if let p = slot.program {
                Divider()
                row("Program", "\(p.task.capitalized), \(p.chemistry)")
                row("Set current", p.setMA > 0 ? String(format: "%.2f A", Double(p.setMA) / 1000) : "Charger decides")
                row("Cutoff", p.cutoffMV > 0 ? "\(p.cutoffMV) mV" : "Default")
                row("Capacity cap", p.capMAh > 0 ? "\(p.capMAh) mAh" : "None")
            }
        }
        .monospacedDigit()
        .padding(16)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }
}
