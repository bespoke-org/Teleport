import Foundation
import Combine
import XCTest

final class ConnectionProviderTests: XCTestCase {
    @MainActor
    func testConnectStartsWhileMenuRunLoopIsTracking() async throws {
        let root = try makeIsolatedRoot("menu-tracking")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        // AppKit keeps dispatch-main actor jobs pending during menu tracking.
        // A common-mode source must still submit work and deliver its state.
        trackMenu(until: { model.isConnected })
        XCTAssertEqual(backend.recordedCalls(), ["start"], "Connect must start before the menu closes or Quit is clicked")
        XCTAssertTrue(model.isConnected, "Connection state must reach the open menu")
        model.disconnect()
        XCTAssertTrue(model.isDisconnecting)
        XCTAssertFalse(model.canDisconnect)
        trackMenu(until: { model.connectionState == .idle && !model.isOperationPending })
        XCTAssertEqual(backend.recordedCalls(), ["start", "stop"])
        XCTAssertFalse(model.isDisconnecting)
        XCTAssertTrue(model.canChangeSelection, "The picker must become available while the menu stays open")
    }

    @MainActor
    private func trackMenu(until completed: () -> Bool) {
        // Do not add tracking to the common modes: menu tracking must work even
        // when AppKit keeps the dispatch-main source out of its nested loop.
        let timer = Timer(timeInterval: 0.005, repeats: true) { _ in }
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate() }
        let deadline = Date().addingTimeInterval(1)
        while !completed() && Date() < deadline {
            RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
        }
    }

    @MainActor
    func testImmediateDisconnectCancelsPendingConnectAndCoalescesClicks() async throws {
        let root = try makeIsolatedRoot("immediate-disconnect")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        backend.startObservesCancellation = true
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        model.disconnect()
        model.disconnect()
        model.disconnect()
        XCTAssertFalse(model.canDisconnect, "A queued disconnect must disable repeated teardown")
        await waitUntil("cancelled") { await MainActor.run { !model.isOperationPending && model.connectionState == .idle } }
        XCTAssertTrue(backend.recordedCalls().allSatisfy { $0 == "start" }, "A cancelled preflight must never commit or restart")
        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertTrue(model.canChangeSelection)
    }

    @MainActor
    func testImmediateQuitCancelsPendingConnect() async throws {
        let root = try makeIsolatedRoot("immediate-quit")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        backend.startObservesCancellation = true
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        let completed = Flag()
        model.handleAppTermination { completed.set() }
        await waitUntil("quit completes") { completed.isSet }
        XCTAssertTrue(backend.recordedCalls().allSatisfy { $0 == "start" }, "Quit must cancel preflight without committing or restarting")
    }

    @MainActor
    func testWiFiLoginHoldKeepsGuardUntilExplicitDisconnect() async throws {
        let root = try makeIsolatedRoot("wifi-login-guard")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport))
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend,
            currentNetwork: { .init(uplink: nil, portal: .needsLogin) }, leakGuard: guardService, guardEnabled: true)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await waitUntil("waiting for Wi-Fi login") { await MainActor.run { model.isWaitingForPortal && model.canAllowDirectTraffic } }
        XCTAssertEqual(transport.engagedInterfaces, [nil])
        XCTAssertFalse(transport.commands.contains(.releaseLeakGuard))
        model.allowDirectTraffic()
        await waitUntil("released") { transport.released.isSet }
        XCTAssertTrue(backend.recordedCalls().isEmpty)
    }

    @MainActor
    func testUplinkReturningDuringTeardownReconnectsWithCurrentGuardSetting() async throws {
        let root = try makeIsolatedRoot("uplink-during-stop")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let uplink = UplinkBox(.init(interfaceName: "en0", routerAddress: "192.0.2.1"))
        let path = FakePathObserver()
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport), isEnabled: false)
        let (model, store) = try makeLaunchFixture(
            root: root, mode: .tun, enabled: false, backend: backend,
            systemObserverFactory: InjectedObservers(wake: FakeWakeObserver(), path: path),
            currentNetwork: { .init(uplink: uplink.value, portal: .clear) }, leakGuard: guardService, guardEnabled: false,
            verifyConnection: { _ in
                try await guardService.armForSession(tunnelInterface: "utun10", protectedHosts: ["192.0.2.10"])
            }
        )
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await waitUntil("connected") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        XCTAssertTrue(transport.commands.isEmpty)
        model.setLeakGuardEnabled(true)
        await waitUntil("running tunnel protected") { await MainActor.run { model.isLeakGuardHoldingUplink } }
        await backend.stopGate.enableBlocking()
        uplink.value = nil
        path.simulateSettledChange()
        await backend.stopGate.waitUntilEntered()
        XCTAssertEqual(transport.engagedInterfaces, ["utun10", nil])
        uplink.value = .init(interfaceName: "en5", routerAddress: "192.0.2.2")
        path.simulateSettledChange()
        await backend.stopGate.open()
        await waitUntil("reconnected without another path event") {
            let ready = await MainActor.run { model.isConnected && !model.isOperationPending }
            return ready && backend.recordedCalls() == ["start", "stop", "start"]
        }
        XCTAssertEqual(transport.engagedInterfaces, ["utun10", nil, "utun10"])
        XCTAssertFalse(transport.commands.contains(.releaseLeakGuard))
        model.disconnect()
        await waitUntil("cleanup") { await MainActor.run { !model.isOperationPending } }
        XCTAssertEqual(transport.commands.last, .releaseLeakGuard)
    }

    func testDisconnectClearsStandbyAfterGuardIsTurnedOff() async {
        let transport = GuardTransport()
        let service = LeakGuardService(client: PrivilegedHelperClient(transport: transport), isEnabled: false)
        await service.armStandby()
        await service.setEnabled(true)
        await service.setEnabled(false)
        await service.disarm()
        await service.setEnabled(true)
        XCTAssertEqual(transport.engagedInterfaces, [nil])
        XCTAssertEqual(transport.commands, [.engageLeakGuard, .releaseLeakGuard])
    }

    func testEnablingGuardWhileReleaseIsInProgress() async {
        let transport = GuardTransport()
        let service = LeakGuardService(client: PrivilegedHelperClient(transport: transport))
        await service.armStandby()
        await transport.releaseGate.enableBlocking()
        let disable = Task { await service.setEnabled(false) }
        await transport.releaseGate.waitUntilEntered()
        let enable = Task { await service.setEnabled(true) }
        await waitUntil("guard preference enabled") { await service.isHoldingUplink }
        XCTAssertEqual(transport.commands, [.engageLeakGuard, .releaseLeakGuard])
        await transport.releaseGate.open()
        await disable.value
        await enable.value
        await service.disarm()
        XCTAssertEqual(transport.commands, [.engageLeakGuard, .releaseLeakGuard, .engageLeakGuard, .releaseLeakGuard])
    }

    @MainActor
    func testDisconnectReleasesLeakGuardWhileMenuIsTracking() async throws {
        let root = try makeIsolatedRoot("guard-menu-tracking")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport), isEnabled: true,
                                            log: TeleportLog(directoryURL: root, fileName: "guard.log"))
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend,
                                                  leakGuard: guardService)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await waitUntil("connected") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        try await guardService.armForSession(tunnelInterface: "utun123", protectedHosts: ["192.0.2.10"])
        model.disconnect()
        trackMenu(until: { model.connectionState == .idle && !model.isOperationPending })
        XCTAssertTrue(transport.released.isSet, "Disconnected must mean the guard was released before the menu closes")
        await guardService.disarm()
    }

    @MainActor
    func testDisconnectReleasesGuardArmedByAConnectPastItsCommitPoint() async throws {
        let root = try makeIsolatedRoot("guard-late-commit")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport), isEnabled: true,
                                            log: TeleportLog(directoryURL: root, fileName: "guard.log"))
        // This committed start ignores cancellation, like the real TUN backend.
        await backend.startGate.enableBlocking()
        backend.onCommittedStart = {
            try? await guardService.armForSession(tunnelInterface: "utun123", protectedHosts: ["192.0.2.10"])
        }
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend,
                                                  leakGuard: guardService)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await backend.startGate.waitUntilEntered()
        model.disconnect()
        await backend.startGate.open()
        await waitUntil("teardown completes") { await MainActor.run { !model.isOperationPending } }
        let holdingUplink = await guardService.isHoldingUplink
        XCTAssertFalse(holdingUplink, "A committed start must not leave the guard armed after manual teardown")
        XCTAssertTrue(transport.released.isSet)
        await guardService.disarm()
    }

    @MainActor
    func testUnconfirmedGuardReleaseRemainsActionable() async throws {
        let root = try makeIsolatedRoot("guard-release-failure")
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport))
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false,
            backend: RecordingConnectionBackend(), leakGuard: guardService)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        await guardService.armStandby()
        await waitUntil("guard held") { await MainActor.run { model.canAllowDirectTraffic } }
        transport.setReleaseFails(true)
        model.allowDirectTraffic()
        await waitUntil("failed release returns") { await MainActor.run { !model.isOperationPending } }
        XCTAssertTrue(model.canAllowDirectTraffic, "An unconfirmed release must keep its recovery action")
        XCTAssertTrue(model.canConnect, "A release failure must not prevent retrying the portal")
        transport.setReleaseFails(false)
        model.allowDirectTraffic()
        await waitUntil("release retry succeeds") {
            await MainActor.run { !model.isLeakGuardHoldingUplink && !model.isOperationPending }
        }
        XCTAssertEqual(transport.commands, [.engageLeakGuard, .releaseLeakGuard, .releaseLeakGuard])
    }

    @MainActor
    func testReadinessFailureKeepsRetryAndExplicitGuardReleaseAfterDismissingError() async throws {
        let root = try makeIsolatedRoot("guard-readiness")
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport))
        let backend = RecordingConnectionBackend()
        let failedOnce = Flag()
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend,
            leakGuard: guardService, verifyConnection: { _ in
                try await guardService.armForSession(tunnelInterface: "utun10", protectedHosts: ["192.0.2.1"])
                if !failedOnce.isSet {
                    failedOnce.set()
                    throw ConnectionReadinessProbe.Failure(details: "Synthetic handshake failure")
                }
                backend.setRuntimeActive(true)
            })
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        XCTAssertFalse(model.canAllowDirectTraffic, "Enabling the setting alone does not mean a guard is held")
        model.connect()
        await waitUntil("failed readiness leaves the guard held") {
            await MainActor.run { model.connectionError != nil && model.canConnect && model.canAllowDirectTraffic }
        }
        XCTAssertFalse(model.canDisconnect, "The main power action must remain Connect for retry")
        XCTAssertEqual(transport.commands, [.engageLeakGuard])
        model.dismissConnectionError()
        XCTAssertTrue(model.canAllowDirectTraffic, "Guard release must outlive the dismissed diagnostic")

        await transport.releaseGate.enableBlocking()
        model.allowDirectTraffic()
        await transport.releaseGate.waitUntilEntered()
        XCTAssertFalse(model.canConnect)
        XCTAssertFalse(model.canDisconnect)
        model.connect()
        model.selectConnectionMode(.systemProxy)
        XCTAssertEqual(model.connectionMode, .tun, "A mode change cannot race the pending guard release")
        XCTAssertEqual(backend.recordedCalls(), ["start", "stop"], "A retry cannot race the pending guard release")
        await transport.releaseGate.open()
        await waitUntil("explicit direct traffic release finishes") {
            await MainActor.run { model.canConnect && !model.isLeakGuardHoldingUplink }
        }
        XCTAssertEqual(transport.commands, [.engageLeakGuard, .releaseLeakGuard])

        model.connect()
        await waitUntil("retry succeeds") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        XCTAssertTrue(model.isLeakGuardHoldingUplink)
        model.disconnect()
        await waitUntil("cleanup releases guard") { await MainActor.run { !model.isOperationPending && !model.isLeakGuardHoldingUplink } }
    }

    @MainActor
    func testRuntimeLossKeepsGuardUntilUserAllowsDirectTraffic() async throws {
        let root = try makeIsolatedRoot("guard-runtime-loss")
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport))
        let backend = RecordingConnectionBackend()
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend,
            leakGuard: guardService, supervisionInterval: 0.01, verifyConnection: { _ in
                try await guardService.armForSession(tunnelInterface: "utun10", protectedHosts: ["192.0.2.1"])
                backend.setRuntimeActive(true)
            })
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await waitUntil("connected") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        backend.setRuntimeActive(false)
        await waitUntil("runtime loss leaves an explicit release action") {
            await MainActor.run { model.canConnect && model.canAllowDirectTraffic }
        }
        XCTAssertEqual(model.connectionError?.summary, "Xray stopped unexpectedly")
        XCTAssertEqual(transport.commands, [.engageLeakGuard], "Runtime loss must preserve the kill switch")
        model.dismissConnectionError()
        model.allowDirectTraffic()
        await waitUntil("guard released") { await MainActor.run { !model.isLeakGuardHoldingUplink && !model.isOperationPending } }
        XCTAssertFalse(model.canAllowDirectTraffic)
        XCTAssertTrue(model.canConnect)
        XCTAssertEqual(transport.commands, [.engageLeakGuard, .releaseLeakGuard])
    }

    @MainActor
    func testPortalReconnectPreservesHeldGuardAndHidesDirectTrafficAction() async throws {
        let root = try makeIsolatedRoot("guard-reconnect")
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = GuardTransport()
        let guardService = LeakGuardService(client: PrivilegedHelperClient(transport: transport))
        let backend = RecordingConnectionBackend()
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend,
            leakGuard: guardService, verifyConnection: { _ in
                try await guardService.armForSession(tunnelInterface: "utun10", protectedHosts: ["192.0.2.1"])
                backend.setRuntimeActive(true)
            })
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await waitUntil("connected") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        await backend.stopGate.enableBlocking()
        model.selectConnection(id: try XCTUnwrap(model.savedConnections.first?.id))
        await backend.stopGate.waitUntilEntered()
        XCTAssertTrue(model.isLeakGuardHoldingUplink)
        XCTAssertFalse(model.canAllowDirectTraffic)
        model.allowDirectTraffic()
        XCTAssertFalse(transport.commands.contains(.releaseLeakGuard), "A transient reconnect must not release the guard")
        await backend.stopGate.open()
        await waitUntil("reconnected") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        XCTAssertEqual(transport.commands.last, .engageLeakGuard)
        XCTAssertFalse(transport.commands.contains(.releaseLeakGuard))
        model.disconnect()
        await waitUntil("cleanup") { await MainActor.run { !model.isOperationPending && !model.isLeakGuardHoldingUplink } }
    }

    func testFailedProxyHandshakeNeverPublishesConnected() async throws {
        let backend = RecordingConnectionBackend()
        let failedOnce = Flag()
        let provider = BackendConnectionProvider(mode: .tun, backend: backend, verifyConnection: { _ in
            if !failedOnce.isSet {
                failedOnce.set()
                throw URLError(.secureConnectionFailed)
            }
        })
        await awaitInitialState(provider)
        let reader = collectStates(from: provider.stateUpdates(), count: 4)
        do {
            try await provider.connect(try makeRequest())
            XCTFail("Starting the local runtime must not count as a successful remote handshake")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .secureConnectionFailed)
        }
        let states = await reader.value
        XCTAssertFalse(states.contains(where: \.isConnected))
        XCTAssertEqual(backend.recordedCalls(), ["start", "stop"])
        let state = await provider.currentState()
        XCTAssertEqual(state, .idle)
        try await provider.connect(try makeRequest())
        let retriedState = await provider.currentState()
        XCTAssertTrue(retriedState.isConnected)
        XCTAssertEqual(backend.recordedCalls(), ["start", "stop", "start"])
        try await provider.disconnect()
    }

    func testSuccessfulVerificationStaysConnectingUntilCheckFinishes() async throws {
        let backend = RecordingConnectionBackend()
        let gate = Gate()
        await gate.enableBlocking()
        let provider = BackendConnectionProvider(mode: .tun, backend: backend, verifyConnection: { _ in
            await gate.enter()
        })
        await awaitInitialState(provider)
        let task = Task { try await provider.connect(try makeRequest()) }
        await gate.waitUntilEntered()
        let checking = await provider.currentState()
        XCTAssertEqual(checking, .connecting)
        await gate.open()
        try await task.value
        let connected = await provider.currentState()
        XCTAssertTrue(connected.isConnected)
        XCTAssertEqual(backend.recordedCalls(), ["start"])
        try await provider.disconnect()
    }

    func testDisconnectDuringVerificationStopsStartedSession() async throws {
        let backend = RecordingConnectionBackend()
        let entered = Flag()
        let provider = BackendConnectionProvider(mode: .tun, backend: backend, verifyConnection: { _ in
            entered.set()
            while true { try await Task.sleep(for: .milliseconds(10)) }
        })
        await awaitInitialState(provider)
        let task = Task { try await provider.connect(try makeRequest()) }
        await waitUntil("verification started") { entered.isSet }
        try await provider.disconnect()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
        let state = await provider.currentState()
        XCTAssertEqual(state, .idle)
        XCTAssertEqual(backend.recordedCalls(), ["start", "stop"])
    }

    @MainActor
    func testPowerButtonRetriesAfterFailedConnectionWithoutDisconnectClick() async throws {
        for mode in [ConnectionMode.tun, .systemProxy] {
            let root = try makeIsolatedRoot("power-button-retry")
            defer { try? FileManager.default.removeItem(at: root) }
            let backend = RecordingConnectionBackend()
            backend.startError = TestError.startFailed
            let (model, store) = try makeLaunchFixture(root: root, mode: mode, enabled: false, backend: backend)
            defer { store.deleteStoredDataForTesting() }
            await waitUntil("ready") { await MainActor.run { model.canConnect } }
            model.connect()
            await waitUntil("failed attempt finishes") {
                await MainActor.run { model.connectionError != nil && !model.isOperationPending && model.connectionState == .idle }
            }
            XCTAssertEqual(model.connectionState, .idle)
            XCTAssertFalse(model.canDisconnect, "The power button must offer Connect after a failed attempt")
            XCTAssertFalse(model.hasActiveConnectionSession)
            XCTAssertEqual(model.connectionError?.summary, TestError.startFailed.localizedDescription)

            backend.startError = nil
            // The same action used by the menu bar and Portals power buttons.
            if model.canDisconnect { model.disconnect() } else { model.connect() }
            await waitUntil("next power action finishes") { await MainActor.run { model.isConnected && !model.isOperationPending } }
            XCTAssertTrue(model.isConnected, "One click should retry, not merely acknowledge the failure")
            XCTAssertEqual(backend.recordedCalls(), ["start", "start"])
            model.disconnect()
            await waitUntil("cleanup") { await MainActor.run { !model.isOperationPending } }
        }
    }

    @MainActor
    func testSettingsStatusRefreshDoesNotPublishUnchangedValues() throws {
        let root = try makeIsolatedRoot("settings-status")
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, store) = try makeLaunchFixture(
            root: root, mode: .systemProxy, enabled: false,
            backend: RecordingConnectionBackend(), hasConnections: false
        )
        defer { store.deleteStoredDataForTesting() }
        model.refreshStartsAtLoginStatus()
        model.refreshHelperInstallationStatus()

        var updates = 0
        let observation = model.objectWillChange.sink { updates += 1 }
        defer { observation.cancel() }
        // General and Advanced refresh these on every appearance. Reopening
        // either page must not invalidate every observer of the app model.
        model.refreshStartsAtLoginStatus()
        model.refreshHelperInstallationStatus()
        XCTAssertEqual(updates, 0)
    }

    @MainActor
    func testConnectionPopoverShowsStartupAndApprovalFailuresWithDetails() async throws {
        let errors: [Error] = [
            PrivilegedHelperInstallerError.helperDidNotStart("Xray exited with status 1"),
            PrivilegedHelperInstallerError.bundledHelperMissing,
            PrivilegedHelperInstallerError.installFailed("invalid code signature"),
            PrivilegedShellError.commandFailed("User canceled."),
            PrivilegedShellError.approvalCancelled,
            PrivilegedHelperClientError.unavailable("XPC service unavailable"),
            PrivilegedHelperClientError.invalidResponse("Request identifier mismatch"),
            PrivilegedHelperClientError.incompatibleService("revision mismatch", "expected revision 8"),
            PrivilegedHelperClientError.commandFailed("Missing Geosite category RU. Download the profile's geodata.", "required by routing rule"),
            PrivilegedHelperClientError.inProgress("request pending", "status starting"),
            PrivilegedHelperClientError.indeterminate(requestID: UUID(), sessionID: UUID(), summary: "lost reply"),
            PrivilegedHelperClientError.indeterminateStatus("cannot correlate session"),
            XrayRuntimeManager.RuntimeError.binaryNotFound,
            XrayRuntimeManager.RuntimeError.startupTimedOut("specific Xray startup diagnostic"),
        ] + TUNHelperFailureCode.allCases.map {
            PrivilegedHelperClientError.protocolFailure(.init(code: $0, summary: "helper response", details: "specific protocol reason", retryDisposition: .never))
        }
        for error in errors {
            let root = try makeIsolatedRoot("connection-popover")
            defer { try? FileManager.default.removeItem(at: root) }
            let backend = RecordingConnectionBackend()
            backend.startError = error
            let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend)
            defer { store.deleteStoredDataForTesting() }
            await waitUntil("ready") { await MainActor.run { model.canConnect } }
            model.connect()
            await waitUntil("failure displayed") {
                await MainActor.run { model.connectionError != nil && !model.isOperationPending && model.connectionState == .idle }
            }
            XCTAssertEqual(model.connectionError, ConnectionFailure(error: error))
            XCTAssertEqual(model.lastError, model.connectionError?.summary)
            XCTAssertEqual(model.lastErrorDetails, model.connectionError?.details)

            // Importing and dismissing an unrelated error must not hide the failure.
            model.reportImportFailure("Invalid portal URL")
            model.clearError()
            XCTAssertEqual(model.connectionError, ConnectionFailure(error: error))
            let failedState = model.connectionState
            model.dismissConnectionError()
            XCTAssertNil(model.connectionError)
            XCTAssertEqual(model.connectionState, failedState)
            XCTAssertTrue(model.canConnect)

            // The same failure on a later attempt must be visible again.
            model.connect()
            await waitUntil("repeated failure displayed") {
                await MainActor.run { model.connectionError != nil && !model.isOperationPending && model.connectionState == .idle }
            }
            backend.startError = nil
            model.connect()
            XCTAssertNil(model.connectionError, "Starting a retry clears the previous popover immediately")
            await waitUntil("retry connects") { await MainActor.run { model.isConnected && !model.isOperationPending } }
            XCTAssertNil(model.connectionError)
            model.disconnect()
            await waitUntil("cleanup") { await MainActor.run { model.connectionState == .idle && !model.isOperationPending } }
        }
    }

    @MainActor
    func testDisconnectFailurePopoverDoesNotDisableDisconnectRetry() async throws {
        let root = try makeIsolatedRoot("disconnect-popover")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.connect()
        await waitUntil("connected") { await MainActor.run { model.isConnected && !model.isOperationPending } }
        backend.stopError = TestError.stopFailed
        model.disconnect()
        await waitUntil("disconnect failure displayed") {
            await MainActor.run { model.connectionError != nil && !model.isOperationPending }
        }
        XCTAssertEqual(model.connectionError?.summary, TestError.stopFailed.localizedDescription)
        XCTAssertTrue(model.canDisconnect)
        let failedState = model.connectionState
        model.dismissConnectionError()
        XCTAssertEqual(model.connectionState, failedState)
        XCTAssertNil(model.lastError)
        XCTAssertTrue(model.canDisconnect)
        backend.stopError = nil
        model.disconnect()
        XCTAssertNil(model.connectionError)
        await waitUntil("disconnect retry finishes") {
            await MainActor.run { model.connectionState == .idle && !model.isOperationPending }
        }
        XCTAssertNil(model.connectionError)
    }

    @MainActor
    func testImportErrorsAndCancelledConnectionsDoNotShowConnectionPopover() async throws {
        let root = try makeIsolatedRoot("cancelled-popover")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        backend.startError = CancellationError()
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: false, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("ready") { await MainActor.run { model.canConnect } }
        model.reportImportFailure("Invalid portal URL")
        XCTAssertNil(model.connectionError)
        XCTAssertNotNil(model.lastError)
        model.connect()
        // Operation completion and state-stream delivery are independent tasks.
        // Observe both before asserting the cancelled connection's presentation.
        await waitUntil("cancelled connect finishes") {
            await MainActor.run { !model.isOperationPending && model.connectionState == .idle }
        }
        XCTAssertNil(model.connectionError)
        XCTAssertEqual(model.connectionState, .idle)
    }

    /// Loading re-parses each stored link to pick up parser fixes, but everything
    /// else the connection carries belongs to the stored connection. A rebuild that
    /// forgets a field drops it on every launch — which is what happened to names.
    /// Redirects Application Support to a throwaway root, so a test run neither
    /// reads nor prunes the retained snapshots of the real installation.
    private final class TempFileManager: FileManager {
        let root: URL
        init(root: URL) {
            self.root = root
            super.init()
        }

        override func urls(for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
            if directory == .applicationSupportDirectory {
                return [root]
            }
            return super.urls(for: directory, in: domainMask)
        }
    }

    private func makeIsolatedRoot(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("teleport-verify-connection-provider-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @MainActor
    func testConnectOnLaunchWaitsForRecoveryAndConnectsOnlyOnce() async throws {
        for mode in [ConnectionMode.systemProxy, .tun] {
            let root = try makeIsolatedRoot("auto-connect")
            defer { try? FileManager.default.removeItem(at: root) }
            let backend = RecordingConnectionBackend()
            backend.hasRestorableStateValue = true
            await backend.restoreGate.enableBlocking()
            let (model, store) = try makeLaunchFixture(root: root, mode: mode, enabled: true, backend: backend)
            defer { store.deleteStoredDataForTesting() }

            await backend.restoreGate.waitUntilEntered()
            XCTAssertTrue(backend.requestedConnectionIDs().isEmpty, "Must wait for startup recovery")
            await backend.restoreGate.open()
            await waitUntil("launch connects") {
                await MainActor.run { model.isConnected && !model.isOperationPending }
            }
            XCTAssertEqual(model.connectionMode, mode)
            XCTAssertEqual(backend.requestedConnectionIDs(), [try XCTUnwrap(model.selectedConnectionID)])
            XCTAssertEqual(backend.recordedCalls(), ["restore", "start"])

            model.disconnect()
            await waitUntil("manual disconnect finishes") {
                await MainActor.run { model.connectionState == .idle && !model.isOperationPending }
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(backend.requestedConnectionIDs().count, 1, "Disconnect must not trigger another launch connection")
        }
    }

    @MainActor
    func testEnablingConnectOnLaunchDoesNotConnectImmediately() async throws {
        let root = try makeIsolatedRoot("auto-connect-disabled")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let (model, store) = try makeLaunchFixture(root: root, mode: .systemProxy, enabled: false, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("startup is ready") { await MainActor.run { model.canConnect } }
        XCTAssertTrue(backend.requestedConnectionIDs().isEmpty)
        model.setConnectsOnLaunch(true)
        await waitUntil("launch preference is saved") { store.load().connectsOnLaunch }
        XCTAssertTrue(backend.requestedConnectionIDs().isEmpty)
    }

    @MainActor
    func testConnectOnLaunchKeepsExistingSession() async throws {
        let root = try makeIsolatedRoot("auto-connect-existing")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        backend.setRuntimeActive(true)
        let (model, store) = try makeLaunchFixture(root: root, mode: .tun, enabled: true, backend: backend)
        defer { store.deleteStoredDataForTesting() }
        await waitUntil("existing session is recognized") { await MainActor.run { model.isConnected } }
        XCTAssertTrue(backend.requestedConnectionIDs().isEmpty)
        model.disconnect()
        await waitUntil("existing session disconnects") {
            await MainActor.run { model.connectionState == .idle && !model.isOperationPending }
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(backend.requestedConnectionIDs().isEmpty)
    }

    @MainActor
    func testConnectOnLaunchWithoutSavedConnectionDoesNothing() async throws {
        let root = try makeIsolatedRoot("auto-connect-empty")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecordingConnectionBackend()
        let (model, store) = try makeLaunchFixture(root: root, mode: .systemProxy, enabled: true, backend: backend, hasConnections: false)
        defer { store.deleteStoredDataForTesting() }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.connectionState, .idle)
        XCTAssertNil(model.lastError)
        XCTAssertTrue(backend.requestedConnectionIDs().isEmpty)
    }

    @MainActor
    private func makeLaunchFixture(
        root: URL, mode: ConnectionMode, enabled: Bool,
        backend: RecordingConnectionBackend, hasConnections: Bool = true,
        systemObserverFactory: any SystemObserverFactoring = SystemObserverFactory(),
        currentNetwork: @escaping @Sendable () -> SystemUplinkInventory.Observation = {
            .init(uplink: .init(interfaceName: "en0", routerAddress: "192.0.2.1"), portal: .clear)
        },
        leakGuard: LeakGuardService? = nil, guardEnabled: Bool? = nil, supervisionInterval: TimeInterval = 60,
        verifyConnection: (@Sendable (ConnectionRequest) async throws -> Void)? = nil
    ) throws -> (AppViewModel, ConfigurationStore) {
        let fileManager = TempFileManager(root: root)
        let log = TeleportLog(directoryURL: root, fileName: "verify.log")
        let store = ConfigurationStore(
            fileManager: fileManager, keychainService: "dev.x.teleport.verify-launch-\(UUID().uuidString)",
            keychainAccount: "app-snapshot", log: log
        )
        let connections: [SavedConnection] = try (hasConnections ? [9, 10] : []).map { port in
            let configuration = try ConnectionLinkParser().parse(
                "vless://123e4567-e89b-12d3-a456-426614174000@127.0.0.1:\(port)?security=none&type=tcp#Launch"
            )
            return SavedConnection(id: UUID(), configuration: configuration, savedAt: Date())
        }
        try store.save(AppSnapshot(
            savedConnections: connections, selectedConnectionID: connections.last?.id,
            proxyEndpoint: .default, connectionMode: mode, connectsOnLaunch: enabled,
            isLeakGuardEnabled: guardEnabled ?? (leakGuard != nil)
        ))
        let provider = BackendConnectionProvider(mode: mode, backend: backend, supervisionInterval: supervisionInterval,
                                                 verifyConnection: verifyConnection)
        let model = AppViewModel(
            parser: ConnectionLinkParser(), store: store,
            connectionProviderFactory: ConnectionProviderFactory(systemProxyProvider: { provider }, tunProvider: { provider }),
            leakGuard: leakGuard ?? LeakGuardService(isEnabled: false, log: log),
            subscriptionClient: SubscriptionClient(), healthProbeService: ConnectionHealthProbeService(),
            systemProxyService: SystemProxyService(fileManager: fileManager, log: log), systemObserverFactory: systemObserverFactory, currentNetwork: currentNetwork, log: log
        )
        return (model, store)
    }

    func testStoredNameSurvivesLoading() async throws {
        let root = try makeIsolatedRoot("name")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(
            fileManager: TempFileManager(root: root),
            keychainService: "dev.x.teleport.verify-connection-provider",
            keychainAccount: "app-snapshot-name",
            log: TeleportLog(directoryURL: root, fileName: "verify.log")
        )
        defer { store.deleteStoredDataForTesting() }

        let configuration = try ConnectionLinkParser().parse(
            "vless://123e4567-e89b-12d3-a456-426614174000@example.com:443?security=tls&type=tcp&sni=example.com#Imported"
        )
        let connectionID = UUID()
        try store.save(
            AppSnapshot(
                savedConnections: [
                    SavedConnection(
                        id: connectionID,
                        configuration: configuration,
                        savedAt: Date(timeIntervalSince1970: 100),
                        source: ConnectionSourceMetadata(subscriptionSourceID: UUID(), subscriptionEntryID: "entry"),
                        customName: "Work"
                    )
                ],
                subscriptionSources: [],
                selectedConnectionID: connectionID,
                proxyEndpoint: .default
            )
        )

        let provider = SystemProxyConnectionProvider(
            coordinator: BackendConnectionProvider(mode: .systemProxy, backend: RecordingConnectionBackend())
        )
        let viewModel = AppViewModel(
            parser: ConnectionLinkParser(),
            store: store,
            connectionProviderFactory: ConnectionProviderFactory(
                systemProxyProvider: { provider },
                tunProvider: { provider }
            ),
            subscriptionClient: SubscriptionClient(),
            healthProbeService: ConnectionHealthProbeService(),
            // Isolated, like the store: a check must not read or write the real
            // proxy snapshot, nor leave a launch popover in the real log.
            systemProxyService: SystemProxyService(
                fileManager: TempFileManager(root: root),
                log: TeleportLog(directoryURL: root, fileName: "verify.log")
            ),
            log: TeleportLog(directoryURL: root, fileName: "verify.log")
        )

        let loaded = viewModel.savedConnections.first { $0.id == connectionID }
        XCTAssert(loaded?.customName == "Work", "expected a stored name to survive loading")
        XCTAssert(loaded?.displayName == "Work")
        // The link itself is still the one that was stored.
        XCTAssert(loaded?.configuration.rawLink == configuration.rawLink)
    }

    @MainActor
    func testSwitchingSelectedServerInSystemProxyMode() async throws {
        try await checkSwitchingSelectedServer(mode: .systemProxy)
    }

    @MainActor
    func testSwitchingSelectedServerInTUNMode() async throws {
        try await checkSwitchingSelectedServer(mode: .tun)
    }

    @MainActor
    private func checkSwitchingSelectedServer(mode: ConnectionMode) async throws {
        let root = try makeIsolatedRoot("switch-\(mode.rawValue)")
        defer { try? FileManager.default.removeItem(at: root) }
        let log = TeleportLog(directoryURL: root, fileName: "verify.log")
        let fileManager = TempFileManager(root: root)
        let store = ConfigurationStore(
            fileManager: fileManager,
            keychainService: "dev.x.teleport.verify-connection-provider",
            keychainAccount: "app-snapshot-switch-\(mode.rawValue)",
            log: log
        )
        defer { store.deleteStoredDataForTesting() }
        let connections = try (1...3).map { index in
            SavedConnection(
                id: UUID(),
                configuration: try ConnectionLinkParser().parse(
                    "vless://123e4567-e89b-12d3-a456-426614174000@server\(index).example:443?security=tls&type=tcp#Server\(index)"
                ),
                savedAt: Date(),
                healthCheck: ConnectionHealthCheck(
                    state: .reachable, checkedAt: Date(), latencyMilliseconds: 10,
                    latencyKind: .proxyRequest, failureSummary: nil
                )
            )
        }
        try store.save(AppSnapshot(
            savedConnections: connections,
            selectedConnectionID: connections[0].id,
            proxyEndpoint: .default,
            connectionMode: mode,
            isLeakGuardEnabled: false
        ))
        let backend = RecordingConnectionBackend()
        let provider = BackendConnectionProvider(mode: mode, backend: backend, supervisionInterval: 60)
        let viewModel = AppViewModel(
            parser: ConnectionLinkParser(), store: store,
            connectionProviderFactory: ConnectionProviderFactory(
                systemProxyProvider: { provider }, tunProvider: { provider }
            ),
            leakGuard: LeakGuardService(isEnabled: false, log: log),
            subscriptionClient: SubscriptionClient(),
            healthProbeService: ConnectionHealthProbeService(),
            systemProxyService: SystemProxyService(fileManager: fileManager, log: log),
            log: log
        )
        @MainActor func waitForCurrentConnection(file: StaticString = #filePath, line: UInt = #line) async {
            let delivered = XCTestExpectation(description: "Current provider session reaches the model")
            var completed = false
            let observation = Publishers.CombineLatest(viewModel.$connectionState, viewModel.$isOperationPending)
                .sink { _, _ in
                    Task { @MainActor in
                        let providerState = await provider.currentState()
                        guard !completed, providerState.isConnected, !viewModel.isOperationPending,
                              viewModel.connectionState == providerState else { return }
                        completed = true
                        delivered.fulfill()
                    }
                }
            defer { observation.cancel() }
            let result = await XCTWaiter.fulfillment(of: [delivered], timeout: 5)
            XCTAssertEqual(result, .completed, "The current session was not delivered", file: file, line: line)
        }
        await waitUntil("selection is ready") { await MainActor.run { viewModel.canConnect } }
        let first = connections[0].id
        let second = connections[1].id
        let third = connections[2].id

        // A superseded pre-flight must finish by cancellation, without ever
        // connecting. The replacement is the latest click, not every click.
        for latest in [third, first] {
            viewModel.selectConnection(id: first)
            await backend.startGate.enableBlocking()
            backend.cancellableConnectionID = first
            viewModel.connect()
            await waitUntil("the cancellable pre-flight starts") {
                backend.requestedConnectionIDs() == [first]
            }
            viewModel.selectConnection(id: second)
            await backend.startGate.waitUntilEntered()
            viewModel.selectConnection(id: latest)
            await backend.startGate.open()
            await waitForCurrentConnection()
            XCTAssertEqual(backend.requestedConnectionIDs(), [first, latest])
            XCTAssertEqual(backend.recordedCalls(), ["start", "cancel", "start"])
            XCTAssert(viewModel.selectedConnectionID == latest && viewModel.lastError == nil)
            viewModel.disconnect()
            await waitUntil("the cancellation test disconnects") {
                await MainActor.run { viewModel.connectionState == .idle && !viewModel.isOperationPending }
            }
            backend.clearRecordedCalls()
        }
        viewModel.selectConnection(id: first)

        await backend.startGate.enableBlocking()
        viewModel.connect()
        XCTAssertTrue(viewModel.canChangeSelection)
        await backend.startGate.waitUntilEntered()
        viewModel.selectConnection(id: second)
        viewModel.selectConnection(id: third)
        XCTAssertEqual(backend.requestedConnectionIDs(), [first])
        XCTAssertFalse(viewModel.updateConnection(id: first, from: connections[1].configuration.rawLink))
        viewModel.removeConnection(id: first)
        XCTAssertTrue(viewModel.savedConnections.contains { $0.id == first })
        await backend.startGate.open()
        await waitUntil("latest initial selection connects") {
            await MainActor.run { viewModel.isConnected && !viewModel.isOperationPending }
        }
        XCTAssertEqual(backend.requestedConnectionIDs(), [first, third])
        XCTAssertEqual(backend.recordedCalls(), ["start", "reconnect"])
        viewModel.selectConnection(id: third)
        XCTAssertFalse(viewModel.isOperationPending)

        // Read the latest selection again after stop, without first connecting
        // the server that originally triggered the switch.
        await backend.stopGate.enableBlocking()
        viewModel.selectConnection(id: second)
        await backend.stopGate.waitUntilEntered()
        viewModel.selectConnection(id: third)
        viewModel.selectConnection(id: first)
        await backend.stopGate.open()
        await waitUntil("latest selection after teardown connects") {
            await MainActor.run { viewModel.isConnected && !viewModel.isOperationPending }
        }
        XCTAssertEqual(backend.requestedConnectionIDs(), [first, third, first])

        // A failed operation cannot discard a different request received while
        // it was in progress.
        backend.failingConnectionID = third
        await backend.startGate.enableBlocking()
        viewModel.selectConnection(id: third)
        await backend.startGate.waitUntilEntered()
        viewModel.selectConnection(id: second)
        await backend.startGate.open()
        await waitUntil("latest selection recovers from the previous failure") {
            await MainActor.run { viewModel.isConnected && !viewModel.isOperationPending }
        }
        XCTAssertEqual(Array(backend.requestedConnectionIDs().suffix(2)), [third, second])
        XCTAssertNil(viewModel.lastError)

        viewModel.selectConnection(id: third)
        await waitUntil("a failed switch settles") {
            await MainActor.run { viewModel.connectionState == .idle && !viewModel.isOperationPending }
        }
        XCTAssertTrue(viewModel.canChangeSelection && viewModel.canConnect)
        XCTAssertNotNil(viewModel.lastError)
        backend.failingConnectionID = nil
        viewModel.selectConnection(id: first)
        XCTAssertFalse(viewModel.isOperationPending, "Selecting after failure is not an implicit retry")
        viewModel.connect()
        await waitUntil("retry connects") {
            await MainActor.run { viewModel.isConnected && !viewModel.isOperationPending }
        }

        await backend.stopGate.enableBlocking()
        viewModel.selectConnection(id: second)
        await backend.stopGate.waitUntilEntered()
        viewModel.selectConnection(id: third)
        let requestsBeforeDisconnect = backend.requestedConnectionIDs()
        viewModel.disconnect()
        XCTAssertFalse(viewModel.canChangeSelection)
        await backend.stopGate.open()
        await waitUntil("disconnect supersedes the pending server") {
            await MainActor.run { viewModel.connectionState == .idle && !viewModel.isOperationPending }
        }
        XCTAssertEqual(backend.requestedConnectionIDs(), requestsBeforeDisconnect)
        XCTAssertTrue(viewModel.selectedConnectionID == third && viewModel.canConnect)

        await backend.startGate.enableBlocking()
        viewModel.connect()
        await backend.startGate.waitUntilEntered()
        viewModel.selectConnection(id: first)
        let requestsBeforeQuit = backend.requestedConnectionIDs()
        let terminated = Flag()
        viewModel.handleAppTermination { terminated.set() }
        await backend.startGate.open()
        await waitUntil("quit does not connect the pending choice") { terminated.isSet }
        XCTAssertEqual(backend.requestedConnectionIDs(), requestsBeforeQuit)
    }

    func testFactorySelectsProviderByMode() {
        let systemProxyProvider = SystemProxyConnectionProvider(
            coordinator: BackendConnectionProvider(mode: .systemProxy, backend: RecordingConnectionBackend())
        )
        let tunProvider = RootXrayConnectionProvider(
            coordinator: BackendConnectionProvider(mode: .tun, backend: RecordingConnectionBackend())
        )
        let factory = ConnectionProviderFactory(
            systemProxyProvider: { systemProxyProvider },
            tunProvider: { tunProvider }
        )

        XCTAssert(factory.makeProvider(for: .systemProxy) is SystemProxyConnectionProvider)
        XCTAssert(factory.makeProvider(for: .tun) is RootXrayConnectionProvider)
    }

    func testConnectionStateStorePublishesInitialAndUpdatedStates() async {
        let store = ConnectionStateStore(initialState: .idle)
        let stream = store.stream()
        let reader = collectStates(from: stream, count: 3)

        store.update(.preparing)
        store.update(.connecting)
        let states = await reader.value
        XCTAssert(stateLabels(states) == ["idle", "preparing", "connecting"], "unexpected state stream order: \(states)")
        XCTAssert(store.current() == .connecting)
    }

    func testProviderConnectReconnectAndDisconnect() async throws {
        let backend = RecordingConnectionBackend()
        let provider = BackendConnectionProvider(mode: .tun, backend: backend)
        let request = try makeRequest()
        await awaitInitialState(provider)

        let connectReader = collectStates(from: provider.stateUpdates(), count: 4)
        try await provider.connect(request)
        let connectStates = await connectReader.value
        XCTAssert(stateLabels(connectStates) == ["idle", "preparing", "connecting", "connected"])
        XCTAssert(backend.recordedCalls() == ["start"])

        let reconnectReader = collectStates(from: provider.stateUpdates(), count: 4)
        try await provider.connect(request)
        let reconnectStates = await reconnectReader.value
        XCTAssert(stateLabels(reconnectStates) == ["connected", "preparing", "connecting", "connected"])
        XCTAssert(backend.recordedCalls() == ["start", "reconnect"])

        let disconnectReader = collectStates(from: provider.stateUpdates(), count: 3)
        try await provider.disconnect()
        let disconnectStates = await disconnectReader.value
        XCTAssert(stateLabels(disconnectStates) == ["connected", "disconnecting", "idle"])
        XCTAssert(backend.recordedCalls() == ["start", "reconnect", "stop"])
    }

    /// Xray dying under a connected session used to leave the system pointed at a
    /// dead local port with the app still saying "connected". The provider now
    /// watches the runtime and, when it is gone, fails the session and runs the
    /// backend's teardown so settings are put back.
    func testLostRuntimeFailsTheSessionAndRestoresSettings() async throws {
        let backend = RecordingConnectionBackend()
        let provider = BackendConnectionProvider(mode: .systemProxy, backend: backend, supervisionInterval: 0.05)
        await awaitInitialState(provider)

        backend.setRuntimeActive(true)
        try await provider.connect(try makeRequest())
        let connectedState = await provider.currentState()
        XCTAssert(stateLabels([connectedState]) == ["connected"])

        // Still alive: the supervisor must not touch a healthy session.
        try await Task.sleep(nanoseconds: 200_000_000)
        let stillConnectedState = await provider.currentState()
        XCTAssert(stateLabels([stillConnectedState]) == ["connected"])
        XCTAssert(backend.recordedCalls() == ["start"])

        // One missed check is not a lost runtime: the check runs over XPC and the
        // first one after a wake can miss its deadline with Xray alive.
        backend.setRuntimeActive(false)
        await waitUntil("the supervisor checks the runtime") { backend.inactiveRuntimeChecks() >= 1 }
        backend.setRuntimeActive(true)
        XCTAssert(backend.inactiveRuntimeChecks() == 1, "the runtime was checked \(backend.inactiveRuntimeChecks()) times while inactive")
        try await Task.sleep(nanoseconds: 200_000_000)
        let afterOneMissState = await provider.currentState()
        XCTAssert(stateLabels([afterOneMissState]) == ["connected"], "one missed check failed the session")
        XCTAssert(backend.recordedCalls() == ["start"])

        let failureReader = collectStates(from: provider.stateUpdates(), count: 3)
        backend.setRuntimeActive(false)
        let states = await failureReader.value
        XCTAssert(stateLabels(states) == ["connected", "failed", "idle"], "expected a lost runtime to disconnect after cleanup, got \(stateLabels(states))")

        // The teardown completes before the session becomes disconnected.
        await waitUntil("the backend teardown runs after a lost runtime") { backend.recordedCalls() == ["start", "stop"] }

        // Only once: the supervisor stops with the session it was watching.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssert(backend.recordedCalls() == ["start", "stop"])
    }

    func testProviderPublishesStartAndStopFailures() async throws {
        let startBackend = RecordingConnectionBackend()
        startBackend.startError = TestError.startFailed
        let startProvider = BackendConnectionProvider(mode: .systemProxy, backend: startBackend)
        await awaitInitialState(startProvider)
        let startReader = collectStates(from: startProvider.stateUpdates(), count: 5)

        do {
            try await startProvider.connect(try makeRequest())
            XCTFail("expected injected start failure")
        } catch TestError.startFailed {
            // Expected.
        }

        let startStates = await startReader.value
        XCTAssert(stateLabels(startStates) == ["idle", "preparing", "connecting", "failed", "idle"])
        guard case let .failed(failure) = startStates[3] else {
            XCTFail("expected failure diagnostics before returning to idle")
            return
        }
        XCTAssert(failure.summary == TestError.startFailed.localizedDescription)

        let stopBackend = RecordingConnectionBackend()
        let stopProvider = BackendConnectionProvider(mode: .tun, backend: stopBackend)
        await awaitInitialState(stopProvider)
        try await stopProvider.connect(try makeRequest())
        stopBackend.stopError = TestError.stopFailed
        let stopReader = collectStates(from: stopProvider.stateUpdates(), count: 3)

        do {
            try await stopProvider.disconnect()
            XCTFail("expected injected stop failure")
        } catch TestError.stopFailed {
            // Expected.
        }

        let stopStates = await stopReader.value
        XCTAssert(stateLabels(stopStates) == ["connected", "disconnecting", "failed"])
        guard case let .failed(failure) = stopStates.last else {
            XCTFail("expected failed terminal state")
            return
        }
        XCTAssert(failure.summary == TestError.stopFailed.localizedDescription)
    }

    func testFailedStartRestoresRemainingSettingsBeforeBecomingIdle() async throws {
        for restorationFails in [false, true] {
            let backend = RecordingConnectionBackend()
            let provider = BackendConnectionProvider(mode: .systemProxy, backend: backend)
            await awaitInitialState(provider)
            backend.startError = TestError.startFailed
            backend.hasRestorableStateValue = true
            backend.restoreError = restorationFails ? TestError.stopFailed : nil
            await backend.restoreGate.enableBlocking()
            let task = Task { try await provider.connect(try makeRequest()) }
            await backend.restoreGate.waitUntilEntered()
            let restoringState = await provider.currentState()
            XCTAssertEqual(restoringState, .connecting, "Do not enable a retry while cleanup is still running")
            await backend.restoreGate.open()
            do {
                try await task.value
                XCTFail("Expected injected failure")
            } catch TestError.startFailed {}
            XCTAssertEqual(backend.recordedCalls(), ["start", "restore"])
            let state = await provider.currentState()
            if restorationFails {
                guard case let .failed(failure) = state else { XCTFail("Cleanup failure must remain actionable"); continue }
                XCTAssertEqual(failure.summary, TestError.startFailed.localizedDescription)
                XCTAssertTrue(failure.details?.contains(TestError.stopFailed.localizedDescription) == true)
                XCTAssertTrue(ConnectionPresentation(state: state, hasConfiguration: true).canDisconnect)
            } else {
                XCTAssertEqual(state, .idle)
            }
        }
    }

    func testFailedPreflightDoesNotBlindlyStopAnExistingRuntime() async throws {
        let backend = RecordingConnectionBackend()
        let provider = BackendConnectionProvider(mode: .tun, backend: backend)
        await awaitInitialState(provider)
        backend.startError = XrayTunConnectionError.existingVPNDetected("utun5")
        backend.setRuntimeActive(true)
        do {
            try await provider.connect(try makeRequest())
            XCTFail("Expected conflicting VPN failure")
        } catch XrayTunConnectionError.existingVPNDetected {}
        let state = await provider.currentState()
        XCTAssertTrue(state.isTerminalFailure, "Do not claim disconnection while a runtime is still active")
        XCTAssertEqual(backend.recordedCalls(), ["start"], "A failed preflight must not invoke unscoped cleanup")
    }

    func testRuntimeLossWithFailedCleanupDoesNotClaimDisconnection() async throws {
        let backend = RecordingConnectionBackend()
        let provider = BackendConnectionProvider(mode: .systemProxy, backend: backend, supervisionInterval: 0.01)
        await awaitInitialState(provider)
        backend.setRuntimeActive(true)
        try await provider.connect(try makeRequest())
        backend.stopError = TestError.stopFailed
        backend.setRuntimeActive(false)
        await waitUntil("cleanup fails") { await provider.currentState().isTerminalFailure }
        let state = await provider.currentState()
        guard case let .failed(failure) = state else { return XCTFail("Expected cleanup failure") }
        XCTAssertEqual(failure.summary, "Xray stopped unexpectedly")
        XCTAssertTrue(failure.details?.contains(TestError.stopFailed.localizedDescription) == true)
        XCTAssertEqual(backend.recordedCalls(), ["start", "stop"])
    }

    func testProviderSerializesConcurrentConnects() async throws {
        let backend = RecordingConnectionBackend()
        await backend.startGate.enableBlocking()
        let provider = BackendConnectionProvider(mode: .tun, backend: backend)
        let request = try makeRequest()

        let first = Task { try await provider.connect(request) }
        await backend.startGate.waitUntilEntered()

        let second = Task { try await provider.connect(request) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssert(
            backend.recordedCalls() == ["start"],
            "second connect reached the backend before the first finished: \(backend.recordedCalls())"
        )

        await backend.startGate.open()
        try await first.value
        try await second.value
        // The first connect left the provider connected, so the queued second one
        // takes the reconnect branch — proving it observed the finished first op.
        XCTAssert(
            backend.recordedCalls() == ["start", "reconnect"],
            "unexpected call order: \(backend.recordedCalls())"
        )
    }

    func testDisconnectRunsAfterActiveConnect() async throws {
        let backend = RecordingConnectionBackend()
        await backend.startGate.enableBlocking()
        let provider = BackendConnectionProvider(mode: .systemProxy, backend: backend)

        let connectTask = Task { try await provider.connect(try makeRequest()) }
        await backend.startGate.waitUntilEntered()

        let disconnectTask = Task { try await provider.disconnect() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssert(
            backend.recordedCalls() == ["start"],
            "disconnect ran before the active connect finished: \(backend.recordedCalls())"
        )

        await backend.startGate.open()
        try await connectTask.value
        try await disconnectTask.value
        XCTAssert(
            backend.recordedCalls() == ["start", "stop"],
            "unexpected call order: \(backend.recordedCalls())"
        )
    }

    /// A connect still in its pre-flight has changed nothing, so a disconnect
    /// cancels it instead of waiting behind it; the connect ends idle, not failed,
    /// and the queued disconnect finds nothing to stop.
    func testDisconnectCancelsUncommittedConnect() async throws {
        let backend = RecordingConnectionBackend()
        backend.startObservesCancellation = true
        let provider = BackendConnectionProvider(mode: .systemProxy, backend: backend)
        await awaitInitialState(provider)

        let connectTask = Task { try await provider.connect(try makeRequest()) }
        await waitUntil("the connect reaches the backend") { !backend.recordedCalls().isEmpty }
        XCTAssert(backend.recordedCalls() == ["start"], "connect did not start")

        try await provider.disconnect()
        do {
            try await connectTask.value
            XCTFail("cancelled connect returned without an error")
        } catch is CancellationError {
        } catch {
            XCTFail("cancelled connect threw \(error) instead of CancellationError")
        }
        let finalState = await provider.currentState()
        XCTAssert(finalState == .idle, "cancelled connect did not end idle: \(finalState)")
        XCTAssert(
            backend.recordedCalls() == ["start"],
            "disconnect stopped a backend that never started: \(backend.recordedCalls())"
        )
    }

    func testDisconnectWaitsForStartupRestoration() async throws {
        let backend = RecordingConnectionBackend()
        backend.hasRestorableStateValue = true
        await backend.restoreGate.enableBlocking()
        let provider = BackendConnectionProvider(mode: .systemProxy, backend: backend)
        await backend.restoreGate.waitUntilEntered()

        let disconnectTask = Task { try await provider.disconnect() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssert(
            backend.recordedCalls() == ["restore"],
            "disconnect ran before startup restoration completed: \(backend.recordedCalls())"
        )

        await backend.restoreGate.open()
        try await disconnectTask.value
        // Restoration ends in .idle, so the queued disconnect is a no-op.
        XCTAssert(
            backend.recordedCalls() == ["restore"],
            "unexpected restoration cleanup calls: \(backend.recordedCalls())"
        )
    }

    func testTerminationCompletesOnlyAfterProviderDisconnect() async throws {
        let root = try makeIsolatedRoot("termination")
        defer { try? FileManager.default.removeItem(at: root) }
        let (viewModel, backend, store) = try await makeTerminationFixture(root: root)
        defer { store.deleteStoredDataForTesting() }

        await backend.stopGate.enableBlocking()
        let completed = Flag()
        viewModel.handleAppTermination { completed.set() }
        await backend.stopGate.waitUntilEntered()
        XCTAssert(!completed.isSet, "termination completed before the provider disconnected")

        await backend.stopGate.open()
        await waitUntil("termination completes after disconnect") { completed.isSet }
        XCTAssert(
            backend.recordedCalls() == ["start", "stop"],
            "unexpected termination calls: \(backend.recordedCalls())"
        )
    }

    /// A connected view model over an isolated store, for the termination checks.
    private func makeTerminationFixture(
        root: URL
    ) async throws -> (AppViewModel, RecordingConnectionBackend, ConfigurationStore) {
        let store = ConfigurationStore(
            fileManager: TempFileManager(root: root),
            keychainService: "dev.x.teleport.verify-connection-provider",
            keychainAccount: "app-snapshot",
            log: TeleportLog(directoryURL: root, fileName: "verify.log")
        )
        // Pre-seeding the isolated item stops AppViewModel's init from seeding the
        // bundled subscriptions and immediately fetching them over the network.
        try store.save(
            AppSnapshot(
                savedConnections: [],
                subscriptionSources: [],
                selectedConnectionID: nil,
                proxyEndpoint: .default
            )
        )

        let backend = RecordingConnectionBackend()
        let coordinator = BackendConnectionProvider(mode: .systemProxy, backend: backend)
        let provider = SystemProxyConnectionProvider(coordinator: coordinator)
        let viewModel = AppViewModel(
            parser: ConnectionLinkParser(),
            store: store,
            connectionProviderFactory: ConnectionProviderFactory(
                systemProxyProvider: { provider },
                tunProvider: { provider }
            ),
            subscriptionClient: SubscriptionClient(),
            healthProbeService: ConnectionHealthProbeService(),
            // Isolated, like the store: a check must not read or write the real
            // proxy snapshot, nor leave a launch popover in the real log.
            systemProxyService: SystemProxyService(
                fileManager: TempFileManager(root: root),
                log: TeleportLog(directoryURL: root, fileName: "verify.log")
            ),
            log: TeleportLog(directoryURL: root, fileName: "verify.log")
        )
        await awaitInitialState(coordinator)
        try await coordinator.connect(try makeRequest())
        return (viewModel, backend, store)
    }

    /// A teardown that never returns must not keep the app from quitting: the
    /// helper's lease and the next launch finish the cleanup.
    func testTerminationGivesUpOnAStuckTeardown() async throws {
        let root = try makeIsolatedRoot("termination-limit")
        defer { try? FileManager.default.removeItem(at: root) }
        let (viewModel, backend, store) = try await makeTerminationFixture(root: root)
        defer { store.deleteStoredDataForTesting() }
        await backend.stopGate.enableBlocking()
        let completed = Flag()
        viewModel.handleAppTermination(teardownLimit: .milliseconds(200)) { completed.set() }
        await backend.stopGate.waitUntilEntered()
        await waitUntil("termination gives up on the stuck teardown") { completed.isSet }
        await backend.stopGate.open()
    }

    /// Polls `condition` until it holds, and fails the run if it does not within
    /// `timeout`. The code under test signals nothing a check could await, so the
    /// checks poll; this keeps the polling and its limit in one place.
    private func waitUntil(
        _ expectation: String,
        timeout: Duration = .seconds(2),
        _ condition: @Sendable () async -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out waiting until \(expectation)")
    }

    /// The provider resolves its starting state as the first queued operation, so a
    /// test that subscribes to the stream must let that finish before asserting.
    private func awaitInitialState(_ provider: BackendConnectionProvider) async {
        await waitUntil("the provider resolves its initial state") {
            await provider.currentState() != .preparing
        }
    }

    private func makeRequest() throws -> ConnectionRequest {
        let configuration = try ConnectionLinkParser().parse(
            "vless://123e4567-e89b-12d3-a456-426614174000@example.com:443?security=tls&type=tcp&sni=example.com#Provider"
        )
        return ConnectionRequest(
            defaultConnection: RoutedConnection(id: UUID(), configuration: configuration),
            localProxy: .default,
            splitTunnelPolicy: SplitTunnelPolicy(rules: [], defaultAction: .proxy)
        )
    }

    private func collectStates(from stream: AsyncStream<ConnectionState>, count: Int) -> Task<[ConnectionState], Never> {
        Task {
            var states: [ConnectionState] = []
            for await state in stream {
                states.append(state)
                if states.count == count { break }
            }
            return states
        }
    }

    private func stateLabels(_ states: [ConnectionState]) -> [String] {
        states.map { state in
            switch state {
            case .idle: return "idle"
            case .preparing: return "preparing"
            case .awaitingUserApproval: return "awaitingUserApproval"
            case .connecting: return "connecting"
            case .connected: return "connected"
            case .disconnecting: return "disconnecting"
            case .failed: return "failed"
            }
        }
    }

    func testConnectionPresentationMapping() {
        XCTAssert(
            ConnectionPresentation(state: .idle, hasConfiguration: false)
                == ConnectionPresentation(connectionPhase: .unconfigured, proxyPhase: .disabled)
        )
        XCTAssert(
            ConnectionPresentation(state: .idle, hasConfiguration: true)
                == ConnectionPresentation(connectionPhase: .stopped, proxyPhase: .disabled)
        )
        XCTAssert(
            ConnectionPresentation(state: .preparing, hasConfiguration: true)
                == ConnectionPresentation(connectionPhase: .starting, proxyPhase: .enabling)
        )
        XCTAssert(
            ConnectionPresentation(state: .awaitingUserApproval, hasConfiguration: true)
                == ConnectionPresentation(connectionPhase: .starting, proxyPhase: .enabling)
        )
        XCTAssert(
            ConnectionPresentation(state: .connecting, hasConfiguration: true)
                == ConnectionPresentation(connectionPhase: .starting, proxyPhase: .enabling)
        )
        XCTAssert(
            ConnectionPresentation(
                state: .connected(.init(id: UUID(), mode: .tun, connectedAt: Date())),
                hasConfiguration: true
            ) == ConnectionPresentation(connectionPhase: .running, proxyPhase: .enabled)
        )
        XCTAssert(
            ConnectionPresentation(state: .disconnecting, hasConfiguration: true)
                == ConnectionPresentation(connectionPhase: .stopping, proxyPhase: .disabling)
        )
        let failedPresentation = ConnectionPresentation(
            state: .failed(.init(summary: "failed", details: nil)),
            hasConfiguration: true
        )
        XCTAssert(failedPresentation == ConnectionPresentation(connectionPhase: .failed, proxyPhase: .failed))
        XCTAssert(failedPresentation.canChangeSelection, "failed state must preserve selection changes")
    }

    private enum TestError: LocalizedError {
        case startFailed
        case stopFailed

        var errorDescription: String? {
            switch self {
            case .startFailed: return "Injected start failure"
            case .stopFailed: return "Injected stop failure"
            }
        }
    }

    /// Async gate used instead of a DispatchSemaphore: blocking a cooperative
    /// thread inside an async backend call would stall the concurrency pool.
    private actor Gate {
        private var shouldBlock = false
        private var hasEntered = false
        private var entered = XCTestExpectation(description: "Backend operation entered")
        private var continuations: [CheckedContinuation<Void, Never>] = []

        func enableBlocking() {
            precondition(continuations.isEmpty, "Finish the previous operation before rearming its gate")
            shouldBlock = true
            hasEntered = false
            entered = XCTestExpectation(description: "Backend operation entered")
        }

        func enter() async {
            guard shouldBlock else { return }
            hasEntered = true
            entered.fulfill()
            await withCheckedContinuation { continuations.append($0) }
        }

        func open() {
            shouldBlock = false
            let pending = continuations
            continuations.removeAll()
            pending.forEach { $0.resume() }
        }

        func waitUntilEntered(file: StaticString = #filePath, line: UInt = #line) async {
            guard !hasEntered else { return }
            let result = await XCTWaiter.fulfillment(of: [entered], timeout: 5)
            XCTAssertEqual(result, .completed, "Backend call did not start", file: file, line: line)
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private final class GuardTransport: TUNHelperTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var recordedCommands: [TUNHelperCommand] = []
        private var interfaces: [String?] = []
        private var releaseFails = false
        let releaseGate = Gate()
        let released = Flag()

        var commands: [TUNHelperCommand] { lock.withLock { recordedCommands } }
        var engagedInterfaces: [String?] { lock.withLock { interfaces } }

        func setReleaseFails(_ fails: Bool) { lock.withLock { releaseFails = fails } }

        func send(command: TUNHelperCommand, requestData: Data, timeout: TimeInterval) async throws -> Data {
            lock.withLock { recordedCommands.append(command) }
            let requestID: UUID
            switch command {
            case .engageLeakGuard:
                let request: TUNHelperRequestEnvelope<EngageLeakGuardRequest> = try TUNHelperCodec.decodeRequest(requestData)
                lock.withLock { interfaces.append(request.payload.tunnelInterfaceName) }
                requestID = request.requestID
            case .releaseLeakGuard:
                let request: TUNHelperRequestEnvelope<ReleaseLeakGuardRequest> = try TUNHelperCodec.decodeRequest(requestData)
                requestID = request.requestID
                await releaseGate.enter()
                if lock.withLock({ releaseFails }) { throw TestError.stopFailed }
                released.set()
            default:
                XCTFail("Unexpected guard command: \(command)")
                throw TestError.startFailed
            }
            return try TUNHelperCodec.encodeResponse(TUNHelperResponseEnvelope(
                revision: TUNHelperProtocol.revision, requestID: requestID, sessionID: nil,
                payload: LeakGuardResponse(isEngaged: command == .engageLeakGuard), failure: nil))
        }

        func invalidate() {}
    }

    private final class RecordingConnectionBackend: ConnectionBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        private var connectionIDs: [UUID] = []
        var startError: Error?
        var failingConnectionID: UUID?
        var cancellableConnectionID: UUID?
        var stopError: Error?
        var restoreError: Error?
        var hasRestorableStateValue = false
        var hasActiveRuntimeSessionValue = false
        private var inactiveChecks = 0
        /// Stands in for a pre-flight that polls for cancellation.
        var startObservesCancellation = false
        var onCommittedStart: (@Sendable () async -> Void)?
        let startGate = Gate()
        let restoreGate = Gate()
        let stopGate = Gate()

        func hasRestorableState() -> Bool { hasRestorableStateValue }
        func hasActiveRuntimeSession() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if !hasActiveRuntimeSessionValue { inactiveChecks += 1 }
            return hasActiveRuntimeSessionValue
        }

        /// How many checks have found the runtime inactive.
        func inactiveRuntimeChecks() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return inactiveChecks
        }

        func setRuntimeActive(_ active: Bool) {
            lock.lock()
            hasActiveRuntimeSessionValue = active
            lock.unlock()
        }

        func restorePreviousState() async throws {
            record("restore")
            await restoreGate.enter()
            if let restoreError { throw restoreError }
        }

        func start(_ request: ConnectionRequest, reportPhase: @escaping @Sendable (ConnectionState) -> Void) async throws {
            record("start")
            recordConnectionID(request.defaultConnection.id)
            if request.defaultConnection.id == cancellableConnectionID {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                await startGate.enter()
                cancellableConnectionID = nil
                record("cancel")
                throw CancellationError()
            }
            if startObservesCancellation {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000)
                }
                throw CancellationError()
            }
            await startGate.enter()
            await onCommittedStart?()
            if let startError { throw startError }
            if request.defaultConnection.id == failingConnectionID { throw TestError.startFailed }
        }

        func reconnect(_ request: ConnectionRequest, reportPhase: @escaping @Sendable (ConnectionState) -> Void) async throws {
            record("reconnect")
            await stopGate.enter()
            try Task.checkCancellation()
            recordConnectionID(request.defaultConnection.id)
            await startGate.enter()
            if let startError { throw startError }
            if request.defaultConnection.id == failingConnectionID { throw TestError.startFailed }
        }

        func stop() async throws {
            record("stop")
            await stopGate.enter()
            if let stopError { throw stopError }
        }

        func recordedCalls() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }

        func requestedConnectionIDs() -> [UUID] {
            lock.lock()
            defer { lock.unlock() }
            return connectionIDs
        }

        func clearRecordedCalls() {
            lock.lock()
            calls.removeAll()
            connectionIDs.removeAll()
            lock.unlock()
        }

        private func recordConnectionID(_ id: UUID) {
            lock.lock()
            connectionIDs.append(id)
            lock.unlock()
        }

        private func record(_ call: String) {
            lock.lock()
            calls.append(call)
            lock.unlock()
        }
    }
}
