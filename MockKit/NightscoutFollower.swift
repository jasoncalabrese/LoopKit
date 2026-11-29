//
//  NightscoutFollower.swift
//  MockKit
//
//  The pump simulator's "Follow Nightscout" mode (custom, ns-analysis docs/loop-assistant.md)
//

import AVFoundation
import CoreBluetooth
import CryptoKit
import Foundation
import os.log
import LoopKit

/// Reads another Loop's insulin from Nightscout treatments, so the pump simulator can follow that
/// Loop: this phone's IOB, chart and forecast then come from the other Loop's doses. Uses the
/// Nightscout site the Nightscout remote CGM was set up with. Read only.
///
/// Recent doses (inside `mutableWindow`) are the simulator's pump events, replaced on every read,
/// since Nightscout rewrites a temp basal's duration once it ends. Settled doses (older) go
/// straight into the app's dose store (the app syncs them with `settledDoses`), because Loop only
/// counts pump events after its last reconciliation and doesn't back-fill older ones.
public enum NightscoutFollower {
    /// Posted by the simulator's "Start Over" button: the app removes this phone's doses and
    /// carbs from the last day, and reloads the followed Loop's
    public static let startOverNotification = Notification.Name("com.loopkit.MockKit.NightscoutFollower.startOver")
    /// Posted by "Sync Now": the app syncs the followed Loop's settled doses and carbs right away
    public static let syncNowNotification = Notification.Name("com.loopkit.MockKit.NightscoutFollower.syncNow")
    /// Doses newer than this are pump events; older ones are settled
    public static let mutableWindow: TimeInterval = .minutes(40)
    /// How far back settled doses are synced
    public static let history: TimeInterval = .hours(24)

    /// The site and secret the Nightscout remote CGM was set up with
    public static func site() -> (url: URL, apiSecret: String?)? {
        guard let credentials = try? KeychainManager().getInternetCredentials(account: "NightscoutCGM") else { return nil }
        return (credentials.url, credentials.password.isEmpty ? nil : credentials.password)
    }

    public enum FollowError: LocalizedError {
        case noSite
        case badResponse

        public var errorDescription: String? {
            switch self {
            case .noSite: return "Set up the Nightscout remote CGM first; the simulator follows the same site."
            case .badResponse: return "Nightscout's treatments couldn't be read."
            }
        }
    }

    /// All treatments since the date (insulin and carbs)
    public static func fetchTreatments(since: Date, completion: @escaping (Result<[[String: Any]], Error>) -> Void) {
        guard let site = site() else {
            completion(.failure(FollowError.noSite))
            return
        }
        var components = URLComponents(url: site.url.appendingPathComponent("api/v1/treatments.json"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "count", value: "3000"),
            URLQueryItem(name: "find[created_at][$gte]", value: ISO8601DateFormatter().string(from: since)),
        ]
        guard let url = components?.url else {
            completion(.failure(FollowError.noSite))
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        if let secret = site.apiSecret {
            request.setValue(Insecure.SHA1.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "api-secret")
        }
        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error {
                completion(.failure(error))
            } else if let data, let treatments = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                completion(.success(treatments))
            } else {
                completion(.failure(FollowError.badResponse))
            }
        }.resume()
    }

    /// Pump events for the recent treatments (inside the mutable window), all mutable
    public static func recentPumpEvents(from treatments: [[String: Any]], now: Date) -> [NewPumpEvent] {
        let windowStart = now.addingTimeInterval(-mutableWindow)
        return treatments.compactMap { treatment -> NewPumpEvent? in
            guard let start = startDate(of: treatment), start > windowStart, start <= now,
                  let dose = dose(from: treatment, start: start, isMutable: true)
            else {
                return nil
            }
            // NewPumpEvent makes the raw data's hex the dose's sync identifier, which matches
            // syncIdentifier(of:start:) for the same treatment once it settles
            return NewPumpEvent(date: start, dose: dose, raw: Data(treatmentID(treatment, start: start).utf8), title: "Nightscout \(treatment["eventType"] as? String ?? "") \(dose.programmedUnits)")
        }.sorted { $0.date < $1.date }
    }

    /// Doses for the settled treatments (older than the mutable window, within the history), for
    /// the app to sync into its dose store
    public static func settledDoses(from treatments: [[String: Any]], now: Date) -> [DoseEntry] {
        let windowStart = now.addingTimeInterval(-mutableWindow)
        let historyStart = now.addingTimeInterval(-history)
        return treatments.compactMap { treatment -> DoseEntry? in
            guard let start = startDate(of: treatment), start <= windowStart, start > historyStart,
                  let dose = dose(from: treatment, start: start, isMutable: false, syncIdentifier: syncIdentifier(of: treatment, start: start))
            else {
                return nil
            }
            return dose
        }.sorted { $0.startDate < $1.startDate }
    }

    /// The sync identifier the treatment's dose has, as a pump event or settled
    public static func syncIdentifier(of treatment: [String: Any], start: Date) -> String {
        Data(treatmentID(treatment, start: start).utf8).map { String(format: "%02hhx", $0) }.joined()
    }

    static func treatmentID(_ treatment: [String: Any], start: Date) -> String {
        treatment["syncIdentifier"] as? String ?? treatment["_id"] as? String ?? "\(treatment["eventType"] ?? "")|\(start.timeIntervalSince1970)"
    }

    static func startDate(of treatment: [String: Any]) -> Date? {
        (treatment["timestamp"] as? String ?? treatment["created_at"] as? String).flatMap(date(from:))
    }

    static func dose(from treatment: [String: Any], start: Date, isMutable: Bool, syncIdentifier: String? = nil) -> DoseEntry? {
        let eventType = treatment["eventType"] as? String ?? ""
        let durationMinutes = treatment["duration"] as? Double ?? 0
        let insulinType = (treatment["insulinType"] as? String).flatMap(insulinType(named:))
        let automatic = treatment["automatic"] as? Bool

        if eventType == "Temp Basal" {
            guard let rate = treatment["rate"] as? Double ?? treatment["absolute"] as? Double else { return nil }
            return DoseEntry(type: .tempBasal, startDate: start, endDate: start.addingTimeInterval(.minutes(durationMinutes)),
                             value: rate, unit: .unitsPerHour, syncIdentifier: syncIdentifier, insulinType: insulinType, automatic: automatic, isMutable: isMutable)
        }
        if let units = treatment["insulin"] as? Double, units > 0 {
            return DoseEntry(type: .bolus, startDate: start, endDate: start.addingTimeInterval(.minutes(max(durationMinutes, 0))),
                             value: treatment["programmed"] as? Double ?? units, unit: .units, deliveredUnits: units,
                             syncIdentifier: syncIdentifier, insulinType: insulinType, automatic: automatic, isMutable: isMutable)
        }
        return nil
    }

    static func insulinType(named name: String) -> InsulinType? {
        InsulinType.allCases.first { $0.title.caseInsensitiveCompare(name) == .orderedSame || String(describing: $0).caseInsensitiveCompare(name) == .orderedSame }
    }

    public static func date(from string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}

