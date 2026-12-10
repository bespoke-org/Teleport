# macOS network signals and leak protection

The current root-Xray backend creates its own utun and half-default routes. macOS does not own this as a VPN session. `pf` sees packets, not “traffic required for the system Wi-Fi login”. A redirect can go to an arbitrary host; allowing Apple IPs, browsers or port 443 is not a substitute for that distinction. The current rules also allow DNS to any resolver and all root processes during a session. The helper lease is crash cleanup, not a connectivity signal.

## Which component knows the answer?

| Question | Source | Not evidence of |
| --- | --- | --- |
| Did a network path change? | `NWPathMonitor.pathUpdateHandler` | Successful login or a usable Xray transport. |
| Which physical interface/gateway is primary? | SystemConfiguration dynamic store, `State:/Network/Global/IPv4` | An unrestricted network. |
| Is macOS checking Wi-Fi or asking for sign-in? | Current backend: subscribe to `State:/Network/Interface/…/CaptiveNetwork` and reread it with the primary interface. | A stable public schema. An absent/unrecognised record means **no known hold**, not proof of Internet access. |
| Did the machine sleep/wake? | `NSWorkspace` sleep/wake notifications | An actual change of gateway. |
| Is protection requested? | User intent and guard setting | Something network observations may revoke. |

Use the system observations without probing a website, scraping logs, collecting SSIDs, following portal URLs, or telling macOS that authentication succeeded. `CNSetSupportedSSIDs` registers the app as an authentication handler and can suppress the native sheet; Teleport is not that handler. A failed connection to one proxy is not evidence of a portal.

## Backend decision: no paid developer membership required

Keep the existing helper/utun backend and its optional pf guard as the supported TUN path. An ad-hoc build must be able to use the same captive-login handling without a Team ID or provisioning profile. The system observations above can pause routing, but do not authorize weakening the guard. If login is blocked by the guard, the user can explicitly disconnect; that lets **all applications**, not just the login sheet, use the network directly.

A custom `NEPacketTunnelProvider` could use `NEVPNProtocol.includeAllNetworks`, whose system exclusions cover captive login. Shipping that provider requires the Network Extension entitlement and provisioning through the paid Apple Developer Program; ad-hoc signing and administrator approval cannot grant it. This is not a migration target or prerequisite for this fix.

**Acceptance on real hardware:** with an ad-hoc build, join a previously unauthenticated Wi-Fi network while idle, connecting and connected. With the guard off, verify the native sheet, multi-host redirects, completion and resume. With the guard on, verify unrelated traffic cannot bypass it (both IP families), and that only explicit disconnection releases protection for login. Verify that finishing login after an explicit disconnect does not reconnect Teleport. Repeat after wake and a Wi-Fi/USB handover, and verify routes, DNS and proxy settings after exit.
