import Foundation
import PWUsageBilling

/// Five-minute series from one site-local day. Field names also decode legacy archive rows.
public struct EnergyHistoryDay: Codable, Equatable, Sendable {
    public let dayStart: Date
    public var slots: [Float?]
    public var load: [Float?]?
    public var grid: [Float?]?
    public var battery: [Float?]?
    public var soc: [Float?]?

    public init(
        dayStart: Date,
        slots: [Float?],
        load: [Float?]? = nil,
        grid: [Float?]? = nil,
        battery: [Float?]? = nil,
        soc: [Float?]? = nil
    ) {
        self.dayStart = dayStart
        self.slots = slots
        self.load = load
        self.grid = grid
        self.battery = battery
        self.soc = soc
    }
}

/// Pure projections of stored readings. File access, sync and retention stay in the app.
public enum EnergyHistory {
    public struct Hour: Equatable, Sendable {
        public let hourStart: Date
        public let energyWh: Double
        public let complete: Bool
    }

    public static func samples(of days: [EnergyHistoryDay]) -> [(timestamp: Date, solarWh: Double)] {
        days.flatMap { day in
            day.slots.enumerated().compactMap { index, value in
                guard let value, value.isFinite, value >= 0 else { return nil }
                return (timestamp: day.dayStart.addingTimeInterval(Double(index * 300)), solarWh: Double(value))
            }
        }
    }

    public static func readingDays(_ days: [EnergyHistoryDay], timeZone identifier: String?) -> [String] {
        guard let zone = identifier.flatMap(TimeZone.init(identifier:)) else { return [] }
        return days
            .filter { $0.slots.contains { $0.map { $0.isFinite && $0 >= 0 } ?? false } }
            .map { dayString($0.dayStart, timeZone: zone) }
            .sorted()
    }

    public static func flowRows(
        _ days: [EnergyHistoryDay], timeZone: String?, from startDate: Date, to endDate: Date,
        skippingIncomplete: Bool
    ) -> [EnergyFlowDay]? {
        let daysInRange = days
            .filter { $0.dayStart >= startDate && $0.dayStart <= endDate }
            .sorted { $0.dayStart < $1.dayStart }
        guard !daysInRange.isEmpty else { return [] }
        guard let zone = timeZone.flatMap(TimeZone.init(identifier:)) else { return nil }
        var result: [EnergyFlowDay] = []
        result.reserveCapacity(daysInRange.count)
        for stored in daysInRange {
            guard let load = stored.load,
                  let grid = stored.grid,
                  let battery = stored.battery,
                  let soc = stored.soc else {
                if skippingIncomplete { continue }
                return nil
            }
            result.append(EnergyFlowDay(
                day: Self.dayString(stored.dayStart, timeZone: zone),
                dayStart: stored.dayStart,
                solarWh: stored.slots,
                loadWh: load,
                gridWh: grid,
                batteryWh: battery,
                batterySoc: soc
            ))
        }
        return result
    }

    public static func oldestDayMissingFlows(_ days: [EnergyHistoryDay], timeZone: String?) -> String? {
        guard let zone = timeZone.flatMap(TimeZone.init(identifier:)),
              let oldest = days
                  .filter({ $0.load == nil || $0.grid == nil || $0.battery == nil || $0.soc == nil })
                  .min(by: { $0.dayStart < $1.dayStart }) else {
            return nil
        }
        return Self.dayString(oldest.dayStart, timeZone: zone)
    }

    public static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 1970, components.month ?? 1, components.day ?? 1)
    }

    public static func hourlyActuals(
        _ days: [EnergyHistoryDay], timeZone: String?, now: Date, daysBack: Int
    ) -> [Hour] {
        guard let identifier = timeZone, let zone = TimeZone(identifier: identifier) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -daysBack, to: today) else { return [] }
        var slotsByTime: [Date: [Float?]] = [:]
        // Only the recent days can hold a slot in range; the rest of a long history is skipped.
        for day in days where day.dayStart >= start.addingTimeInterval(-86_400) {
            for (index, value) in day.slots.enumerated() {
                let timestamp = day.dayStart.addingTimeInterval(Double(index * 300))
                slotsByTime[timestamp, default: []].append(value)
            }
        }
        var buckets: [Date: (values: [Date: Double], invalid: Bool)] = [:]
        for (timestamp, candidates) in slotsByTime where timestamp >= start && timestamp <= now {
            let hour = Date(timeIntervalSince1970: floor(timestamp.timeIntervalSince1970 / 3600) * 3600)
            var bucket = buckets[hour] ?? ([:], false)
            guard timestamp.timeIntervalSince1970.truncatingRemainder(dividingBy: 300) == 0,
                  candidates.count == 1, let value = candidates[0], value.isFinite, value >= 0 else {
                bucket.invalid = true
                buckets[hour] = bucket
                continue
            }
            bucket.values[timestamp] = Double(value)
            buckets[hour] = bucket
        }
        return buckets.keys.sorted().map { hour in
            let bucket = buckets[hour] ?? ([:], true)
            let energy = bucket.values.values.reduce(0, +)
            return Hour(hourStart: hour, energyWh: (energy * 10).rounded() / 10,
                        complete: !bucket.invalid && bucket.values.count == 12)
        }
    }
}
