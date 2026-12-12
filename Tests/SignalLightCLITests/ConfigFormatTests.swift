@testable import SignalLightCLICore
import Testing

@Suite("Effect interval validation")
struct ConfigFormatTests {
    @Test
    func `Solid effects allow zero interval`() {
        #expect(ConfigFormat.intervalValidationError(0, for: .solid) == nil)
    }

    @Test
    func `Animated effects require a positive interval`() {
        #expect(ConfigFormat.intervalValidationError(0, for: .blink)?.message.contains("大于 0") == true)
    }

    @Test
    func `All effects reject negative intervals`() {
        #expect(ConfigFormat.intervalValidationError(-1, for: .solid)?.message == "间隔不能是负数。")
    }
}
