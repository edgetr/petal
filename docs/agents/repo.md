Read this before changing the fleet, a dependency, the installer (`get.sh`), the icon, the files in `~/.config/petal/`, signing, the workflows or anything about a release.

# Petal: fleet, stack, layout and releases

## Fleet

Petal is developed, built and run on the owner's Mac (Gökay MacBook Pro), in `~/petal`. GitHub is the only way code moves between machines. T3 may list other linked environments; agents don't use them.

- **Where checkouts live:** every project directly in the home folder (`~/petal`, `~/edgetr`, …). Never in `~/Documents`: macOS keeps it from background jobs, so `tools/fleet` can't sync it.
- **Sync through GitHub:** `tools/fleet` keeps the owner's checkouts fast-forwarded to GitHub, at login and every 5 minutes, on each machine it is installed on (`tools/fleet install`, once per machine: launchd on macOS, a systemd user timer elsewhere). It fetches every `edgetr` checkout and fast-forwards it. It never pushes, and it leaves alone a branch that has diverged, a merge or rebase in progress, and a pull that would overwrite uncommitted changes. So work reaches another machine only once it is committed and pushed; `tools/fleet status` shows what's behind or ahead. Don't copy files between machines.
- **Per-machine setup** (T3 project icons, `~/.config/petal/`, `tools/fleet install`) isn't in the repository: change it on the machine.

## Stack

| Layer | Decision |
| --- | --- |
| AI | the user's own `claude` or `codex` CLI. Quick calls (routines' sorting and helpers in notes): `claude -p --model haiku --effort low`, or `codex exec --json --ephemeral --sandbox read-only` at low effort. Chat: stream-json Claude Code sessions, or `codex exec --json` resumed by thread id (without Full access in a scratch folder, `--sandbox workspace-write`), with Petal's MCP tools approved ahead (codex exec can't ask) |
| MCP | Petal itself: `Petal --mcp` speaks MCP on stdin and stdout; the tools are listed in `macos/Resources/mcp/tools.json` |
| Scripts | Bash (`get.sh`, `macos/build.sh`, `macos/checks/run.sh`, `tools/fleet`) and Python 3 standard library (`macos/Resources/personal/petal-personal`, run with the python3 of Apple's command line tools; `brand/icon.py`). Building Petal needs no Python |
| Website | static `site/` (no build step, self-hosted Geist), Vercel project `petal-dock` |
| App | Swift and SwiftUI with macOS's own Liquid Glass, macOS 26 and later, built with Swift Package Manager (`macos/`), no dependencies yet |
| Signing | paid Apple Developer Program account. Releases are signed with Edgetr's `Developer ID Application` certificate (`MACOS_SIGNING_P12`, `MACOS_SIGNING_PASSWORD`), hardened runtime with secure timestamp (`--options runtime --timestamp`), and notarized and stapled by Apple (`xcrun notarytool` + `xcrun stapler`; CI secrets `APPLE_NOTARY_KEY`, `APPLE_NOTARY_KEY_ID`, `APPLE_NOTARY_ISSUER_ID`, or `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_SPECIFIC_PASSWORD`), so downloads open cleanly without Gatekeeper's "Open Anyway" prompt and macOS keeps Accessibility and Screen Recording permissions across updates. During transition from the earlier self-made `"Petal (Edgetr)"` certificate (SHA-1 `29feb33bdddb5686cbc597ca9706b0b8a6f3b36d`, releases through 2.1.5), `UpdateTrust.swift`, `get.sh` and the release workflow accept both Developer ID Application (Team ID `8QV7CWRK4U` — confirm once the Developer ID cert is issued) and `"Petal (Edgetr)"`, so a bridge release signed with `"Petal (Edgetr)"` lets 2.1.3–2.1.5 auto-update before switching `MACOS_SIGNING_P12` to Developer ID (existing users re-grant TCC permissions once when crossing to Developer ID). `macos/build.sh` prefers `Developer ID Application`, falls back to `"Petal (Edgetr)"`, then ad hoc (`-`); `PETAL_NOTARIZE=1` notarizes and staples locally |
| Release | GitHub Actions with the workflow's own `GITHUB_TOKEN` only |

Add no Swift package and no other dependency without the owner. Python stays standard library.

## Architecture

- `brand/icon.py`: draws Petal's icon and writes every copy of it: the flat ones (`site/icon.svg`, the site's PNGs and `site/favicon.ico`) and the app icon (`brand/Petal.icon` for Icon Composer and Xcode, compiled to `brand/macos/Assets.car` and `Petal.icns`, with `brand/previews/` of every appearance). Change the icon there, never by hand; it needs Xcode.
- **User data:** `~/.config/petal/` holds `settings.json`, `instructions.md`, `dock.json` (the dock's apps and place), `memory.json` and `routines.json`, and `instructions.draft.md`: the notes typed in Settings, kept only while they and a change made elsewhere wait for the person to pick. Petal reloads them live. A new install starts with an empty dock and the offer to import macOS's. The dock's apps are `dock.json`'s `apps` (bundle identifiers such as `com.apple.Safari`, and `https://` addresses), changed by editing that file or with `petal_set_dock`. When the owner asks to change their dock, change these files (or use Petal's tools); Petal reloads them.
- **Install:** `get.sh` (served as https://petal.codes/install.sh) installs Petal.app from the newest `macos-v` release into /Applications, or `~/Applications` when that can't be written, once the download matches its checksum, satisfies Petal's maker signature (`UpdateTrust.swift`) and is the version its release names. Developer ID-signed and notarized releases open cleanly from a browser without Gatekeeper's "Open Anyway" prompt. Anywhere but on a Mac it says Petal is for the Mac and changes nothing.

## Releases

- **Releases:** bump `macos/VERSION`, tag `macos-vX.Y.Z` to match, push the tag. `.github/workflows/release-macos.yml` checks the tag against `macos/VERSION`, builds and signs `Petal.app`, notarizes and staples Developer ID builds before zipping `Petal-<v>-macos.zip` and writing `latest-macos.json`, and publishes the GitHub Release as the latest. A release also needs `/download/mac` in `site/vercel.json` pointed at its zip (the workflow refuses the tag otherwise), a build signed as installed Petals expect (the workflow checks it against `UpdateTrust.swift` after stapling, and publishes nothing it would refuse) and `macos/notes/<version>.md`, which becomes the release's text and What's New in the app: written for the person, by what they can do now first. A line `<!-- Release page only: the app leaves out what follows. -->` ends what the app shows; what only someone downloading needs (such as macOS 26 or later) goes after it. Only the newest three releases are kept: the workflow deletes older ones after publishing, and leaves their git tags (the personal source takes a version's source from its tag). Released Petals and `get.sh` find a release by the `macos-v` tag prefix and its `latest-macos.json`: never rename either. Every installed Petal updates itself within hours, so releasing is outward-facing: only when the owner says to.
