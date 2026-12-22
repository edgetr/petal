---
name: petal-release
description: >-
  Merges an open PR on edgetr/petal (squash and merge, branch cleanup) and runs Petal's
  macOS release flow: bumping macos/VERSION, writing macos/notes/<version>.md, updating
  site/vercel.json (/download/mac -> .dmg), tagging macos-v<version>, watching GitHub Actions
  build/sign/notarize/publish both Petal-<version>-macos.dmg and Petal-<version>-macos.zip +
  latest-macos.json, or backfilling a signed & notarized .dmg onto an existing release. Use
  only when the owner explicitly asks to merge and release Petal or attach a DMG to a release.
---

# Petal Release

Releases are outward-facing — every installed copy of Petal updates itself within hours via `latest-macos.json`, and `main` deploys `https://petal.codes` live. Only run this workflow when the owner explicitly asks to release (or explicitly asks to backfill a `.dmg` onto an existing release).

Read `docs/agents/repo.md` (Releases) before starting if any signing, trust, or workflow rule may have changed.

## Prerequisites

- Clean working tree (no unrelated staged or modified files).
- `gh` authenticated to `edgetr`, git authorship set to `78312456+edgetr@users.noreply.github.com`.
- Never rename `macos-v<version>` tags or `latest-macos.json` — installed Petals and `get.sh` depend on both.
- Never replace or remove `Petal-<version>-macos.zip` or `latest-macos.json` — auto-updates, `get.sh`, and `petal personal` unpack the zip, while `https://petal.codes/download/mac` serves `Petal-<version>-macos.dmg`.

## 1. Merge open PR (when releasing from a PR branch)

1. Check open PRs and CI status:
   ```bash
   gh pr list --state open
   gh pr checks <number>
   ```
   Wait for all required checks (`Build macOS`, `Vercel`) to pass. Never merge failing checks.
2. If the PR is a draft, mark it ready once pre-merge prerequisites (such as a backfilled `.dmg` asset, if `site/vercel.json` points at an existing release) are in place:
   ```bash
   gh pr ready <number>
   ```
3. Land with **Squash and merge** (never merge commit or rebase), switch back to `main`, pull, and clean up the branch:
   ```bash
   gh pr merge <number> --squash --delete-branch
   git checkout main
   git pull --ff-only
   ```
   `--delete-branch` deletes the branch on GitHub and locally. If the local branch is still there, compare `git rev-parse <branch>` with `gh pr view <number> --json headRefOid --jq .headRefOid`. When they match, delete it with `git branch -D <branch>` (after a squash merge `-d` refuses, because the branch's own commits aren't on `main`). When they don't, keep the branch and say so.
   If working in a git worktree for that branch, remove the worktree once merged.

## 2. Cut a new release (`macos-vX.Y.Z`)

1. Pick the next version `<v>` (from current `macos/VERSION`, e.g. `2.1.7` -> `2.1.8`).
2. Write `macos/notes/<v>.md`:
   - Written for the person, leading with what they can do now.
   - End the in-app What's New portion with:
     ```markdown
     <!-- Release page only: the app leaves out what follows. -->
     Petal needs macOS 26 or later. Signed with an Apple Developer ID certificate and notarized by Apple.
     ```
3. Update `macos/VERSION` to `<v>` (no trailing spaces, single line).
4. Point `/download/mac` in `site/vercel.json` at the new disk image:
   ```json
   { "source": "/download/mac", "destination": "https://github.com/edgetr/petal/releases/download/macos-v<v>/Petal-<v>-macos.dmg", "permanent": false }
   ```
   `.github/workflows/release-macos.yml` verifies this redirect matches `macos/VERSION` and refuses the tag otherwise.
5. Verify before committing:
   - Run `macos/checks/run.sh` (checks `UpdateTrust`, `WhatsNew`, `AgentSetup.earlierSkills`, docs formatting, and all pure Swift checks).
   - Check `git diff --cached --check`, confirm no secrets or unrelated files, and stage files by name (`macos/VERSION`, `macos/notes/<v>.md`, `site/vercel.json`, and any release-ready changes).
6. Commit to `main`, tag, and push:
   ```bash
   git commit -m "Release Petal <v>" -m "<short summary of why>"
   git tag "macos-v<v>"
   git push origin main "macos-v<v>"
   ```
7. Watch `.github/workflows/release-macos.yml` run for `macos-v<v>`:
   ```bash
   gh run list --workflow=release-macos.yml --limit 3
   gh run watch <run-id> --exit-status
   ```
   The workflow builds `Petal.app`, signs with Developer ID Application, notarizes and staples `Petal.app`, checks it against `UpdateTrust.swift`, zips `Petal-<v>-macos.zip` + writes `latest-macos.json`, runs `macos/dmg.sh` to build and sign `Petal-<v>-macos.dmg`, notarizes and staples the `.dmg`, publishes all three assets as the latest GitHub Release, and prunes releases older than the newest three (keeping their git tags).

## 3. Backfill a signed, notarized `.dmg` onto an existing release

Use this when attaching `Petal-<v>-macos.dmg` to an already-published `macos-v<v>` release without triggering app auto-updates (`latest-macos.json` and `Petal-<v>-macos.zip` stay untouched).

1. Download the exact released `Petal-<v>-macos.zip` and `latest-macos.json` from `macos-v<v>`, verify the zip's SHA-256 against `latest-macos.json`, and unpack `Petal.app` with `ditto -x -k`.
2. Verify the unpacked `Petal.app` signature, stapled ticket, and version:
   ```bash
   codesign --verify --deep --strict "$tmp/unpacked/Petal.app"
   xcrun stapler validate "$tmp/unpacked/Petal.app"
   /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$tmp/unpacked/Petal.app/Contents/Info.plist"
   ```
3. Package, sign, notarize, and staple the DMG using the local `petal` notarytool keychain profile (or `APPLE_NOTARY_KEY_PATH` + `APPLE_NOTARY_KEY_ID` + `APPLE_NOTARY_ISSUER_ID`):
   ```bash
   PETAL_APP="$tmp/unpacked/Petal.app" PETAL_NOTARIZE=1 macos/dmg.sh "$tmp/Petal-<v>-macos.dmg"
   ```
4. Mount the DMG read-only at a temporary mountpoint and verify layout and signatures:
   ```bash
   hdiutil attach -readonly -noverify -noautoopen -nobrowse -mountpoint "$tmp/mnt" "$tmp/Petal-<v>-macos.dmg"
   python3 macos/dmg-layout.py --verify "$tmp/mnt"
   codesign --verify --deep --strict "$tmp/mnt/Petal.app"
   hdiutil detach "$tmp/mnt"
   ```
5. Upload to the existing GitHub Release (use `--clobber` only if replacing a broken DMG):
   ```bash
   gh release upload "macos-v<v>" "$tmp/Petal-<v>-macos.dmg"
   ```

## 4. Post-release verification

Confirm all three assets are live and `petal.codes/download/mac` serves the `.dmg` cleanly:
```bash
gh release view "macos-v<v>" --json tagName,assets --jq '.assets[].name'
curl -sI https://petal.codes/download/mac | grep -iE '^HTTP/|^location:'
curl -fsSIL -o /dev/null -w '%{http_code} %{url_effective}\n' https://petal.codes/download/mac
```
Expected:
- Assets include `Petal-<v>-macos.dmg`, `Petal-<v>-macos.zip`, and `latest-macos.json`.
- `/download/mac` redirects (`307`/`308`) to `.../releases/download/macos-v<v>/Petal-<v>-macos.dmg` and resolves to `200`.
