import Foundation
import GhostCore

/// A failure from the device connection. `code` selects the text for the user.
struct LinkError: Error, Equatable {
    var code: String
    var detail: String = ""
}

extension PublikReport {
    /// An error text of the core, for a bug report. A number in it can be a coordinate, and the
    /// place of the person is private, so the report gets "#" for each number.
    nonisolated static func coreMessage(_ text: String) {
        message(text.replacingOccurrences(of: "[0-9]+([.,][0-9]+)*", with: "#", options: .regularExpression))
    }
}

/// The connection to the developer services of this iPhone.
protocol DeviceLink: Sendable {
    func connect(pairingPath: String, port: UInt16, imageDirectory: String) async throws
    func set(latitude: Double, longitude: Double) async throws
    func clear() async throws
    func disconnect()
}

/// Calls the Rust core. Each core call blocks, so each call runs off the main thread.
struct CoreLink: DeviceLink {
    func connect(pairingPath: String, port: UInt16, imageDirectory: String) async throws {
        try await run { ghost_connect(pairingPath, Loopback.peer, port, imageDirectory) }
    }

    func set(latitude: Double, longitude: Double) async throws {
        try await run { ghost_set(latitude, longitude) }
    }

    func clear() async throws {
        try await run { ghost_clear() }
    }

    func disconnect() {
        ghost_disconnect()
    }

    private func run(_ call: @escaping @Sendable () -> UnsafeMutablePointer<CChar>?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let pointer = call() else {
                    continuation.resume()
                    return
                }
                let text = String(cString: pointer)
                ghost_free_string(pointer)
                continuation.resume(throwing: CoreLink.parse(text))
            }
        }
    }

    static func parse(_ text: String) -> LinkError {
        let parts = text.split(separator: "|", maxSplits: 1).map(String.init)
        return LinkError(code: parts.first ?? "lost", detail: parts.count > 1 ? parts[1] : "")
    }
}
