// SPDX-License-Identifier: AGPL-3.0-or-later
import WidgetKit
import CoreMotion
import SwiftUI

private struct ActivityEntry: TimelineEntry {
    var date = Date()
    var snapshot: FaceSnapshot
}

private struct ActivityProvider: TimelineProvider {
    func placeholder(in context: Context) -> ActivityEntry {
        ActivityEntry(snapshot: FaceSnapshot(device: UUID(), name: "Pokéwalker", steps: 3020, watts: 151, updated: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (ActivityEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : ActivityEntry(snapshot: .read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ActivityEntry>) -> Void) {
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let next = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(86400)
        let snapshot = FaceSnapshot.read()
        func deliver(_ value: FaceSnapshot) {
            var midnight = value
            midnight.steps = 0
            let refresh = value.device == nil ? next : min(next, now.addingTimeInterval(900))
            completion(Timeline(entries: [ActivityEntry(date: now, snapshot: value),
                                          ActivityEntry(date: next, snapshot: midnight)], policy: .after(refresh)))
        }
        guard snapshot.device != nil else { deliver(snapshot); return }
        var base = snapshot
        if !calendar.isDate(snapshot.updated, inSameDayAs: now) { base.steps = 0 }
        // Read-only projection. Only the Watch app commits steps to the EEPROM.
        guard let through = snapshot.through, through < now, CMPedometer.isStepCountingAvailable(),
              CMPedometer.authorizationStatus() == .authorized else { deliver(base); return }
        let meter = CMPedometer()
        let start = max(through, now.addingTimeInterval(-604800))
        meter.queryPedometerData(from: start, to: now) { total, _ in
            guard FaceSnapshot.read() == snapshot else { deliver(FaceSnapshot.read()); return }
            var projection = base
            let steps = total?.numberOfSteps.intValue ?? 0
            projection.watts = min(9999, snapshot.watts + (steps + (snapshot.partialWatt ?? 0)) / 20)
            if start >= today {
                projection.steps = min(99999, base.steps + steps)
                deliver(projection)
            } else {
                meter.queryPedometerData(from: today, to: now) { [meter] result, _ in
                    _ = meter
                    var value = projection
                    value.steps = min(99999, result?.numberOfSteps.intValue ?? 0)
                    deliver(FaceSnapshot.read() == snapshot ? value : FaceSnapshot.read())
                }
            }
        }
    }
}

private struct ManicActivityView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ActivityEntry
    var data: FaceSnapshot { entry.snapshot }
    var walking: Bool { data.device != nil }
    var icon: String { walking ? "figure.walk" : data.cards > 0 && data.games == 0 ? "memorychip" : "gamecontroller.fill" }
    var number: String { walking ? data.steps.formatted() : (data.games > 0 ? data.games : data.cards).formatted() }
    var title: String { walking ? data.name : data.recent.isEmpty ? "Manic EMU" : data.recent }
    var summary: String {
        if walking { return "\(number) · \(data.watts) W" }
        if data.games == 0 { return data.cards == 0 ? "Manic EMU" : "\(number) VMU" }
        return "\(number) 🎮 · \(data.minutes / 60)h \(data.minutes % 60)m"
    }

    @ViewBuilder private var display: some View {
        switch family {
        case .accessoryInline:
            Label(summary, systemImage: icon)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: icon).font(.headline).widgetAccentable()
                Text(summary).font(.body.monospacedDigit())
                if walking {
                    ProgressView(value: min(1, Double(data.steps)/Double(max(1, data.goal))))
                } else if data.cards > 0 && data.games > 0 {
                    Label("\(data.cards) VMU", systemImage: "memorychip").font(.caption2)
                }
            }.lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryCorner:
            Image(systemName: icon).font(.title3.bold()).widgetAccentable().widgetLabel { Text(summary) }
        default:
            ZStack {
                if walking {
                    Gauge(value: min(1, Double(data.steps)/Double(max(1, data.goal)))) { EmptyView() }
                        .gaugeStyle(.accessoryCircularCapacity)
                } else { AccessoryWidgetBackground() }
                VStack(spacing: 0) {
                    Image(systemName: icon).font(.caption.bold()).widgetAccentable()
                    Text(number == "0" && !walking ? "EMU" : number).font(.caption2.bold()).minimumScaleFactor(0.5)
                }.padding(5)
            }
        }
    }

    var body: some View {
        display.privacySensitive().containerBackground(.black, for: .widget)
            .widgetURL(URL(string: walking ? "manicemu://walker/\(data.device?.uuidString ?? "")" : "manicemu://library"))
    }
}

@main
struct ManicActivity: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: FaceSnapshot.kind, provider: ActivityProvider()) { entry in
            ManicActivityView(entry: entry)
        }
        .configurationDisplayName("Manic EMU")
        .description("Pokéwalker · Game Library · VMU")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
