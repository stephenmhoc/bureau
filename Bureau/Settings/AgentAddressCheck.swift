import Foundation

/// Whether the server's address for agents on the web answers, asked from here with nothing but the address.
enum AgentAddressCheck {
    enum Answer: Equatable { case fine, silent, wrong, offline }

    static func ask(_ address: String) async -> Answer? {
        guard let url = URL(string: address) else { return .wrong }
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: settings)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(from: url)
            return read((response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError { return nil } catch let error as URLError {
            return error.code == .cancelled ? nil : error.code == .notConnectedToInternet ? .offline : .silent
        } catch { return .silent }
    }

    /// It only takes POSTs, and only with a key, so being told so is what it says when all is well.
    static func read(_ status: Int) -> Answer { [401, 405, 429].contains(status) ? .fine : status >= 500 ? .silent : .wrong }

    static func problem(_ answer: Answer?) -> String? {
        switch answer {
        case .silent: "The address below isn’t answering, so an agent can’t get through either. Check that your server is running and that its address for agents is still on."
        case .wrong: "Something answers at the address below, but it isn’t Bureau. Check how it’s set up on your server."
        case .offline: "This device is offline, so Bureau can’t check the address."
        case .fine, nil: nil
        }
    }
}
