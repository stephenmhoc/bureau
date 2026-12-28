#if DEBUG
import BureauClient
import BureauCore
import BureauKit
import Foundation

/// Settings › Agents with the sample library, with `-BureauSampleData YES -BureauSampleAgents <mode>`: `work` as it usually is, or
/// in Settings `off` (no address for agents on the web), `old` (a server that can't make agents), `limited` (this device has only
/// some lists), `waiting` (a key made and not used), `none`.
@MainActor
enum SampleAgents {
    enum Mode: String { case work, off, old, limited, waiting, none }

    static let mode: Mode? = UserDefaults.standard.bool(forKey: "BureauSampleData") ? UserDefaults.standard.string(forKey: "BureauSampleAgents").flatMap(Mode.init) : nil

    static func list(_ real: DeviceListResponse) -> DeviceListResponse? {
        guard let mode else { return nil }
        var list = real
        switch mode {
        case .work: if let i = list.agents.firstIndex(where: { $0.name == "muse" }) { list.agents[i].lastUsed = .now.addingTimeInterval(-7200) }
        case .waiting:
            list.agents.append(AgentInfo(name: "claude-duet", scope: .all, permissions: Array(AgentAccess.help.permissions(journal: false)), paused: false, createdAt: .now,
                                         lastUsed: nil, keys: 1, expiresAt: nil, limits: AgentAccess.limits, today: nil, kind: "claude-duet", remote: true))
        case .off:
            (list.agentAddress, list.agentWeb) = (nil, false)
            list.agents.removeAll { $0.kind == "muse" }
        case .old: list.agentFeatures = nil
        case .none: list.agents = []
        case .limited: break
        }
        return list
    }

    private static var isFilled = false

    /// Whom to-dos can be given to, without a server to ask.
    static func fill(_ library: Library) {
        guard mode != nil, !isFilled else { return }
        isFilled = true
        if let list = list(SampleData.devices) { AgentRoster.shared.learn(list) }
    }
}
#endif
