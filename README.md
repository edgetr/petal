# Petal

**Sticky notes for your Mac that stay on what you're looking at, and can do things.** Stick one to a
sentence, a browser tab, a window, a file or a person you're chatting with, and it's there when you come
back. Write `@Petal` on a line and your own Claude Code or Codex does the rest.

**[Download](https://petal.codes)** · [Releases](https://github.com/edgetr/petal/releases)

Petal is a native app for macOS 26 and later. It is free and open source, with no accounts,
servers or analytics.
Downloads are signed with an Apple Developer ID and notarized by Apple, so they open without a
Gatekeeper warning.

## What it does

- **Petal Notes.** Your own writing on paper, stuck to places: a sentence, a browser tab, a window,
  an app, a file, a person you're chatting with, a Desktop, or the screen itself. Press ⌃⌥N for one on
  whatever is in front. Each note is a Markdown file and each notebook a folder. By default Petal uses
  iCloud Drive when available and saves locally on your Mac otherwise. The Petal Notes window holds
  them all, as a grid or a canvas.
- **Follow-ups from Sayzen.** Copy the open tasks you want in Sayzen and press ⌘V in a note.
  Each gets its own checkbox. Changes stay in Petal. Use Paste and Match Style (⌥⇧⌘V) to keep the original text.
- **Helpers in notes.** Write `@Petal` and what you want on a line, then press Return. It works in
  the background and the answer comes back as ink on the note. A note takes its instructions in
  plain words: "bring this back Friday", "check this every morning".
- **Petal's viewer.** Open a PDF, a Word document or a deck with your notes in the margin beside the
  passage they're about.
- **Petal AI.** ⌃⌥Space opens a chat with your own Claude Code or Codex, on your own plan (or your
  own API key). It sees what's in front of you and can use your apps for you with a pointer of its
  own (yours never moves). What changes something asks first: Allow, Always allow or Don't allow. Stop or Escape
  ends it.
- **The vault.** Logins, addresses, cards and API keys in your Keychain. Petal AI logs in, fills
  forms and checks out with them without ever seeing a password, a card number or a key. It asks
  before each login, unless you let it sign in for you. Your own
  agents in a terminal can use it too, once you allow them for a project (`petal run`).
- **Routines.** "Keep my Downloads tidy." Describe it once and Petal does it by itself. Files are
  moved, never deleted.
- **Yours to change.** Ask for a change to Petal itself. If a setting can't do it, the AI can change
  Petal's own code, and Petal keeps your change through every update.

Without Claude Code or Codex, everything that isn't AI still works.

## Install

Download **Petal for Mac** from [petal.codes](https://petal.codes), open the disk image, drag
`Petal.app` to Applications and open it.

Or install from Terminal:

```bash
curl -fsSL https://petal.codes/install.sh | bash
```

Petal asks for Accessibility (to keep notes on their windows and pages, and to use apps when you ask it
to) and, the first time it's needed, Screen Recording (for Petal AI to see a window). On macOS 27.3 or
later, Accessibility for Petal is under System & App Protection Override in Privacy & Security: add Petal with +, then choose Override System Protections.

Petal was a dock until version 3. If you had that one, the new one gives your Mac's own Dock back, as
it was, the first time it opens.

**Updates are automatic:** Petal checks [GitHub Releases](https://github.com/edgetr/petal/releases)
now and then. The mark in the menu bar turns blue when a new version is ready, and Petal restarts
when you say so.

## Customizing

The easy way is to ask the AI, or open Petal's settings (⌘,). Under the
hood, everything lives in `~/.config/petal/` and reloads when saved:

- **`settings.json`**: the settings.
- **`instructions.md`** (optional): your own standing instructions for the AI, added to every chat
  ("Always answer in Turkish", "I use Helium, not Chrome", …).

Any other AI session of yours (Claude Code or Codex in a terminal, T3 Code) can read and
write your notes too: Petal registers its tools and a skill with them.

## The `petal` command

```
petal get                 Petal's settings (with help) and where its files are
petal set <key> <value>   change a setting
petal ask | chat <text>   open the AI panel, or open it with <text> typed for you to send
petal doctor [--fix]      check Petal, and repair what it safely can
petal update              check for a new version
petal personal …          your own changes to Petal's code, kept through updates
petal run --key "<title>" -- <command…>
                          run a command with an API key from your vault, without showing it
```

`petal help` lists the rest.

## Privacy

Petal has no server and no analytics, and sends nothing anywhere by itself. What you ask the AI,
and what it looks at to answer, goes to it through your own Claude Code or Codex. What's in the
vault stays in your Keychain and is never shown to the AI, and apps you mark as private are never
looked into.

## Building from source

```bash
git clone https://github.com/edgetr/petal ~/petal
cd ~/petal
macos/build.sh        # makes macos/build/Petal.app
macos/checks/run.sh   # the checks
```

Swift Package Manager, no dependencies. `AGENTS.md` and `docs/agents/` describe how Petal is built and its rules.

### Releasing (maintainers)

Bump `macos/VERSION`, point `/download/mac` in `site/vercel.json` at the new version, write
`macos/notes/<version>.md` (it becomes What's New), commit, then tag `macos-v<version>` and push.
The release workflow builds `Petal-<version>-macos.dmg`, `Petal-<version>-macos.zip` and
`latest-macos.json`, which every installed Petal checks for updates.

## Troubleshooting

- **Something's off:** run `petal doctor`, or ask Petal AI to fix it.
- **AI features do nothing:** check that `claude -p hi` (or `codex`) works in Terminal, then
  Settings › Petal AI.

To remove Petal, quit it and move Petal.app to the Trash.

## Contributing and security

[`CONTRIBUTING.md`](CONTRIBUTING.md) says how to set up, and what a pull request needs. To report a
security problem privately, see [`SECURITY.md`](SECURITY.md), which also says what Petal keeps and where.

## Credits

Made by [Edgetr](https://edgetr.tech) in Istanbul, with Claude. It began as a dock, after an idea for an
AI-native one from Thariq. Claude is a trademark of Anthropic and Codex of OpenAI; Petal is not affiliated with
Anthropic, OpenAI or Apple.

MIT licensed.
