import Foundation
import Testing
@testable import MT3KMacTools

struct BrewDisplayDetailTests {
    @Test func expiryIsNotAFailedCheck() throws {
        let checked = Date(timeIntervalSince1970: 0)
        let now = checked.addingTimeInterval(901)
        let value = BrewUpdatesDisplay.make(count: 1, checkedAt: checked, lastCheckFailed: false, now: now)
        #expect(value.detail(lastCheckFailed: false).contains("Último dato conocido"))
        #expect(!value.detail(lastCheckFailed: false).contains("falló"))
        #expect(value.detail(lastCheckFailed: true).contains("falló"))
        let subtitle = try #require(value.menuSubtitle)
        #expect(BrewUpdatesDisplay.current(count: 0).menuSubtitle == nil)
        #expect(BrewUpdatesDisplay.failed.menuSubtitle?.contains("Sin verificar") == true)
        #expect(BrewUpdatesDisplay.make(count: 0, checkedAt: checked, lastCheckFailed: false,
                                        now: checked.addingTimeInterval(900)).menuSubtitle != nil)
        #expect(subtitle.contains("Último dato conocido"))
        #expect(subtitle.contains("15 min"))
    }
}
