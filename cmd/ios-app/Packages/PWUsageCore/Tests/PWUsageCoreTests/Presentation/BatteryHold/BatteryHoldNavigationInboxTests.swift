import Foundation
@testable import PWUsagePresentation
import Testing

@MainActor
struct BatteryHoldNavigationInboxTests {
    @Test("Intent mailbox retains a cold-launch request and consumes each tap once")
    func coldLaunchMailbox() throws {
        let inbox = BatteryHoldNavigationInbox()
        let url = try #require(URL(string: "sample://battery-hold?site=site-2"))
        inbox.send(url)
        #expect(inbox.take() == url)
        #expect(inbox.take() == nil)
        inbox.send(url)
        #expect(inbox.take() == url)
    }

    @Test func lastTapWinsBeforeLaunch() throws {
        let inbox = BatteryHoldNavigationInbox()
        let first = try #require(URL(string: "sample://battery-hold?site=one"))
        let second = try #require(URL(string: "sample://battery-hold?site=two"))
        inbox.send(first)
        inbox.send(second)
        #expect(inbox.take() == second)
        #expect(inbox.take() == nil)
    }
}
