import Foundation
import Testing
@testable import ProtectionCore

private final class Box<T>: @unchecked Sendable { var v: T; init(_ v: T) { self.v = v } }

@Suite struct GovernorTests {
    @Test func waitsUntilFirstReading() {
        #expect(Governor(settings: .balanced, read: { Reading(chipC: 40) }).decision.isHalted)
    }
    @Test func staleReadingMeansSlowest() {
        let t = Box(0.0)
        let g = Governor(settings: .balanced, read: { Reading(chipC: 40) }, clock: { t.v })
        g.sample(); #expect(g.decision.duty == 1)
        t.v = 6; #expect(g.decision.duty == 0.2)
        t.v = 16; #expect(g.decision.reasons == [.sensorLost])
        g.sample(); #expect(!g.decision.isHalted)
    }
    @Test func staleHaltStaysHalted() {
        let t = Box(0.0)
        let g = Governor(settings: .balanced, read: { Reading(chipC: 99) }, clock: { t.v })
        g.sample(); t.v = 100; #expect(g.decision.isHalted)
    }
    @Test func haltedPacerStopsWhenCancelled() {
        let g = Governor(settings: .balanced, read: { Reading(chipC: 99) }); g.sample()
        let calls = Box(0)
        GovernorPacer(g).rest(afterWork: 0.01) { calls.v += 1; return calls.v > 2 }
        #expect(calls.v == 3)
    }
}
