# Contributing to GameBridge

Contributions, bug reports, and game compatibility reports are welcome!

## Prerequisites
- Apple Silicon Mac (M1 / M2 / M3 / M4 / M5)
- macOS 14+ with Xcode / Swift toolchain installed

## Building & Testing

```sh
cd GameBridge

# Run the full Swift test suite (Core + UI model tests)
swift test --scratch-path /tmp/gamebridge-swift-build

# Build the release macOS app bundle
bash build.sh
```

## Reporting Game Compatibility
Use **Copy compatibility report** in the launch preview or the [diagnostic’s `--report` mode](GameBridge/COMPATIBILITY.md). Review the output before sharing. The preflight record contains the store ID and planned renderer. It cannot establish gameplay. Please keep full diagnostic dumps and launch logs private unless you have reviewed them.

For a play report, include the following details.

- Game edition, store ID, build, Mac chip, memory, macOS and GameBridge engine version.
- The last successful step and first failure, from installation and login through a playable scene, save, reload and exit. Distinguish single-player from online results.
- Resolution, preset, renderer, upscaling, generated frames, reproducible route and duration. Report average FPS, 1% lows, frame times and obvious glitches when available.
- For a proposed rule, compare the same scene with game-specific rules enabled and disabled. Include only reviewed, non-sensitive options. Avoid claims about other editions or operating systems without evidence.

See the [comparison and measurement plan](GameBridge/COMPETITOR-RESEARCH.md).

## Ground Rules
- Never commit Steam credentials (`config/`, `userdata/`, `ssfn*`), copyrighted game files, or machine-specific local paths.
- Keep PRs focused and include unit tests in `GameBridge/Tests/` for runtime or model changes.
