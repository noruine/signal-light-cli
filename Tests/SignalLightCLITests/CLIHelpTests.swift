@testable import SignalLightCLICore
import Testing

@Suite("CLI help")
struct CLIHelpTests {
    @Test
    func `Help uses the --help flag and shows only working output options`() {
        let help = SignalLightCLIEntry.localizedHelp(arguments: ["service", "start", "--help"])
        #expect(help?.contains("说明：") == true)
        #expect(help?.contains("--color") == true)
        #expect(help?.contains("--quiet") == true)
        #expect(help?.contains("隐藏过程提示，保留最终结果。") == true)
        #expect(help?.contains("--verbose") != true)
    }

    @Test
    func `The legacy help syntax points users to --help`() {
        let error = SignalLightCLIEntry.legacyHelpSyntaxError(arguments: ["help", "service", "start"])
        #expect(error?.message == "帮助请使用 --help 查看。")
        #expect(SignalLightCLIEntry.legacyHelpSyntaxError(arguments: ["status"])?.message == nil)
        #expect(SignalLightCLIEntry.localizedHelp(arguments: ["help", "service", "start"]) == nil)
    }
}
