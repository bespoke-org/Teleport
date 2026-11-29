import Foundation

/// Holds the privileged leak guard across the whole span in which a TUN session is
/// meant to be carrying traffic — including the parts where no session exists.
///
/// A routed session is torn down and rebuilt whenever the uplink changes, and it
/// is torn down and *not* rebuilt for as long as the uplink stays away. Both are
/// windows in which the machine routes directly, and applications use them: a
/// browser reissues its open requests the moment an address is published, and the
/// far side records the address it arrived from. The guard spans them because it
/// is armed before the session that follows and released only when the user says
/// so.
///
/// One owner of the stage and one renewal loop: the guard the helper holds always
/// matches the last stage set here, and the helper releases it if this loop stops.
actor LeakGuardService {
    /// Comfortably inside the helper's lease, so an ordinary hiccup — a busy
    /// machine, one dropped XPC call — never expires a guard that is still wanted.
    static let renewalInterval: TimeInterval = 45
    static let leaseSeconds: TimeInterval = 180

    private let client: PrivilegedHelperClient
    private let log: TeleportLog
    private var stage: LeakGuardRuleset.Stage?
    private var protectedHosts: [String] = []
    /// Servers opened for the duration of a health check. Held apart from
    /// `protectedHosts` so that re-arming a stage never inherits them and a probe
    /// that ends always takes its own path back down with it.
    private var probeExemptions = ProbeHostExemptions()
    private var isEnabled: Bool
    private var renewalTask: Task<Void, Never>?
    /// Last confirmed helper state, independent of the user's setting or wanted stage.
    private var isGuardHeld = false
    /// The helper may install the rules even if its reply is lost.
    private var needsRelease = false
    private var helperUpdate: Task<Void, Error>?
    private var holdingContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    nonisolated static let subsystem = "leakguard"

    init(client: PrivilegedHelperClient = PrivilegedHelperClient(), isEnabled: Bool = true, log: TeleportLog = .shared) {
        self.client = client
        self.isEnabled = isEnabled
        self.log = log
    }

    /// Records the preference immediately. holdingUpdates() reports the change
    /// when the helper confirms it.
    func setEnabled(_ isEnabled: Bool) {
        guard self.isEnabled != isEnabled else { return }
        self.isEnabled = isEnabled
        if isEnabled {
            // The stage survived being turned off, so turning it back on protects
            // the session already running rather than only the next one.
            if let stage { updateHelper(for: stage) }
        } else {
            updateHelper(for: nil, forceRelease: true)
        }
    }

    /// The tunnel that existed has just been torn down, or is about to be. The
    /// proxy servers stay allowed: a standby exists between two sessions to the
    /// same servers, and blocking them would leave nothing able to rebuild one.
    ///
    /// Failure is logged rather than thrown — this runs on teardown paths with no
    /// operation to fail, and the connect that follows fails closed on its own.
    func armStandby() async {
        stage = .standby
        guard isEnabled else { return }
        do {
            try await updateHelper(for: .standby).value
        } catch {
            log.error(Self.subsystem, "could not arm the leak guard: \(LogFormat.error(error))")
        }
    }

    /// A session is about to own `tunnelInterface`. Throws so the connect that asked
    /// for it fails: a guard that silently did not engage is worse than none, because
    /// the user believes the window is closed.
    func armForSession(tunnelInterface: String, protectedHosts: [String]) async throws {
        self.protectedHosts = protectedHosts
        stage = .session(tunnelInterface: tunnelInterface)
        guard isEnabled else { return }
        try await updateHelper(for: stage).value
    }

    /// Whether the uplink is filtered right now, which is what makes a health probe
    /// need a path opened before it can ask anything.
    var isHoldingUplink: Bool {
        isEnabled && stage != nil
    }

    func holdingUpdates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            holdingContinuations[id] = continuation
            continuation.yield(isGuardHeld)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeHoldingContinuation(id) }
            }
        }
    }

    private func removeHoldingContinuation(_ id: UUID) {
        holdingContinuations.removeValue(forKey: id)
    }

    private func updateHolding(_ held: Bool) {
        guard isGuardHeld != held else { return }
        isGuardHeld = held
        for continuation in holdingContinuations.values { continuation.yield(held) }
    }

    /// Opens the addresses of a server a health check is about to question, and
    /// closes them again when it is done.
    ///
    /// Failure is logged rather than thrown: a check is diagnostics, and must not
    /// fail the app over a path it could not open. A path that could not be closed
    /// is bounded by the helper's lease, which the renewal loop re-establishes from
    /// the set held here.
    func retainProbeHosts(_ addresses: [String]) async -> Bool {
        guard probeExemptions.canRetain(addresses, protectedHosts: protectedHosts) else { return false }
        guard probeExemptions.retain(addresses) else { return true }
        guard isEnabled, let stage else { return true }
        do {
            try await updateHelper(for: stage).value
            return true
        } catch {
            _ = probeExemptions.release(addresses)
            log.warn(Self.subsystem, "could not open a path for a health check: \(LogFormat.error(error))")
            return false
        }
    }

    func releaseProbeHosts(_ addresses: [String]) async {
        guard probeExemptions.release(addresses) else { return }
        await reengageForProbeHosts()
    }

    private func reengageForProbeHosts() async {
        guard isEnabled, let stage else { return }
        do {
            try await updateHelper(for: stage).value
        } catch {
            log.warn(Self.subsystem, "could not open a path for a health check: \(LogFormat.error(error))")
        }
    }

    /// The guard is no longer wanted at all: no stage is left to come back to.
    func disarm() async {
        stage = nil
        _ = await updateHelper(for: nil).result
    }

    /// A settings change or teardown can arrive while the helper is replying.
    /// Apply each ruleset and record its result before sending the next command.
    @discardableResult
    private func updateHelper(for stage: LeakGuardRuleset.Stage?, forceRelease: Bool = false) -> Task<Void, Error> {
        let hosts = probeExemptions.hostsForGuard(protectedHosts: protectedHosts)
        let previous = helperUpdate
        let update = Task {
            _ = await previous?.result
            if let stage {
                let tunnel: String?
                switch stage {
                case .standby: tunnel = nil
                case let .session(name): tunnel = name
                }
                needsRelease = true
                try await client.engageLeakGuard(tunnelInterfaceName: tunnel, protectedHosts: hosts, leaseSeconds: Self.leaseSeconds)
                updateHolding(true)
                startRenewing()
            } else if needsRelease || forceRelease {
                renewalTask?.cancel()
                renewalTask = nil
                do {
                    try await client.releaseLeakGuard()
                    needsRelease = false
                    updateHolding(false)
                } catch {
                    log.warn(Self.subsystem, "could not release the leak guard: \(LogFormat.error(error))")
                }
            }
        }
        helperUpdate = update
        return update
    }

    private func startRenewing() {
        guard renewalTask == nil else { return }
        renewalTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.renewalInterval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.renew()
            }
        }
    }

    private func renew() async {
        guard isEnabled, let stage else { return }
        do {
            try await updateHelper(for: stage).value
        } catch {
            log.warn(Self.subsystem, "could not renew the leak guard: \(LogFormat.error(error))")
        }
    }
}
