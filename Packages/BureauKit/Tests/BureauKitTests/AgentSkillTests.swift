import Foundation
import Testing
@testable import BureauKit

@Suite struct AgentSkillTests {
    @Test func everySkillIsWellFormed() {
        #expect(AgentSkill.all.first?.id == "bureau")
        #expect(Set(AgentSkill.all.map(\.id)).count == AgentSkill.all.count)
        for s in AgentSkill.all {
            #expect(s.text.hasPrefix("---\nname: \(s.id)\ndescription: "), "\(s.id)")
            #expect(s.id.range(of: "^[a-z0-9-]{1,64}$", options: .regularExpression) != nil)
        }
    }

    #if os(macOS)
    @Test func theArchiveOpensElsewhere() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), skill = AgentSkill.all[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = folder.appending(path: "skill.zip")
        try skill.archive.write(to: zip)
        let unzip = Process()
        (unzip.executableURL, unzip.arguments) = (URL(filePath: "/usr/bin/unzip"), ["-q", zip.path, "-d", folder.path])
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        #expect(try String(contentsOf: folder.appending(path: "bureau/SKILL.md"), encoding: .utf8) == skill.text)
    }
    #endif
}
