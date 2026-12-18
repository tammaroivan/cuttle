# Contributing

Thanks for helping. Cuttle is small on purpose, so the bar for new dependencies is high (there are none today).

## Setup

```bash
swift build          # everything
swift test           # unit tests for CuttleCore
swift run cuttle-bench --verbose   # accuracy table, plus each sample with what got masked and why
./build.sh           # build/Cuttle.app
```

Detection is in `Sources/CuttleCore` and has no AppKit dependency, so most work never needs the app running.

## Reporting a miss

Open a *Missed (or wrongly masked) value* issue. **Never paste real personal data or real secrets**, not even "old" or "revoked" ones. Swap every value for a made-up one of the same shape and keep the keys and format exactly as they were. The format is what matters.

## Adding a benchmark sample

Samples live in `Benchmarks/corpus/*.txt`. The first line is `## Title`. Annotate values inline:

```
{"name": "{{NAME:mei chen}}", "service": "{{keep:checkout-service}}"}
```

- `{{KIND:value}}` must be masked. `KIND` is informational (`NAME`, `EMAIL`, `USER`, `SECRET`…).
- `{{keep:value}}` must not be masked. Use it for the near-misses that matter: service names, hostnames, enum values.

Then regenerate the published table and plain copies:

```bash
swift run cuttle-bench --markdown docs/ACCURACY.md --samples Benchmarks/samples
```

CI fails if overall recall drops below 90% or anything marked `keep` gets masked. A PR that adds a failing sample without a fix is still welcome: it documents a gap.

## Code style

- Prefer adding a key word to the lists in `FieldDetector.swift` over a new regex.
- Every new rule needs a unit test or a benchmark sample, ideally both, including a `keep` case showing what it must not catch.
- Keep comments to the *why*.

## Releases (maintainers)

Releases are signed with a self-signed certificate ("Cuttle Self-Signed") and are not notarised. The fixed signature means users keep their Accessibility grant across updates; the Homebrew cask clears the quarantine flag so Gatekeeper lets the app open.

One-time setup:
1. `scripts/make-signing-cert.sh` creates the certificate in your login keychain and prints the `gh secret set` commands for `SIGNING_P12` and `SIGNING_P12_PASSWORD`. Back up the `.p12`: a new certificate means every user grants Accessibility again.
2. Create the `tammaroivan/homebrew-tap` repo with a `Casks/` folder, and add a `HOMEBREW_TAP_TOKEN` secret (fine-grained token, contents: write on that repo only).

Each release:
1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` and add a `CHANGELOG.md` section.
2. Tag `vX.Y.Z` and push. `.github/workflows/release.yml` builds, signs, publishes the release and updates the cask in the tap.

Or locally: `scripts/release.sh`, then upload `build/Cuttle-X.Y.Z.zip` and copy `build/cuttle.rb` to the tap.

With a Developer ID later: `SIGN_ID="Developer ID Application: …" NOTARY_PROFILE=… scripts/release.sh` also notarises, and the cask's `postflight` block can go.
