# Changelog

Format is based on [_Keep a changelog_](https://keepachangelog.com) and uses
[_Semantic versioning_](https://semver.org).

## [0.6.0-rc.4] - 2026-11-28
### Features
- New app icon with selectable color palettes
- Add settings search and polish sidebar navigation (#57)
- Import subscription routing headers
- Redesign menu bar controls and quiet background refreshes
- Move menu connection control into header (#62)
- Add subscription-scoped Tunnel profiles and actionable helper errors
- Support balanced subscription profiles and live refresh
- Improve portal controls, subscription metadata, and connection recovery (#73)
- Refine Routing settings and anchored selection controls
- Refine Routing settings and anchored selection controls (#70)
- Expose routing and subscriptions through local MCP
- Add MCP batch routing checks and geodata workflows
- Support native Shadowsocks connections and subscriptions

### Bug fixes
- Prevent settings tests from hanging in CI
- Honor peer DNS in WireGuard outbounds
- Recreate Unreleased when bumping Xray
- Keep geodata failure summaries on one log line
- Prevent cross-line geodata diagnostic leaks (#64)
- Keep connection work responsive during menu tracking
- Reconcile owned recovery state when startup is already cancelled
- Keep connection work responsive during menu tracking (#67)
- Isolate profile geodata and retain bundled categories
- Isolate profile geodata and retain bundled categories (#68)
- Retain routed portal identity across subscription refreshes
- Retain routed portal identity across subscription refreshes (#69)
- Preserve deferred routing on unrelated profile edits
- Isolate DNS resolver groups by outbound identity
- Use blocking I/O for accepted MCP sockets
- Restore settings UI behavior and separate routing profile assignments (#80)
- Stabilize menu bar tint checks and MCP socket reads
- Highlight the status button when its popover opens
- Isolate Xray output capture and rotate logs during each run
- Coordinate raw log generations across overlapping probes
- Preserve WireGuard probe evidence and prune expired Xray logs first
- Cap retained Xray logs at seven archives
- Serialize TUN session replacement and cleanup (#87)

### Documentation
- Add before and after menu bar screenshots
- Remove stale architecture notes and unused screenshots

### Performance
- Animate the menu bar icon with Core Animation

### Testing
- Avoid IconServices lookup in removal alerts (#63)
- Await subscription routing live apply instead of sleeping
- Synchronize connection and routing checks with delivered state
- Await AppKit state changes without animation delays
- Gate committed reconnect scenarios before superseding them
- Synchronize lifecycle and UI waits with observed state (#72)
- Distinguish cached geodata from active runtime files
- Check stale runtime files independently of profile cache status
- Observe settings popover state instead of sleeping
- Wait for updated error text before dismissing details
- Traverse popover content for accessibility readiness
- Inspect hosted error content through popover decoration views
- Stabilize selection popover checks on macOS Intel (#75)
- Open General settings before measuring mode switch layout
- Exercise synthetic Xray restarts and runtime disk failure
- Cover truncated UTF-8 and log initialization failures
- Wait for search and removal UI state

### Build
- Update Xray to v26.10.31
- Update Xray to v26.11.9

## [0.6.0-rc.3] - 2026-11-08
### Features
- New app icon with selectable color palettes
- Add settings search and polish sidebar navigation (#57)
- Import subscription routing headers
- Redesign menu bar controls and quiet background refreshes
- Move menu connection control into header (#62)
- Add subscription-scoped Tunnel profiles and actionable helper errors
- Support balanced subscription profiles and live refresh
- Improve portal controls, subscription metadata, and connection recovery (#73)
- Refine Routing settings and anchored selection controls

### Bug fixes
- Prevent settings tests from hanging in CI
- Honor peer DNS in WireGuard outbounds
- Recreate Unreleased when bumping Xray
- Keep geodata failure summaries on one log line
- Prevent cross-line geodata diagnostic leaks (#64)
- Keep connection work responsive during menu tracking
- Reconcile owned recovery state when startup is already cancelled
- Isolate profile geodata and retain bundled categories
- Retain routed portal identity across subscription refreshes

### Documentation
- Add before and after menu bar screenshots

### Testing
- Avoid IconServices lookup in removal alerts (#63)
- Await subscription routing live apply instead of sleeping
- Synchronize connection and routing checks with delivered state
- Await AppKit state changes without animation delays
- Gate committed reconnect scenarios before superseding them
- Synchronize lifecycle and UI waits with observed state (#72)
- Distinguish cached geodata from active runtime files
- Check stale runtime files independently of profile cache status
- Observe settings popover state instead of sleeping
- Wait for updated error text before dismissing details
- Traverse popover content for accessibility readiness
- Inspect hosted error content through popover decoration views

## [0.6.0-rc.2] - 2026-11-07
### Features
- New app icon with selectable color palettes
- Add settings search and polish sidebar navigation (#57)
- Import subscription routing headers
- Redesign menu bar controls and quiet background refreshes
- Move menu connection control into header (#62)
- Add subscription-scoped Tunnel profiles and actionable helper errors

### Bug fixes
- Prevent settings tests from hanging in CI
- Honor peer DNS in WireGuard outbounds

### Documentation
- Add before and after menu bar screenshots

## [0.6.0] - 2026-11-06
### Features
- New app icon with selectable color palettes
- Add settings search and polish sidebar navigation (#57)
- Import subscription routing headers
- Redesign menu bar controls and quiet background refreshes
- Move menu connection control into header (#62)

### Bug fixes
- Prevent settings tests from hanging in CI
- Honor peer DNS in WireGuard outbounds

### Documentation
- Add before and after menu bar screenshots

## [0.6.0-rc.1] - 2026-11-06
### Features
- New app icon with selectable color palettes
- Add settings search and polish sidebar navigation (#57)
- Import subscription routing headers
- Redesign menu bar controls and quiet background refreshes

### Bug fixes
- Prevent settings tests from hanging in CI
- Honor peer DNS in WireGuard outbounds

### Documentation
- Add before and after menu bar screenshots

## [0.5.0] - 2026-10-31
### Features
- Reorganize settings navigation and preferences
- Redesign connection management as Portals
- Redesign Logs under Nerd Shit settings
- Simplify Geodata settings and cache source downloads
- Refine Split Routing rules and route preview
- Refine settings navigation and toolbar shortcuts
- Add native menu bar context menu
- Refine About links and Diagnostics settings
- Import WireGuard profiles from subscriptions

### Bug fixes
- Keep portal health labels concise and consistent
- Coordinate geodata updates and allow quit during uninstall
- Show connection failures beside the Portals power button
- Remove connect button from Portals page
- Keep settings navigation and glass toolbar controls stable
- Preload About metadata and retain its form

### Documentation
- Rely on CI checks instead of a local just test before a release
- Remove WireGuard subscription guide

### Build
- Set the app version to 0.5.0

## [0.4.0] - 2026-10-25
### Added
- Split tunneling: destination rules, geosite category rules, custom geosite/geoip sources, named profiles with a per-profile default action, and a rule tester that matches against geodata. A rule can name the connection its traffic leaves through, and a session dials every connection the active rules route through.
- WireGuard connections from `wireguard://` links and `[Interface]` files. Names routed to a peer are resolved through that peer's own DNS servers.
- Hysteria 2 connections from `hy2://` links and subscriptions, with obfuscation and port hopping.
- Subscriptions can carry standalone Xray JSON profiles (VLESS and Trojan) alongside URI lists.
- Saved connections can be renamed; the name survives subscription refreshes. A manually added connection's link or `[Interface]` text can be edited; it keeps its id and the split-tunnel rules that point at it.
- The server can be switched while connected or connecting.
- macOS 15 is supported.
- TUN mode routes IPv6 and DNS through the tunnel. IPv6 is only claimed when the uplink has global IPv6.
- Leak guard: pf rules keep traffic off the physical uplink while a TUN session is being rebuilt, after a wake or an uplink change. Settings has a switch for it; it is off by default.
- A TUN session is rebuilt when the machine wakes from sleep or the uplink changes, and torn down by the helper when its Xray exits.
- A log that outlives the session it describes, readable from the Nerd shit settings page.
- The menu shows when a connect is installing the helper.
- Plain-TLS links use a browser-like TLS fingerprint.
- `scripts/fetch-xray.sh` downloads the official Xray release for both architectures, checks each archive against the published digest and joins them with `lipo` into the bundled executable, which is compared with the pinned digest.
- Release builds of the app and the privileged helper are universal (arm64 and x86_64); Debug builds stay host-only. Intel Macs were previously unsupported.
- The privileged helper can be removed from Settings > General (disconnects first, one administrator prompt), or with `just uninstall-helper` / `scripts/uninstall.sh` when the app is already gone.

### Changed
- The bundled community subscription lists are no longer imported on first launch. The Connections settings page offers them, with a note on who runs those servers.
- The Team ID used for signing and for the app/helper signature checks comes from `Config/Local.xcconfig` instead of the project file and source.
- The app talks to the privileged helper over an authenticated launchd XPC Mach service with typed, size-bounded messages. The previous helper installation is removed with `just reset-legacy-privileged-helper`.
- Bundled Xray runtime updated to 26.10.21, as a universal (arm64 and x86_64) executable.
- The Xray executable is no longer kept in the repository. `just build` fetches it with `scripts/fetch-xray.sh` when it is missing or does not match the pin.
- A rebuilt helper is detected by its code-directory hash; a rebuild that only re-signs the helper no longer asks for an administrator password.
- The helper is installed before a connect changes anything else on the machine, and a failed install puts the previous installation back.
- The start script undoes its routes and stops Xray on any failure, including one `set -e` stops on.
- Xray owns DNS for the tunnel; QUIC is blocked in tunnel routing so domain rules see the name.
- Proxy mode gives Xray the same geodata TUN mode gets.
- Saved state: a snapshot this build cannot read is never overwritten, a save is never the only copy, and the snapshot and its backup copies are files encrypted with a key kept in the Keychain, so an update asks for the Keychain password once instead of once per copy.
- `just install` installs the Release build into /Applications, quitting and relaunching a running Teleport; `just build-release` only builds; `just coverage` reports line coverage of the tests. The checks run as XCTest bundles: `just test` runs all of them, `just test-case <Class>` one class.
- The connection mode formerly called VPN is called TUN in the UI and the docs.
- TUN mode works in ad hoc signed builds after an administrator approves the build; a changed build asks again.
- The menu bar popover no longer has the Connection and Actions headings or the Open Settings button.

### Fixed
- Health probes no longer report what they did not measure.
- Secrets are kept out of the log.
- The control log and the tunnel Xray log are read through the helper; the previous tunnel log is kept instead of truncated.
- Polling loops use a clock that stops during sleep; waits for `dscacheutil` and `route` are capped at 5 seconds.
- A disconnect or quit cancels a connect that has not touched the machine yet; a quit finishes after 20 seconds when teardown does not return.
- Only one deferred proxy restore runs at a time, with a pause after a failure.
- A session is marked lost only after two missed checks, and the log says what each miss saw.
- Helper script failures name the script, its exit status and its stderr.
- The Settings window takes focus when opened from the menu bar; split-tunnel rules can be reordered again; the About page's Xray version probe no longer blocks the window.
- System proxy settings are read through SystemConfiguration and written only when they change.
- Geodata is validated before it reaches the helper.
- Direct traffic no longer loops back into Xray (`routeOnly` sniffing).
- The About page shows both authors and no longer falls back to a stale version string.
- Hostnames with Cyrillic labels are shown decoded instead of as punycode.
- Credentials and names containing percent sequences are decoded the same way on every macOS version.
- UDP connections in TUN mode, WireGuard included: Xray 26.10.21 failed every UDP dial on macOS (XTLS/Xray-core#7228).

## [0.3.0] - 2026-05-10
### Added
- Added General settings for launch at login, subscription config ordering, menu bar picker latency display, and menu bar icon animation.
- Added latency-based ordering for subscription configs in Settings and the menu bar picker.
- Added a subtle animated menu bar icon with cached portal particle frames.
- Added app icon, helper version, copyright, and license information to the About settings page.

### Changed
- Reworked Settings to use a native macOS sidebar/form layout.
- Simplified Nerd Shit settings to focus on logs with direct refresh and copy actions.
- Improved Teleport mode labeling and disabled mode changes while a connection session is active.
- Updated bundled subscription defaults.

### Fixed
- Stabilized the menu bar connection picker during subscription and health updates.
- Avoided blocking the UI when switching Teleport modes while disconnected.
- Disabled subscription health-check actions while checks are queued or running.

## [0.2.0] - 2026-05-10
### Added
- VPN mode is now the default connection mode.
- Bundled subscription sources are seeded on first launch.

### Changed
- Privileged helper runtime state, VPN logs, and VPN config now live under a root-owned private helper directory.
- App configuration secrets are migrated from plaintext state to Keychain-backed storage.
- VPN logs are read through authenticated helper IPC instead of direct world-readable files.

### Fixed
- Hardened privileged helper request validation, peer authorization, process termination, and shell output handling.
- Verified privileged install artifacts before installing helper/Xray binaries as root.
- Rejected duplicate connection query parameters instead of crashing on malformed subscription links.
- Improved subscription list display and duplicate display-name handling.

## [0.1.0] - 2025-05-07
### Added
- Initial version
