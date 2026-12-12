@testable import SignalLightCLICore
import Testing

@Suite("BLE discovery failures")
struct BLEDiscoveryTests {
    @Test
    func `Discovery errors trigger a reconnectable failure`() {
        #expect(
            BLEDiscoveryFailure.reason(
                error: "connection lost",
                foundRequiredResource: false,
                resourceName: "signal light service",
            ) == "connection lost",
        )
    }

    @Test
    func `Missing required resources are failures`() {
        #expect(
            BLEDiscoveryFailure.reason(
                error: nil,
                foundRequiredResource: false,
                resourceName: "控制特征",
            ) == "未找到控制特征",
        )
    }

    @Test
    func `Successful discovery continues without a failure reason`() {
        #expect(
            BLEDiscoveryFailure.reason(
                error: nil,
                foundRequiredResource: true,
                resourceName: "控制特征",
            ) == nil,
        )
    }
}
