import Foundation
import GhostCore
import Observation
import UIKit
import UserNotifications

/// Pairs the app with the iPhone it runs on.
///
/// iOS 27 starts the pairing from Settings: the app advertises itself, the
/// person selects it in Settings › Privacy & Security › Developer Mode, and
/// the iPhone connects to the app. The app cannot start it.
@MainActor
@Observable
final class Pairing {
    enum State: Equatable {
        case idle
        case waiting
        /// Settings asks for this code.
        case code(String)
        case done
    }

    nonisolated static let hostName = "publik ghost"
    nonisolated static let serviceType = "_remotepairing-pairable-host._tcp."

    private(set) var state: State = .idle
    /// The technical reason of the last failed attempt.
    private(set) var note: String? {
        didSet { if let note { PublikReport.coreMessage(note) } }
    }

    private let path: String
    @ObservationIgnored private var service: NetService?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private lazy var keepAlive = KeepAlive()

    init(path: String = GhostModel.defaultPairingPath, state: State = .idle) {
        self.path = path
        self.state = state
    }

    func start() {
        // After `done` the step can come back: then the iPhone must pair again.
        guard state == .idle || state == .done else { return }
        state = .waiting
        run += 1
        let run = run
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        // The person leaves the app to use Settings. The app must stay alive.
        keepAlive.askPermission()
        keepAlive.start()
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor in self?.endBackground() }
        }
        Task {
            let opened = await Self.offMain { Self.take(ghost_pair_open(Self.hostName)) } ?? ""
            guard run == self.run else { return }
            guard let host = Self.parse(opened) else {
                failed(opened, run: run)
                return
            }
            advertise(host)
            watch(run: run)
            let path = path
            let error = await Self.offMain { Self.take(ghost_pair_wait(path)) }
            guard run == self.run else { return }
            if let error {
                failed(error, run: run)
            } else {
                finish()
                state = .done
            }
        }
    }

    func stop() {
        run += 1
        ghost_pair_cancel()
        finish()
        if state != .done { state = .idle }
    }

    private func failed(_ error: String, run: Int) {
        finish()
        note = error
        state = .idle
        Task {
            try? await Task.sleep(for: .seconds(2))
            if run == self.run { start() }
        }
    }

    private func finish() {
        poll?.cancel()
        poll = nil
        service?.stop()
        service = nil
        keepAlive.stop()
        endBackground()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func advertise(_ host: Host) {
        let service = NetService(
            domain: "local.", type: Self.serviceType, name: host.name, port: Int32(host.port))
        service.setTXTRecord(NetService.data(fromTXTRecord: host.records.mapValues { Data($0.utf8) }))
        service.publish()
        self.service = service
    }

    /// Reads the code and the last failure from the core while it waits.
    private func watch(run: Int) {
        poll = Task {
            while !Task.isCancelled, run == self.run {
                let pin = Self.take(ghost_pair_pin())
                if let pin {
                    if state != .code(pin) {
                        state = .code(pin)
                        notify(pin)
                    }
                } else if case .code = state {
                    state = .waiting
                }
                if let reason = Self.take(ghost_pair_note()) { note = reason }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// The person is in Settings when the code arrives, so a notification shows it.
    private func notify(_ pin: String) {
        let content = UNMutableNotificationContent()
        content.title = pin
        content.body = "Type this code in Settings."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "pairing-code", content: content, trigger: nil))
    }

    struct Host: Equatable {
        var port: UInt16
        var name: String
        var records: [String: String]
    }

    /// Reads "ok|port\nname\nkey=value...". Returns nil for a failure.
    nonisolated static func parse(_ text: String) -> Host? {
        guard text.hasPrefix("ok|") else { return nil }
        let lines = text.dropFirst(3).split(separator: "\n").map(String.init)
        guard lines.count >= 2, let port = UInt16(lines[0]), port > 0 else { return nil }
        var records: [String: String] = [:]
        for line in lines.dropFirst(2) {
            let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { records[pair[0]] = pair[1] }
        }
        return Host(port: port, name: lines[1], records: records)
    }

    nonisolated private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { ghost_free_string(pointer) }
        return String(cString: pointer)
    }

    nonisolated private static func offMain(_ call: @escaping @Sendable () -> String?) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: call()) }
        }
    }
}
