#if DEBUG
import BureauCore
import BureauEngine
import BureauKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Images for the sample notes, for `-BureauSampleImages YES`.
enum SamplePictures {
    /// A landscape at dusk, drawn here, so there's a photo without anybody's being in the repository.
    static func picture(width: Int = 2400, height: Int = 1600) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let sky = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.98, green: 0.72, blue: 0.45, alpha: 1), CGColor(srgbRed: 0.33, green: 0.38, blue: 0.62, alpha: 1)] as CFArray, locations: [0, 1])
        else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: h * 0.3), end: CGPoint(x: 0, y: h), options: [.drawsBeforeStartLocation])
        c.setFillColor(CGColor(srgbRed: 1, green: 0.93, blue: 0.78, alpha: 1))
        c.fillEllipse(in: CGRect(x: w * 0.62, y: h * 0.4, width: h * 0.16, height: h * 0.16))
        for (i, tone) in [(0.44, 0.38, 0.55), (0.29, 0.28, 0.45), (0.16, 0.17, 0.3)].enumerated() {
            c.setFillColor(CGColor(srgbRed: tone.0, green: tone.1, blue: tone.2, alpha: 1))
            c.move(to: .zero)
            for x in stride(from: 0.0, through: 1.0, by: 0.01) {
                let y = 0.44 - Double(i) * 0.12 + 0.05 * sin(x * (7 + Double(i) * 3) + Double(i) * 2) + 0.02 * sin(x * 23 + Double(i))
                c.addLine(to: CGPoint(x: w * x, y: h * y))
            }
            c.addLine(to: CGPoint(x: w, y: 0))
            c.closePath()
            c.fillPath()
        }
        let out = NSMutableData()
        guard let image = c.makeImage(), let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, nil)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }

    static func add(to editor: NoteEditor, _ library: Library) {
        let note = editor.id
        Task {
            // Given to the editor as it goes on screen.
            while editor.files == nil { try? await Task.sleep(for: .milliseconds(20)) }
            guard let files = editor.files else { return }
            guard let wide = picture(), let tall = picture(width: 900, height: 2000), let photo = try? await files.addImage(wide, to: note, alt: "Hills at dusk"),
                  let other = try? await files.addImage(tall, to: note), let file = try? await files.addFile(Data("Costs, by month\n".utf8), name: "Costs.txt", mime: "text/plain", to: note),
                  let session = library.noteSession(note) else { return }
            session.edit(text: photo.markdown + "\n\nThe view from the venue. The costs are in " + file.markdown + ", which Sam sent.\n\n" + other.markdown + "\n\n" + session.text)
            session.save()
        }
    }
}

/// The sample's revisions, or what stops a real server's from showing.
struct SampleRevisionTrouble: RevisionSource {
    let state: String
    let real: SampleRevisions

    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse {
        switch state {
        case "offline": throw URLError(.notConnectedToInternet)
        case "old": throw SealedClient.Failure.server(status: 404, error: "not found")
        case "loading": try await Task.sleep(for: .seconds(600))
        case "empty": return RevisionsResponse(revisions: [], next: nil)
        default: break
        }
        if state == "many" { return try Self.many(request.note).revisions(request, as: .device(name: "sample", scope: .all)) }
        return try await real.revisions(request)
    }

    func revision(_ request: RevisionRequest) async throws -> RevisionResponse {
        if state == "many" { return try Self.many(request.note).revision(request, as: .device(name: "sample", scope: .all)) }
        return try await real.revision(request)
    }

    /// Four edits of mine, then three by an agent.
    private static func many(_ note: UUID) throws -> ServerStore {
        let server = try ServerStore(), policy = AgentPolicy(name: "Claude Code", permissions: Set(Permission.allCases), scope: .all)
        var text = "Costs\n\n| Item | Cost |\n|---|---|\n| Venue | 900 |\n"
        for i in 0..<8 {
            let isAgent = i > 4, actor = isAgent ? Actor.agent(agent: "Claude Code", session: "many") : .user(device: "macbook")
            let before = i > 1 ? text : ""
            if i > 1 { text = i == 6 ? text.replacingOccurrences(of: "900", with: "1,150") : text + "Line \(i), which says a little more about what it all costs.\n" }
            let at = Date(timeIntervalSinceNow: Double(i - 8) * 5_000 - (isAgent ? 0 : 86_400)), clock = HLC(millis: UInt64(at.timeIntervalSince1970 * 1000), counter: 0, node: actor.description)
            _ = try server.push([Op(actor: actor, record: RecordRef(.note, note), kind: i == 0 ? .create(["title": "Costs", "kind": "note"]) : .noteEdit(baseRevision: Int64(i - 1), body: text, baseBody: before), clock: clock)],
                                as: isAgent ? .agent(policy, session: "many") : .device(name: "macbook", scope: .all), now: at)
        }
        return server
    }
}
#endif
