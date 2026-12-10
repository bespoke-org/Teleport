import Foundation

/// Translates system observations into executor inputs. It owns no connection
/// operations and never calls the presentation layer.
actor SessionLifecycleCoordinator {
    private let runtime: ConnectionIntentRuntime
    private let systemObserverFactory: any SystemObserverFactoring
    private let currentNetwork: @Sendable () -> SystemUplinkInventory.Observation
    private var networkPathObserver: (any NetworkPathObserving)?
    private var systemWakeObserver: (any SystemWakeObserving)?

    init(systemObserverFactory: any SystemObserverFactoring,
         networkProvider: @escaping @Sendable () -> SystemUplinkInventory.Observation,
         runtime: ConnectionIntentRuntime) {
        self.systemObserverFactory = systemObserverFactory
        self.currentNetwork = networkProvider
        self.runtime = runtime
    }

    func start() {
        guard networkPathObserver == nil, systemWakeObserver == nil else { return }
        let runtime = self.runtime
        let currentNetwork = self.currentNetwork
        runtime.networkChanged(currentNetwork(), settled: true)
        let path = systemObserverFactory.makePathObserver(
            onChange: { runtime.networkChanged(currentNetwork(), settled: false) },
            onSettledChange: { runtime.networkChanged(currentNetwork(), settled: true) }
        )
        networkPathObserver = path
        path.start()
        let wake = systemObserverFactory.makeWakeObserver(
            onSleep: { runtime.slept() },
            onWake: {
                runtime.networkChanged(currentNetwork(), settled: true)
                runtime.woke()
            }
        )
        systemWakeObserver = wake
        wake.start()
    }

    nonisolated func stop() { Task { await stopObservers() } }

    private func stopObservers() {
        networkPathObserver?.stop()
        systemWakeObserver?.stop()
        networkPathObserver = nil
        systemWakeObserver = nil
    }

}
