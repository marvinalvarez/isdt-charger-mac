import Charts
import SwiftUI

func clockText(_ seconds: Int) -> String {
    String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
}

/// Voltage, current and charge added over one record.
struct ChargeGraphs: View {
    let record: ChargeRecord
    var sideBySide = false

    var body: some View {
        if record.samples.count < 2 {
            Text("Not enough readings for a graph. The app records one every 10 seconds while a cell charges.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: sideBySide ? .infinity : nil, alignment: .center)
                .multilineTextAlignment(.center)
        } else {
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 10))
            layout {
                graph("Voltage (V)", .blue, fromZero: false) { Double($0.mv) / 1000 }
                graph("Current (A)", .orange, fromZero: true) { Double($0.ma) / 1000 }
                graph("Charged (mAh)", .green, fromZero: true) { Double($0.mah) }
            }
        }
    }

    private func graph(_ title: String, _ color: Color, fromZero: Bool,
                       _ value: @escaping (Sample) -> Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            Chart(record.samples, id: \.t) { sample in
                LineMark(x: .value("Minutes", Double(sample.t) / 60), y: .value(title, value(sample)))
                    .foregroundStyle(color)
            }
            .chartYScale(domain: .automatic(includesZero: fromZero))
            .chartXAxisLabel("minutes")
            .frame(minHeight: 100)
        }
    }
}

struct HistoryView: View {
    let records: [ChargeRecord]
    var remove: (ChargeRecord.ID) -> Void = { _ in }

    @State private var selection: ChargeRecord.ID?

    private var newestFirst: [ChargeRecord] { records.sorted { $0.started > $1.started } }
    private var selected: ChargeRecord? { records.first { $0.id == selection } ?? newestFirst.first }

    var body: some View {
        if records.isEmpty {
            ContentUnavailableView("No charges yet", systemImage: "chart.xyaxis.line",
                                   description: Text("Each charge the app sees is listed here with its graph."))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Table(newestFirst, selection: $selection) {
                    TableColumn("Date") { Text($0.when) }
                        .width(min: 180, ideal: 210)
                    TableColumn("Slot") { Text("\($0.slot)") }.width(34)
                    TableColumn("Type") { Text($0.chemistry) }.width(min: 60, ideal: 70)
                    TableColumn("Added") { Text("\($0.mah) mAh") }.width(min: 60, ideal: 70)
                    TableColumn("Resistance") { record in
                        HStack(spacing: 4) {
                            Text(record.ir.map { String(format: "%.0f mΩ", $0) } ?? "—")
                            if record.weak {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    .help("Higher resistance than usual")
                            }
                        }
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Time") { Text(clockText($0.seconds)) }.width(min: 55, ideal: 65)
                    TableColumn("Result") { Text($0.result.label) }.width(min: 90, ideal: 110)
                }
                .contextMenu(forSelectionType: ChargeRecord.ID.self) { ids in
                    Button("Delete", role: .destructive) { ids.forEach(remove) }
                        .disabled(ids.isEmpty)
                }
                if let record = selected {
                    Text("Slot \(record.slot) · \(record.when)")
                        .font(.headline)
                    ChargeGraphs(record: record, sideBySide: true).frame(height: 180)
                }
            }
            .monospacedDigit()
        }
    }
}
