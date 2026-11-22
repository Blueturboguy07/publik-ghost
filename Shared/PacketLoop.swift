import Foundation

/// The local tunnel makes the iPhone look like a remote peer to itself.
/// The app connects to `peer`. The tunnel swaps the two addresses of each
/// packet and gives it back to the system, so the packet arrives at `device`
/// from `peer`. The swap keeps the IP and TCP checksums correct.
enum PacketLoop {
    static let device = "10.7.0.0"
    static let peer = "10.7.0.1"

    /// Returns the packet with source and destination swapped.
    /// Returns nil for a packet that is not IPv4 between `device` and `peer`.
    static func reflect(_ packet: Data) -> Data? {
        guard packet.count >= 20 else { return nil }
        var bytes = [UInt8](packet)
        guard bytes[0] >> 4 == 4 else { return nil }
        let source = Array(bytes[12..<16])
        let destination = Array(bytes[16..<20])
        guard source == address(device), destination == address(peer) else { return nil }
        bytes.replaceSubrange(12..<16, with: destination)
        bytes.replaceSubrange(16..<20, with: source)
        return Data(bytes)
    }

    static func address(_ text: String) -> [UInt8] {
        text.split(separator: ".").compactMap { UInt8($0) }
    }
}
