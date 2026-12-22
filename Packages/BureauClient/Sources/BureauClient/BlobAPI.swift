import BureauCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sending and fetching attachments' encrypted bytes. The ticket travels sealed; the bytes are ciphertext already.
extension SealedClient {
    /// Sends an attachment's ciphertext. The server must have the attachment's record first. Does nothing when the
    /// server already has the bytes.
    public func upload(_ ciphertext: Data, for attachment: UUID) async throws {
        let answer: BlobTicketResponse = try await call(Wire.Route.uploadTicket, BlobTicketRequest(attachment: attachment), timeout: 20)
        guard let ticket = answer.ticket else { return }
        var request = blobRequest(ticket)
        request.httpMethod = "PUT"
        request.setValue(Wire.Outer.blobType, forHTTPHeaderField: "Content-Type")
        request.httpBody = ciphertext
        _ = try await blob(request, expecting: 201)
    }

    /// Whether the server has an attachment's bytes. Asks to fetch them, and doesn't: asking to send them would take the
    /// ticket of the device that really is sending them.
    public func isStored(_ attachment: UUID) async throws -> Bool {
        do {
            let _: BlobTicketResponse = try await call(Wire.Route.downloadTicket, BlobTicketRequest(attachment: attachment), timeout: 20)
            return true
        } catch Failure.server(404, BlobTicketRequest.notUploaded) { return false }
    }

    /// Fetches an attachment's ciphertext, checked against its id. Until the device that added it has sent it, throws
    /// `Failure.server(404, BlobTicketRequest.notUploaded)`.
    public func download(attachment: UUID) async throws -> Data {
        let answer: BlobTicketResponse = try await call(Wire.Route.downloadTicket, BlobTicketRequest(attachment: attachment), timeout: 20)
        guard let ticket = answer.ticket else { throw Failure.badResponse }
        let data = try await blob(blobRequest(ticket), expecting: 200)
        guard Blob.id(of: data) == answer.blob else { throw Failure.badResponse }
        return data
    }

    private func blobRequest(_ ticket: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: String(Wire.Outer.blob.dropFirst())), cachePolicy: .reloadIgnoringLocalCacheData)
        // Between packets, not for the whole transfer.
        request.timeoutInterval = 60
        request.setValue(ticket, forHTTPHeaderField: Wire.Outer.ticketHeader)
        return request
    }

    private func blob(_ request: URLRequest, expecting status: Int) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.badResponse }
        if http.statusCode == 429 { throw Failure.rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }) }
        guard http.statusCode == status else { throw Failure.transport(status: http.statusCode) }
        return data
    }
}
