import Foundation
import IOKit
import Synchronization

/// The HX Effects plugged into this Mac. Sessions run one at a time, each on its own connection, with a pause between
/// them: connecting again too soon jams the unit's USB.
public final class HXUnit: Sendable {
    public static let shared = HXUnit()
    static let gap = Duration.milliseconds(1500)

    private let queue = DispatchQueue(label: "hx.unit")
    private let lastEnd = Mutex<ContinuousClock.Instant?>(nil)
    private let connect: @Sendable () throws -> USBLink

    private let identify: @Sendable () throws -> String

    init(connect: @escaping @Sendable () throws -> USBLink, identify: @escaping @Sendable () throws -> String = { "made up" }) { self.connect = connect; self.identify = identify }
    convenience init() { self.init(connect: { try USBDevice() }, identify: { try USBDevice.serial() }) }

    /// The unit's serial number. Throws what's in the way when it can't be used right now.
    public func check() throws -> String { try identify() }

    /// Runs `work` with an open session. Cancelling the task stops it at the next request, and the session still closes
    /// properly.
    public func session<T: Sendable>(_ work: @escaping @Sendable (UnitSession) throws -> T) async throws -> T {
        let cancelled = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                queue.async { done.resume(with: Result { try self.run(work, cancelled) }) }
            }
        } onCancel: { cancelled.set() }
    }

    private func run<T>(_ work: (UnitSession) throws -> T, _ cancelled: Flag) throws -> T {
        for attempt in 1... {
            if let wait = lastEnd.withLock({ $0 }).map({ $0 + Self.gap - .now }), wait > .zero {
                Thread.sleep(forTimeInterval: wait / .seconds(1))
            }
            if cancelled.isSet { throw USBError.cancelled }
            let link = try connect()
            defer { link.close(); lastEnd.withLock { $0 = .now } }
            do {
                let s = try UnitSession(link) { cancelled.isSet }
                defer { s.close() }
                return try work(s)
            } catch is UnitSession.LeftoverAnswer {
                if attempt == 3 { throw USBError.unexpected("The unit's answers got mixed up three times. Unplug its USB, plug it in again, and click Read Unit.") }
            }
        }
        fatalError()
    }

    private final class Flag: Sendable {
        private let value = Atomic(false)
        var isSet: Bool { value.load(ordering: .relaxed) }
        func set() { value.store(true, ordering: .relaxed) }
    }
}
