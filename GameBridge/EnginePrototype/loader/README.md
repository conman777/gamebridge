# ARM64 platform fixture

This is the platform prerequisite for an independent Wine/FEX engine. It is **not yet a Wine loader, an Intel executable loader, or a CS2 runtime**. It only runs its own ARM64 code. All outputs stay under `work/gamebridge-arm64-investigation/loader/`.

## Observed September 12, 2026

- The ad-hoc signed bundle self-spawns successfully as ARM64, with `sysctl.proc_translated=0` and 16,384-byte process pages. SIP is enabled.
- Setting the 4 KB spawn attribute succeeds, but `posix_spawn` returns 88 (`EBADMACHO`, malformed Mach-O) before the child starts. Low-address, TSO and x18 tests are consequently **unverified**, not failed functional tests.
- A variant without chained fixups has the same outcome. A 4 KB segment-aligned variant is killed before reaching its entry point. Neither establishes the cause of the main launch rejection.
- Two valid code-signing identities were reported locally. No provisioning profiles existed in the two standard directories checked. Identity names, account details and private keys were not read into the report.
- An inherited ignored SIGCHLD disposition is reset and passes a baseline test. A plain entitlement plist cannot be used as a provisioning profile and is rejected before modifying the generated executable.

The missing entitlement-bearing profile prevents a properly provisioned comparison. **Error 88 alone does not prove that provisioning is the only issue.** The installed Xcode toolchain also capped the earlier requested large PAGEZERO at 4 GB; this fixture uses the ordinary 4 GB reservation plus the layout-emulation linker flag. A successful future low-address test would validate the fixture's actual reservation behavior, not every Wine mapping requirement.

Evidence: `adhoc/build.json`, `adhoc/platform-tests.json`, `adhoc/negative-tests.json` and `format-comparison.json` under the output directory. `platform_gate_passed` is false. Earlier external-parent and layout probes are retained as historical evidence; the current bundle self-spawns so parent and child use the same signing configuration.

## Build and run the baseline

From the workspace root:

```sh
python3 GameBridge/EnginePrototype/loader/build.py
python3 GameBridge/EnginePrototype/loader/run-tests.py
```

The runner intentionally exits nonzero while any required gate is unmet. It may require execution outside a restrictive development sandbox for the read-only architecture query; it never changes SIP or other system protections. File Provider sometimes attaches Finder metadata to generated app bundles: build and test remove only those signature-invalid attributes from this fixture before strict signature verification.

## Prepare a provisioned comparison

### Free Personal Team attempt — September 14, 2026

The user authorized trying their existing Xcode account. Its saved provisioning metadata confirms a free Personal Team. The Xcode GUI could not open through Computer Use: LaunchServices returned `kLSIncompatibleApplicationVersionErr`, despite the installed app reporting minimum macOS 26.2 and this Mac running 27.0. Command-line Xcode 26.6 remained usable.

An automatic signing build with the existing Personal Team, `Apple Development`, and `-allowProvisioningUpdates` exited 65. Xcode reported:

> Entitlement com.apple.developer.cross-architecture-support-unmanaged not found and could not be included in profile.

A standard free development profile was obtained for this exact prototype, expiring September 21. Decoding it confirmed that neither cross-architecture entitlement was granted. No restricted runtime or game test ran. This establishes failure of this installed Xcode/free-account provisioning route; it does not establish that a paid account works, or whether the rejection originated from local capability validation versus Apple's service. Do not remove the required entitlement to make a build appear successful. A usable Apple-issued profile or a supported provisioning route is still needed before the restricted-mode comparison.

The initial command also requested device registration and was rejected before execution by automatic approval review. The narrower command omitted `-allowProvisioningDeviceRegistration` and was approved/executed. Device registration was not authorized as part of that narrower attempt. Evidence: `work/gamebridge-arm64-investigation/loader/free-account-result.json` and the adjacent `xcode-personal-build.log`.

### Prepared project and manual profile route

`ARM64Prototype.xcodeproj` is a dedicated free-account signing experiment using the existing fixture sources. It requests only the unmanaged cross-architecture entitlement, leaves the development team unset, and uses automatic signing. Its shared scheme passes `--4k` to the fixture without a debugger. An unsigned command-line Xcode build has passed. The subsequent September 14 command-line attempt selected the saved Personal Team and requested provisioning updates, with the failure described above. The XML entitlement file is a request, not a grant.

To perform the account-dependent test, open this project in Xcode, select the user's Personal Team under Signing & Capabilities, and inspect whether Xcode can obtain a matching development profile. Record any rejection verbatim. Do not treat a compiled app or an ad-hoc signature as success. Computer Use was not approved to control Xcode in this session, so that live account step remains unperformed; the command-line check only compiled the isolated sources with signing disabled.

The required capability is described in the [Wine developer announcement and follow-up](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/thread/CKG5CEN2BE5VRXZ7O7NX4YUSBH3247WH/). Availability for this developer account has not been established.

The user confirms they do not have a paid developer membership. Do not assume a purchase is required or that it would fix the loader. The announcement describes an unmanaged entitlement for free accounts, but the September 8 replies report failure obtaining it. A local read-only check found no cross-architecture entry in Xcode's bundled `DVTPortalCachedPortalCapabilities.json` or the macOS SDK's `Entitlements.plist`; those static catalogs do not prove what Apple's account service will grant. [Apple documents free Personal Team provisioning through Xcode](https://developer.apple.com/help/account/basics/about-your-developer-account), but does not establish support for this particular capability there. The September 14 account-authorized provisioning attempt is recorded above. It returned a normal profile without the required entitlement; the existing format error remains independently unresolved.

Obtain a macOS development provisioning profile for the explicit App ID `local.gamebridge.arm64prototype`, granting either `com.apple.developer.cross-architecture-support` or `com.apple.developer.cross-architecture-support-unmanaged`, and including this Mac where required by the profile. Use a matching Apple development signing identity. Do not substitute the generated `requested-entitlements.plist` for Apple's profile.

```sh
python3 GameBridge/EnginePrototype/loader/build.py --profile /absolute/path/profile.provisionprofile --identity MATCHING_CERTIFICATE_SHA1
python3 GameBridge/EnginePrototype/loader/run-tests.py --mode provisioned
```

The build checks decoded profile expiry, explicit application identifier and granted capability, embeds the profile, signs with the supplied identity and verifies the bundle signature. It does not independently prove certificate/profile pairing, device authorization or Apple's acceptance of the capability. Those remain part of the OS execution gate. No account login, profile registration or certificate creation has been performed.

## Required execution evidence

The runner requires native baseline identity, a successful 4 KB child, a read/write mapping at `0x7ffe0000`, successful TSO enable/restore, x18 mode entry/exit, a provisioned build, SIP enabled and successful child completion. Missing stages cannot count as a pass. Child supervision is bounded; wait failures never trigger a signal to a potentially reused PID.

Even passing these checks would establish only platform API behavior. Executing generated Intel translations, TSO ordering semantics, exception handling, thread inheritance, actual Windows binaries and all Wine/FEX/Metal integration remain separate tests. The FEX Darwin helper in the sibling directory is an independently tested component and is not loaded by this fixture.
