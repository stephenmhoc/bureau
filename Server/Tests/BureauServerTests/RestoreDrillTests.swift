import BureauClient
import BureauCore
import Foundation
import Testing

/// Opt-in, run by `scripts/restore-drill.sh`: pulls everything from a server started on a restored backup and checks
/// that it holds as many records of each type as the backup's manifest says.
///
///     BUREAU_DRILL_URL=http://localhost:2381 \
///     BUREAU_DRILL_KEY_CONFIG=<base64 of /key-config> \
///     BUREAU_DRILL_TOKEN=<a token for the device `drill`> \
///     BUREAU_DRILL_EXPECTED='{"todo":3,"note":1}' \
///     swift test --filter RestoreDrill
///
/// Prints only counts: never record contents or the token.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_DRILL_URL"] != nil))
struct RestoreDrill {
    let env = ProcessInfo.processInfo.environment

    @Test func everyRecordComesBack() async throws {
        let url = try #require(env["BUREAU_DRILL_URL"].flatMap(URL.init(string:)))
        let keyConfig = try Envelope.KeyConfig(encoded: try #require(env["BUREAU_DRILL_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) }))
        let client = SealedClient(baseURL: url, keyConfig: keyConfig, token: try #require(env["BUREAU_DRILL_TOKEN"]))
        let expected = try JSONDecoder().decode([String: Int].self, from: Data(try #require(env["BUREAU_DRILL_EXPECTED"]).utf8))

        // Every page from zero, as a new device would; tombstones count, as they do in the manifest.
        var seen = Set<RecordRef>(), cursor: Int64 = 0, pages = 0
        while true {
            let page = try await client.pull(PullRequest(since: cursor, limit: 1000))
            seen.formUnion(page.records.map(\.ref))
            seen.formUnion(page.hidden)
            cursor = page.cursor
            pages += 1
            if !page.more { break }
        }
        var actual = [String: Int]()
        for ref in seen { actual[ref.type.rawValue, default: 0] += 1 }

        var mismatches = [String]()
        for type in Set(expected.keys).union(actual.keys).sorted() {
            let want = expected[type] ?? 0, got = actual[type] ?? 0
            print("drill: \(type) expected \(want), pulled \(got)")
            // Minting the drill's own token may add its device record after the backup was taken.
            let ok = got == want || (type == RecordType.device.rawValue && got == want + 1)
            if !ok { mismatches.append("\(type): expected \(want), pulled \(got)") }
        }
        print("drill: \(seen.count) records in \(pages) pages, cursor \(cursor)")
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "; "))")
    }
}
