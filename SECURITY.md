# Security

Cuttle sits between your clipboard and the apps you paste into, so bugs that leak data matter more than most.

## Reporting

For anything that could expose a user's data, such as an unmasked value getting through when it should have been masked by design, tokens or values being written anywhere, or a way for another process to read the token map, please report privately via [GitHub security advisories](https://github.com/tammaroivan/cuttle/security/advisories/new) rather than a public issue.

Ordinary detection misses (a format Cuttle doesn't recognise) are fine as public issues, **with fake values only**.

## What Cuttle does and doesn't promise

- No network access. The app makes no network requests.
- The token ↔ value map is kept in memory only. It is never written to disk, and it is cleared on quit or on **Forget tokens**.
- Settings (target apps, sites, custom terms) are stored in `~/Library/Preferences/com.ivantammaro.cuttle.plist`. Your **Always mask** terms live there in plain text.
- Masking is best effort. Detection is heuristic. See [docs/ACCURACY.md](docs/ACCURACY.md) for what it catches and misses, and don't treat Cuttle as the only control for regulated data.
