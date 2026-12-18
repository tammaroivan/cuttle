# Changelog

## [0.2.7] - 2026-12-18

### Fixed
- Pasting several times in quick succession could paste the unmasked text: the original came back on the clipboard before a busy app had read the masked copy. A paste while the masked copy is still on the clipboard now masks the original again and restarts the wait, which is now about a second. ⌥⌘V during that time pastes the original as intended.

## [0.2.6] - 2026-12-18

### Changed
- The toast now appears at the top centre of the screen, under the menu bar, instead of the top-right corner. It's wider, and a long summary wraps instead of being cut off.
- Examples in the README, the benchmark samples and code comments use only reserved fictional values (`example.com` emails, 555-01xx and ACMA test phone numbers).
- The README opens with a demo GIF.

## [0.2.5] - 2026-12-18

### Added
- The panel header shows the installed version. Click it for that version's release notes.

## [0.2.4] - 2026-12-18

### Fixed
- The update command copied from the panel now runs `brew update` first. Without it, brew could still think the installed version was the latest.

## [0.2.3] - 2026-12-18

### Fixed
- Folder and file names in paths (`Benchmarks/corpus`, `Sources/App/Keystrokes.swift`) are no longer masked as people's names, so pasting `git status` or a file list comes through intact.

### Changed
- App category is now Productivity instead of Developer Tools.

## [0.2.2] - 2026-12-18

### Added
- **Update check.** Once a day Cuttle asks GitHub for the latest release. When there's a newer one, the menu bar icon gets a dot and the panel shows it, with the `brew upgrade` command for Homebrew installs or a download link otherwise. It's the only network request Cuttle makes; turn it off under Options.

## [0.2.1] - 2026-12-18

### Changed
- Plainer wording in the panel: "placeholders" instead of "tokens", "Understand code and logs" instead of "Mask by field name", and a clearer browser-permission prompt.
- The Accessibility warning only suggests removing and re-adding Cuttle when its switch is already on, since signed updates keep the permission.
- Homebrew cask updated for Homebrew 7 (`postflight_steps`, new macOS requirement syntax).

## [0.2.0] - 2026-12-18

### Added
- **Field-aware masking.** Values are masked by the key, header or URL part they sit in, not only by what they look like: JSON (including JSON escaped inside log lines), JS objects, Python and Ruby reprs, logfmt, query strings, `.env`, YAML and Kubernetes env lists, HTTP headers (`Authorization` keeps its scheme, `Cookie`, `X-Api-Key`), `curl -u`, connection strings (Postgres, MySQL, MongoDB, Redis, AMQP, JDBC, ADO.NET, Sentry DSNs), private key blocks, home directories in stack traces, REST paths, access logs and SQL `INSERT` columns. Parent objects give context, so `{"customer": {"id": 48213}}` masks the ID and `{"items": [{"name": "Standard plan"}]}` doesn't.
- New kinds: `USER` (usernames and user IDs) and `DOB`.
- More secret formats: Stripe, GitLab, npm, Google API keys, Hugging Face, AWS `ASIA` keys.
- **Toast** in the top-right corner after each masked paste ("Masked 2 NAME, 1 EMAIL") with **Undo**.
- **⌥⌘V** pastes the original clipboard once.
- **Unmask on copy** in target apps and sites, including the ChatGPT and Claude desktop apps. HTML on the clipboard is rewritten too.
- `cuttle-bench` and an annotated sample corpus; results published in `docs/ACCURACY.md`.
- Unit tests, CI, universal builds, hardened runtime, app icon.
- Releases signed with a self-signed certificate (`scripts/make-signing-cert.sh`), so the Accessibility grant survives updates. A Homebrew cask in `tammaroivan/homebrew-tap` clears the quarantine flag; the README covers opening a manual download.

### Changed
- Split into a Swift package: `CuttleCore` (detection, no AppKit), the `Cuttle` app and `cuttle-bench`.
- The panel is a popover under the menu bar icon. It scrolls when taller than the screen, keeps one section (Options or Custom terms) open at a time and opens folded. The "Try it" box is gone; the toast shows what each real paste masked.
- Ardia added to the supported browsers.
- Reading a browser tab's URL runs in the background with a 1.5 s limit, so a hung browser can't freeze typing.
- ⌘V and ⌘Z are recognised on keyboard layouts that switch to QWERTY while ⌘ is held (Dvorak – QWERTY ⌘ and others).
- Cuttle's own clipboard writes are marked as transient (nspasteboard.org), so clipboard managers skip the masked copy.
- Accessibility access is checked every 2 seconds. If it's removed, the icon shows the ⚠︎ shield and Cuttle picks up again once it's granted.
- The icon and panel show when another app's Secure Input stops Cuttle from seeing ⌘V.

## [0.1.0]

- First prototype: ⌘V interception for chosen apps and browser tabs, regex/NLTagger/NSDataDetector detection, stable session tokens, manual unmask.