/// Keeps the app running in the background while following (custom): a silent, looping sound,
/// mixed with other audio, so iOS doesn't suspend the app and the followed Loop's data keeps
/// coming in. Costs battery, so it has its own switch.
public final class FollowKeepAlive {
    public static let shared = FollowKeepAlive()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var observer: NSObjectProtocol?
    private let log = Logger(subsystem: "com.loopkit.MockKit", category: "FollowKeepAlive")
    public private(set) var isRunning = false

    private init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    public func setRunning(_ run: Bool) {
        DispatchQueue.main.async {
            run ? self.start() : self.stop()
        }
    }

    private func start() {
        guard !isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            // One second of silence, looped
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) else { return }
            silence.frameLength = silence.frameCapacity
            if let channel = silence.floatChannelData?[0] {
                channel.update(repeating: 0, count: Int(silence.frameLength))
            }
            player.scheduleBuffer(silence, at: nil, options: .loops)
            player.play()
            isRunning = true
            log.notice("Keep-alive started")
            // A call or Siri stops the audio; start again when it's over
            observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self.isRunning = false
                self.player.stop()
                self.start()
            }
        } catch {
            log.error("Keep-alive couldn't start: \(String(describing: error), privacy: .public)")
        }
    }

    private func stop() {
        guard isRunning else { return }
        player.stop()
        engine.stop()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isRunning = false
        log.notice("Keep-alive stopped")
    }
}

/// Wakes the app while following when this phone's Dexcom app connects to its sensor, about
/// every 5 minutes (custom; Jason's idea, lighter than FollowKeepAlive). Passive only: it never
/// scans or connects, so it can't take a connection from anyone else's sensor nearby, Andrew's
/// included. It only hears connections made on this phone. Readings still come from Nightscout.
public final class SensorWakeUp: NSObject, CBCentralManagerDelegate {
    public static let shared = SensorWakeUp()

    /// Dexcom G7's advertisement and CGM services (as G7SensorKit)
    private static let services = [CBUUID(string: "FEBC"), CBUUID(string: "F8083532-849E-531C-C594-30F1F86A4EA5")]
    /// A sensor exchange can be several events; one wake per this long
    private static let minimumInterval: TimeInterval = .minutes(2)

    private let queue = DispatchQueue(label: "com.loopkit.MockKit.SensorWakeUp")
    private var central: CBCentralManager?
    private var onWake: (() -> Void)?
    private var lastWake = Date.distantPast
    private let log = Logger(subsystem: "com.loopkit.MockKit", category: "SensorWakeUp")

    public func setRunning(_ run: Bool, onWake: @escaping () -> Void) {
        queue.async {
            if run {
                self.onWake = onWake
                if self.central == nil {
                    self.central = CBCentralManager(delegate: self, queue: self.queue)
                } else if self.central?.state == .poweredOn {
                    self.listen()
                }
            } else if self.central != nil {
                self.onWake = nil
                self.central = nil
                self.log.notice("Sensor wake-up stopped")
            }
        }
    }

    private func listen() {
        central?.registerForConnectionEvents(options: [.serviceUUIDs: Self.services])
        log.notice("Listening for this phone's Dexcom sensor connections")
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn, onWake != nil {
            listen()
        }
    }

    public func centralManager(_ central: CBCentralManager, connectionEventDidOccur event: CBConnectionEvent, for peripheral: CBPeripheral) {
        guard event == .peerConnected, let onWake else { return }
        let now = Date()
        guard now.timeIntervalSince(lastWake) >= Self.minimumInterval else { return }
        lastWake = now
        log.notice("Sensor \(peripheral.identifier.uuidString, privacy: .public) connected: waking")
        DispatchQueue.main.async(execute: onWake)
    }
}
