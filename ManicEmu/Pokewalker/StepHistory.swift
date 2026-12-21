// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreMotion
import Foundation

/// Each consumer owns its pedometer and advances its own checkpoint after accepting a day.
enum StepHistory {
    static var canQuery: Bool {
        CMPedometer.isStepCountingAvailable() && CMPedometer.authorizationStatus() != .denied &&
            CMPedometer.authorizationStatus() != .restricted
    }

    static func oldestDate(relativeTo end: Date) -> Date {
        end.addingTimeInterval(-7 * 24 * 60 * 60)
    }

    static func queryDay(_ meter: CMPedometer, from start: Date, to end: Date, calendar: Calendar,
                         completion: @escaping (Date, UInt32?, Error?) -> Void) {
        let until = min(calendar.dateInterval(of: .day, for: start)?.end ?? end, end)
        meter.queryPedometerData(from: start, to: until) { data, error in
            let steps = data.flatMap { UInt32(exactly: $0.numberOfSteps.int64Value) }
            DispatchQueue.main.async {
                completion(until, steps, error)
            }
        }
    }
}
