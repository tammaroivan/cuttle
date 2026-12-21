# Changelog

## [Unreleased]

### Added
- **Name model.** On macOS 14 and later, names in prose are found by a small on-device model (1.5 MB, built on the language model that ships with macOS) instead of Apple's `NLTagger`. On everyday chats, emails, notes and real issue threads it catches 90–95% of values, up from about 62%, with fewer wrong masks. Text is read when it's copied, so pasting stays instant. See [docs/NAME-MODEL.md](docs/NAME-MODEL.md).
- `@handles`, and the speakers in pasted chats and review threads (`[19:03] sage_dev:`, `**ana-petrova** replied`), are masked as usernames.
- Nightly builds: pre-releases tagged `nightly-…`, published on demand with `scripts/nightly.sh` or from the Actions tab, for trying changes before a release. Settings shows "nightly" and the build date next to the version, and **Include nightly builds** (under Check for updates, off by default) offers new nightlies as updates.
- Record numbers with a letter prefix (`MRN-00482913`, `EMP204518`) are masked as IDs. Invoice, order and serial numbers aren't.
- **A new Masking tab.** A **Try it** box at the top shows what an AI app would get for any text, with your settings, as you type. Each kind has an example of what it catches, and some can be narrowed: first names on their own, @handles and chat speakers, account names and IDs, government IDs, record and employee numbers, and private network addresses each have their own checkbox. Everything is still masked by default. A status line shows whether names come from the on-device model, and **Keep email domains** and **Understand code and logs** (now **Read labels in code and logs**) moved here from Advanced.

### Fixed
- A first name used in an email address (`sarah.connor@…`) no longer stops the same name being masked elsewhere in the text.
- Fewer false positives: dates in ISO form aren't read as phone numbers, networks like `192.168.56.0` aren't IPs, everyday words the dictionary doesn't list as names ("Grantor", "Notary") aren't names, and code such as `process.env.KEY` or `inv.customerName` isn't a secret or a name.

## [0.3.3] - 2026-12-21

### Changed
- Browsers are added by hand, like apps. The **Browsers** section lists only the browsers you added, with **Add** (any installed browser not added yet) and a remove button per row. A browser that isn't added pastes normally and Cuttle doesn't ask it for its tab. Browsers that can't report the open site are added as **All websites**.

## [0.3.2] - 2026-12-19

### Fixed
- The paste banner no longer flickers open and shut when hovered. Its window keeps one size and the banner grows inside it; only the banner itself takes clicks, so the space around it never blocks the app underneath.
- Fewer false positives in docs, READMEs and UI text:
  - A capitalised word that the same text also uses in lowercase ("Undo" and "undo", "Field" and "field") is no longer taken for a name.
  - Common product and tool names (Claude, Jira, Stripe, Zen…) are not taken for names either, and greetings are left out ("Hi Sarah" masks only "Sarah").
- `word:` in a sentence ("within a session: the same value") is no longer read as a field.
- `Authorization: Bearer …` masks only the credential instead of the rest of the line, and `Cookie:` with no value masks nothing.

### Added
- `swift run cuttle-bench --mask FILE` prints what Cuttle would paste for a file, and each replacement.

## [0.3.1] - 2026-12-19

### Changed
- **Apps & Sites** is split into Apps, Browsers and Websites. Every installed browser is listed with **Listed websites** or **All websites**, and its row says which websites it masks. Browsers that can't report the open site offer **All websites** or **Off**. The popover says "Masked on all websites" for a browser set that way.
- Chromium-based browsers Cuttle doesn't know by name (such as Helium) are recognised from their AppleScript support, so listed websites work in them too.

### Fixed
- Hovering the paste banner showed the list of masked values without making the banner taller, so the list spilled out of it.

## [0.3.0] - 2026-12-18

### Changed
- **Redesign.** The paste banner is now the main way to work with Cuttle, the menu bar popover is about the app or tab in front, and everything you set once moved to a Settings window (⌘,).
- **Paste banner** (replaces the toast): "3 values masked" with **Undo** and a five-second countdown ring around the Cuttle mark. Hover to hold it and see each placeholder next to the value it replaced, with **Never mask** per row. No banner when nothing was masked.
- **Popover**: the app or site in front with its status (masked, not masked, tab can't be read, paused) and a switch to add or remove it, then **Pause** (15 minutes, 1 hour, until tomorrow), **Unmask clipboard**, **Settings…** and **Quit**. The on/off switch is replaced by Pause; if Cuttle was switched off, it starts paused.
- **Menu bar icon**: solid where a paste would be masked, faded where it wouldn't or while paused.
- **Settings window** with toolbar tabs: General (version and update status, clipboard behaviour, launch at login), Apps & Sites (add a running app, any app from /Applications, or a website), Masking, Terms (Never mask and Always mask) and Advanced.
- Placeholders are forgotten at the end of the day by default. Settings has After 1 hour, At end of day and When Cuttle quits, replacing the Forget button.
- Unmask on copy is silent: no toast.
- Settings flags installed browsers whose tabs Cuttle can't read (Firefox, Zen, LibreWolf). Pastes there still go through as-is unless the browser is added as an app.

### Added
- ⌥⌘M adds the selected text to Always mask, for values Cuttle missed.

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
