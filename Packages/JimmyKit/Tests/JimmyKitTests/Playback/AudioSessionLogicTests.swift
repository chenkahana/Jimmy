import Foundation
import Testing
@testable import JimmyKit

struct AudioSessionLogicTests {
    @Test func oldDeviceUnavailableRouteChangePauses() {
        #expect(AudioSessionLogic.action(for: .oldDeviceUnavailable) == .pause)
    }

    @Test func otherRouteChangesDoNothing() {
        #expect(AudioSessionLogic.action(for: .other) == .none)
    }
}
