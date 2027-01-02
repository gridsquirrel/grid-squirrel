import Foundation
import PWUsageHistoryProcessing
import Testing

struct EnergyHistoryTests {
    private let start = Date(timeIntervalSince1970: 0)

    private func day(_ offset: TimeInterval = 0, slots: [Float?] = [2]) -> EnergyHistoryDay {
        EnergyHistoryDay(dayStart: start.addingTimeInterval(offset), slots: slots,
                         load: [3], grid: [-1], battery: [2], soc: [nil])
    }

    @Test func legacyRowsDecodeWithoutFlowFields() throws {
        let data = Data(#"{"dayStart":0,"slots":[null,1]}"#.utf8)
        let row = try JSONDecoder().decode(EnergyHistoryDay.self, from: data)
        #expect(row.dayStart == Date(timeIntervalSinceReferenceDate: 0))
        #expect(row.slots == [nil, 1])
        #expect(row.load == nil)
        #expect(row.soc == nil)
    }

    @Test func samplesKeepTheirOriginalSlotAndZeroReadings() {
        let rows = [day(slots: [0, -1, .nan, nil, .infinity, 2])]
        let samples = EnergyHistory.samples(of: rows)
        #expect(samples.map(\.solarWh) == [0, 2])
        #expect(samples.map(\.timestamp) == [start, start.addingTimeInterval(1500)])
    }

    @Test func localDatesAreSortedAndExcludeEmptyDays() {
        let rows = [day(172800), day(86400, slots: [nil, -1]), day(slots: [0])]
        #expect(EnergyHistory.readingDays(rows, timeZone: "America/Chicago") == ["1969-12-31", "1970-01-02"])
        #expect(EnergyHistory.readingDays(rows, timeZone: nil).isEmpty)
    }

    @Test func missingSeriesAndGapsAreDifferent() throws {
        for key in [\EnergyHistoryDay.load, \.grid, \.battery, \.soc] {
            var missing = day(86400)
            missing[keyPath: key] = nil
            let rows = [day(172800), missing, day(), day(-86400)]
            let end = start.addingTimeInterval(172800)
            #expect(EnergyHistory.oldestDayMissingFlows(rows, timeZone: "UTC") == "1970-01-02")
            #expect(EnergyHistory.flowRows(rows, timeZone: "UTC", from: start, to: end,
                                           skippingIncomplete: false) == nil)
            let partial = try #require(EnergyHistory.flowRows(rows, timeZone: "UTC", from: start,
                                                              to: end, skippingIncomplete: true))
            #expect(partial.map(\.day) == ["1970-01-01", "1970-01-03"])
            #expect(partial.first?.batterySoc == [nil])
            #expect(partial.first?.gridWh == [-1])
        }
    }

    @Test func missingZoneOnlyMattersForNonemptyRanges() {
        #expect(EnergyHistory.flowRows([day()], timeZone: nil, from: start, to: start,
                                       skippingIncomplete: true) == nil)
        #expect(EnergyHistory.flowRows([], timeZone: nil, from: start, to: start,
                                       skippingIncomplete: false)?.isEmpty == true)
    }

    @Test func hourlyBinsStopAtNowAndRoundOnce() throws {
        let rows = [day(slots: Array(repeating: 0.12, count: 14))]
        let result = EnergyHistory.hourlyActuals(rows, timeZone: "UTC", now: start.addingTimeInterval(3600),
                                                 daysBack: 1)
        #expect(result.map(\.complete) == [true, false])
        #expect(result.map(\.energyWh) == [1.4, 0.1])
    }

    @Test func duplicateAndMisalignedSlotsInvalidateAnHour() {
        let full = day(slots: Array(repeating: 1, count: 12))
        for offset in [0.0, 1.0] {
            let rows = [full, day(offset)]
            let result = EnergyHistory.hourlyActuals(rows, timeZone: "UTC", now: start.addingTimeInterval(3600),
                                                     daysBack: 1)
            #expect(result.first?.complete == false)
            #expect(result.first?.energyWh == (offset == 0 ? 11 : 12))
        }
    }

    @Test func localMidnightUsesTheSiteCalendarAcrossSpringForward() throws {
        let before = try Date("2026-03-08T05:55:00Z", strategy: .iso8601)
        let now = try Date("2026-03-09T05:00:00Z", strategy: .iso8601)
        let row = EnergyHistoryDay(dayStart: before, slots: [99, 2])
        let result = EnergyHistory.hourlyActuals([row], timeZone: "America/Chicago", now: now, daysBack: 1)
        #expect(result.map(\.energyWh) == [2])
    }
}
