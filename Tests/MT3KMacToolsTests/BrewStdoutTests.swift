import Foundation
import Testing
@testable import MT3KMacTools

@Suite("Homebrew · stdout sin alterar")
struct BrewRawStdoutTests {
    @Test func fragmentedJSON() async throws {
        let command = #"""
        printf '{"formulae":[{"name":"spe'
        sleep 0.2
        printf 'edtest"}],"casks":[{"name":"caf\303'
        sleep 0.2
        printf '\251"}]}'
        """#
        let data = await BrewOutdated.runStdout(executable: "/bin/sh", args: ["-c", command])
        let json = try #require(data)
        #expect(json == Data(#"{"formulae":[{"name":"speedtest"}],"casks":[{"name":"café"}]}"#.utf8))
        #expect(BrewOutdated.count(fromJSON: json) == 2)
    }

    @Test func largePayloadAndStderr() async throws {
        let command = #"""
        printf '{"formulae":[{"name":"'
        printf '%0200000d' 1
        printf '%0200000d' 2 >&2
        printf '"}],"casks":[]}'
        """#
        let data = await BrewOutdated.runStdout(executable: "/bin/sh", args: ["-c", command])
        let json = try #require(data)
        let entries = try #require(BrewOutdated.entries(fromJSON: json))
        #expect(entries.count == 1)
        #expect(entries.first?.token.count == 200000)
        #expect(entries.first?.token.last == "1")
    }
}
