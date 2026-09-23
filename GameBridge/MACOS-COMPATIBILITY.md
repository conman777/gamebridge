# macOS compatibility and the engine transition

Reviewed September 12, 2026. macOS 28 support is an open product requirement, not a verified feature or a completed fix.

## Confirmed evidence

- This development Mac reports macOS27.0, build26A428. CS2 launch and earlier online play were observed on this Mac; persistent gameplay jitter remains unresolved.
- `file` identifies the built GameBridge UI executable as arm64. Both the configured Wine launcher and actual native Wine game host are x86_64. A native UI therefore does not remove the engine's Rosetta dependency.
- [Apple Support](https://support.apple.com/en-us/102527) states that general Rosetta availability continues through macOS27. Starting with macOS28, only certain older, unmaintained games that depend on Intel frameworks retain Rosetta functionality.
- [Apple's September 1 developer notice](https://developer.apple.com/news/?id=w5ngl9k2) confirms the end of general Intel-app support after macOS27 and recommends migrating app components to Apple silicon.
- The [pinned Wine package release](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.17) lists macOS Catalina and later as minimum requirements. That lower bound is not a macOS28 compatibility guarantee.

There is no verified evidence here that GameBridge's Wine, Windows Steam or CS2 qualifies for Apple's limited gaming exception. We must not rely on that exception in the product design. We have not run this engine on macOS28, so describing an observed macOS28 failure would also be inaccurate.

## Product implications

The current engine is a development dependency on Rosetta. Retain the native UI and explicit runtime selection, but require a separately verified engine before promising macOS28 support. A replacement Wine version is not sufficient evidence of compatibility by itself.

The leading research candidate is an arm64 native Wine host with FEX's x86/x64 translation modules and ARM64EC DXMT. A recent Wine developer demonstration makes this a concrete architectural route. Our independent implementation, Apple signing capability, CS2 compatibility and performance remain unverified. See [the September 12 investigation](ARM64-ENGINE-INVESTIGATION.md) for source evidence and local probes. Recompiling Wine or the launcher alone does not translate the existing Intel game and Steam binaries.

The user's constraints remain: no CrossOver, no UTM, original Steam and original CS2, official online connectivity, no authentication or anti-cheat bypass, and preserved game quality/resolution.

## Acceptance before claiming macOS28 support

1. Identify the exact OS build, Mac architecture, Wine core, instruction translator, renderer and bundled dependencies. Verify operation without relying on general-purpose Rosetta.
2. Pass loader, timing, threading, sockets and DirectX11/Metal rendering tests in an isolated environment. A `wine --version` response is only a runtime smoke check.
3. Launch genuine Steam/CS2 through the app on a real supported macOS28 environment. Verify correct game identity, graphics output, input, audio and recovery behavior.
4. Verify official online connectivity and measure frame pacing and networking during actual play, with the current quality settings preserved.
5. Record failures and limitations per tested engine/OS combination. Keep installed, launch-tested and gameplay-validated states distinct in the UI.

## Changes made now

The sidebar says Runtime detected instead of Engine available. The Engine page explicitly shows the current macOS version, Rosetta dependency and unestablished macOS28 support, with Apple's source linked. This is a compatibility disclosure; it does not block or alter the working macOS27 launch path, and does not claim to solve macOS28 support.
