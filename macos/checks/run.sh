#!/usr/bin/env bash
# Runs Petal's pure Swift checks, compile-time type-boundary checks (Shielded, HistoryLine), personal-update check,
# and codebase-wide API/contract guardrails without running Petal, moving any window, or touching the Keychain:
#   macos/checks/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library -O -o "$out/check" Sources/Petal/WindowLayout.swift checks/WindowLayoutCheck.swift
"$out/check"
# The Mac's modes are gone: the default mode's apps become dock.json's, modes.json goes, no other file is written, a
# second launch changes nothing, and an unreadable modes.json gives an empty dock and is left alone.
swiftc -parse-as-library -O -o "$out/modes" Sources/Petal/ModesMigration.swift checks/ModesMigrationCheck.swift
"$out/modes"
# The settings, in one list: no key twice, every one with help and a default of its type, and every read of a setting
# in the sources naming one that's listed, as the type it is. The AI's tools (Resources/mcp/tools.json): valid, no name
# twice, each with a description and an input schema, and the same tools MCP.swift does.
swiftc -parse-as-library -O -o "$out/settings" Sources/Petal/Settings.swift checks/SettingsCheck.swift
"$out/settings" Resources/mcp/tools.json Sources/Petal
swiftc -parse-as-library -O -o "$out/look" Sources/Petal/LookSchedule.swift checks/LookScheduleCheck.swift
"$out/look"
# What's playing: a player playing shows before one paused (SignalRules).
swiftc -parse-as-library -O -o "$out/signals" Sources/Petal/SignalRules.swift checks/SignalRulesCheck.swift
"$out/signals"
# With windowCycling, clicking the app in front brings its next window forward, through every one of them and back,
# whatever order the app lists them in as they come forward; which running and lately used apps the dock lists, in which
# order; where a dragged app, folder or file can go and how that's saved; and windows kept clear of the dock, look after
# look, over 1500 generated runs (DockRules).
swiftc -parse-as-library -O -o "$out/dockrules" Sources/Petal/DockRules.swift checks/DockRulesCheck.swift
"$out/dockrules"
# The dock laid out as macOS's Dock (DockMetrics, DockLayout: sizes, places, shrinking to fit), and macOS's own Dock,
# hidden behind it, given the same apps, folders, order and size (DockMirror).
swiftc -parse-as-library -O -o "$out/dockmirror" Sources/Petal/DockMirror.swift Sources/Petal/DockMetrics.swift checks/DockMirrorCheck.swift
"$out/dockmirror"
# macOS's Dock: settings saved after Petal had already hidden it are never put back as the person's own, and a Dock
# left hidden by Petal with nothing saved is shown again by choosing macOS's Dock, restore-dock and doctor --fix
# (SystemDockRules).
swiftc -parse-as-library -O -o "$out/systemdock" Sources/Petal/SystemDockRules.swift checks/SystemDockRulesCheck.swift
"$out/systemdock"
# Magnification: the icon under the pointer grows by the amount set and stays under it, its neighbours ease aside
# without overlapping, the glass stretches with them, nothing grows past the room the panel keeps, and the zone the
# pointer counts as at the dock (MagnifyRules). `Petal --bench-dock` drives the real dock the same way.
swiftc -parse-as-library -O -o "$out/magnify" Sources/Petal/MagnifyRules.swift checks/MagnifyRulesCheck.swift
"$out/magnify"
# Petal's own files: an entry in dock.json's apps that isn't text never empties the dock, a file someone is
# editing that doesn't read as JSON yet keeps what was read before, and a change in settings.json that would let Petal
# AI do more isn't taken, while Petal runs or at launch, while one that lets it do less is (ConfigRules).
swiftc -parse-as-library -O -o "$out/configrules" Sources/Petal/ConfigRules.swift checks/ConfigRulesCheck.swift
"$out/configrules"
# Claude Code or Codex from claudePath or codexPath: run only when it's that app as its maker signed it, never a script
# or a program signed otherwise (MakerSigned, against throwaway copies; the real ones on this Mac when there are).
swiftc -parse-as-library -O -o "$out/makersigned" Sources/Petal/MakerSigned.swift checks/MakerSignedCheck.swift
"$out/makersigned"
# A page Petal AI made, as Open in Browser hands it over: text escaped with both quotes, and a copy with no script, no
# event handler, no javascript: address or refresh, and a strict Content Security Policy first (PageCopy).
swiftc -parse-as-library -O -o "$out/pagecopy" Sources/Petal/PageCopy.swift checks/PageCopyCheck.swift
"$out/pagecopy"
# A website shortcut's cached icon: an ask while it's being read waits for that read, so a cached icon is never
# fetched from the site again (SiteLoads).
swiftc -parse-as-library -O -o "$out/siteloads" Sources/Petal/SiteLoads.swift checks/SiteLoadsCheck.swift
"$out/siteloads"
# A stack's thumbnails: made once at a time, and made again when asked for after the cache let them go (ThumbnailCache).
swiftc -parse-as-library -O -o "$out/thumbnails" Sources/Petal/ThumbnailCache.swift checks/ThumbnailCacheCheck.swift
"$out/thumbnails"
swiftc -parse-as-library -O -o "$out/uimap" Sources/Petal/UIMap.swift Sources/Petal/UIOutline.swift checks/UIMapCheck.swift
"$out/uimap"
# A window's words for petal_look's text (WindowText): reading order, a page without its browser's toolbar, the cap
# and the next part, find, a secret hidden whole or in pieces, a password field left out.
swiftc -parse-as-library -O -o "$out/windowtext" Sources/Petal/UIMap.swift checks/WindowTextCheck.swift
"$out/windowtext"
swiftc -parse-as-library -O -o "$out/notes" Sources/Petal/NoteLayout.swift checks/NoteLayoutCheck.swift
"$out/notes"
# Petal Notes: the note file's round trip, iCloud's conflict copies, the ranked fallback of a note's places, the tabs
# on a window's edge, fading, and the room beside a window (no file, no window).
swiftc -parse-as-library -O -o "$out/papernotes" Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift checks/NotesCheck.swift
"$out/papernotes"
# The Petal Notes window, canvas, dock and people: the contract's fields, views, search, the grid and cover, Private
# notebooks, one person or none, the canvas's based write, the fan and a note dropped on an app (no file, no window).
swiftc -parse-as-library -O -o "$out/notelibrary" Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/NoteTasks.swift Sources/Petal/RunApps.swift Sources/Petal/ViewerFile.swift checks/NoteLibraryCheck.swift
"$out/notelibrary"
# A note's text in the editor and back: the same Markdown, line for line (AppKit, nothing shown).
swiftc -parse-as-library -O -o "$out/noterich" Sources/Petal/Screens.swift Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/UIMap.swift Sources/Petal/NoteShield.swift Sources/Petal/NoteHelp.swift Sources/Petal/NoteMentions.swift Sources/Petal/NoteEditor.swift Sources/Petal/NoteTasks.swift Sources/Petal/RunApps.swift Sources/Petal/ViewerFile.swift Sources/Petal/EditMenu.swift Sources/Petal/Scale.swift checks/NoteRichCheck.swift
"$out/noterich"
# Helpers in notes: what an @ line binds and asks, the helper's front matter (ink, steps, stamps, a watcher, a task, a
# chain) read back exactly, times and models in words, prices on a page, a notebook's memory, plain arithmetic,
# chained notes' loops and the person's checkouts (no window, no AI), and Open all never launching an app or a script.
swiftc -parse-as-library -O -o "$out/notehelp" Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/UIMap.swift Sources/Petal/NoteShield.swift Sources/Petal/NoteHelp.swift Sources/Petal/NoteTasks.swift Sources/Petal/RunApps.swift Sources/Petal/ViewerFile.swift checks/NoteHelpCheck.swift
"$out/notehelp"
# A chat that goes on: what changed in what it was told is said in its next message; something forgotten since starts a
# new session without it (no AI, no file).
swiftc -parse-as-library -O -o "$out/chatbrief" Sources/Petal/Local.swift Sources/Petal/ChatBrief.swift checks/ChatBriefCheck.swift
"$out/chatbrief"
# A click on a link in a note goes through NoteTasks alone: the editor and the paper never call NSWorkspace.shared.open.
if grep -n 'NSWorkspace.shared.open' Sources/Petal/NoteEditor.swift Sources/Petal/NoteViews.swift; then echo "A note's link opened outside NoteTasks"; exit 1; fi
echo "notes: a link in a note opens only through NoteTasks"
# The Shielded boundary is the compiler's: what a helper tells an AI can't be made from a raw string. Each of these
# must fail to compile (a raw string interpolated into a prompt, put into what a helper is told, or made Shielded
# outside NoteShield), and the shielded way must compile.
shielded=(Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/UIMap.swift Sources/Petal/NoteShield.swift Sources/Petal/NoteHelp.swift)
boundary() {
    printf '@main struct B { static func main() {\n let raw = String(CommandLine.arguments.count)\n %s\n } }\n' "$2" > "$out/boundary.swift"
    if swiftc -parse-as-library -o "$out/boundary" "${shielded[@]}" "$out/boundary.swift" >/dev/null 2>&1; then built=yes; else built=no; fi
    if [ "$built" != "$1" ]; then echo "Shielded boundary: expected compiling '$2' to be $1"; exit 1; fi
}
boundary no 'let p: Shielded = "ask: \(raw)"; print(p)'
boundary no 'let t = NoteHelp.Told(ask: raw); print(NoteHelp.brief(t))'
boundary no 'var t = NoteHelp.Told(); t.extra = raw; print(t)'
boundary no 'print(Shielded(verified: raw))'
boundary no 'print(NoteHelp.watchFind(raw))'
boundary no 'print(NoteHelp.system(NoteHelp.Told(), provider: raw, computerUse: false, brief: ""))'
boundary no 'print(NoteHelp.system(NoteHelp.Told(), provider: "Claude", computerUse: false, brief: "\(raw)"))'
boundary no 'var t = NoteHelp.Told(); t.place = raw; t.instructions = raw; print(NoteHelp.system(t, provider: "Claude", computerUse: false, brief: ""))'
boundary yes 'if let s = NoteShield.shield([raw], index: UIMap.SecretIndex([])) { let p: Shielded = "ask: \(s[0]) \(3)"; print(NoteHelp.brief(NoteHelp.Told(ask: p))) }'
echo "Shielded boundary: a raw string never makes a helper's prompt"
# What Petal AI did (ai-history.json): a line is Petal's own words, and whatever it names goes in only as a name
# (HistoryLine), redacted with the vault's index before it's kept (Assist.did, the one way in). The compiler's again:
# a raw string is not a line, and can't be put into one; the named way compiles and leaves a name out when it must.
history() {
    printf '@main struct H { static func main() {\n let raw = String(CommandLine.arguments.count)\n func did(_ line: HistoryLine) { print(line.text(nil), "|", line.text { _ in "(hidden)" }) }\n %s\n } }\n' "$2" > "$out/history.swift"
    if swiftc -parse-as-library -o "$out/history" Sources/Petal/HistoryLine.swift "$out/history.swift" >/dev/null 2>&1; then built=yes; else built=no; fi
    if [ "$built" != "$1" ]; then echo "History line: expected compiling '$2' to be $1"; exit 1; fi
}
history no 'did(raw)'
history no 'did("Quit \(raw)")'
history no 'let line: HistoryLine = "Closed “\(raw)”"; did(line)'
history no 'did("Quit " + raw)'
history yes 'did("Quit \(named: raw, else: "an app") and \(quoted: raw, else: "a window"), \(3) times")'
[ "$("$out/history")" = "Quit an app and a window, 3 times | Quit (hidden) and “(hidden)”, 3 times" ] || { echo "History line: a name left out, or redacted: $("$out/history")"; exit 1; }
echo "history: a raw string never makes a line of What Petal AI did"
# Petal Notes' files on throwaway folders in the temporary folder: saves that keep both, names from the disk, no
# writes through symbolic links, two notebooks' Todo.md, a renamed file's bookmark, the journal's launch recovery
# after a hang, and a cancelled tool write leaving nothing (never the Trash).
swiftc -parse-as-library -O -o "$out/notestore" Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/UIMap.swift Sources/Petal/NoteShield.swift Sources/Petal/NoteHelp.swift Sources/Petal/PaperNotes.swift Sources/Petal/NoteJournal.swift checks/NoteStoreCheck.swift
"$out/notestore"
# Selection changes never read text on the main thread: PDFKit's selection string isn't read anywhere in the viewer's
# views (the words come from ViewerText's read off it).
if grep -nE '(currentSelection|selection)[?]?\.(string|attributedString)' Sources/Petal/ViewerViews.swift; then
  echo "viewer: a selection's text read on the main thread (ViewerViews.swift)"; exit 1
fi
echo "viewer: no selection text read on the main thread"
# A passage for Petal AI follows petal_look's rule for selected text (UIMap.selectionHidden), and what the note tools
# tell an agent is redacted with the vault's index, or not told while the vault can't be read (NoteShield).
swiftc -parse-as-library -O -o "$out/noteselection" Sources/Petal/UIMap.swift Sources/Petal/NoteShield.swift Sources/Petal/NoteHelp.swift Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift checks/NoteSelectionCheck.swift
"$out/noteselection"
# Petal's viewer: a file anchor's page, slide and passage, the path an agent names (on throwaway folders in the
# temporary folder), the margin's layout, a preview cut into pages, copies' names and comments (no window, no PDF).
swiftc -parse-as-library -O -o "$out/viewer" Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/ViewerFile.swift checks/ViewerFileCheck.swift
"$out/viewer"
swiftc -parse-as-library -O -o "$out/background" Sources/Petal/Background.swift Sources/Petal/UIMap.swift checks/BackgroundCheck.swift
"$out/background"
# A hidden display for each Petal AI run: who gets one and who waits, sharing, release on every ending, the limit,
# where one goes, which displays are the person's, what a run leaves behind (RunDisplayPlan; no display is ever made).
swiftc -parse-as-library -O -o "$out/rundisplay" Sources/Petal/RunDisplayPlan.swift checks/RunDisplayCheck.swift
"$out/rundisplay"
# A run's own browser: the DevTools pipe's messages cut out whole and matched to their requests, which browser a run
# gets and what it's started with, a profile folder's name and what's swept after a crash, which addresses open, how a
# page reads to an AI (ids, caps, what's hidden, as petal_ui hides it), the vault's decisions fed with what the
# browser says of a page's frames, and what goes into a page going in as a value, never as code (RunBrowserPlan,
# RunBrowserScript; no browser is ever started: Petal --browser-check does that, headless).
swiftc -parse-as-library -O -o "$out/runbrowser" Sources/Petal/RunBrowserPlan.swift Sources/Petal/RunBrowserScript.swift Sources/Petal/RoutineRules.swift Sources/Petal/Vault.swift Sources/Petal/UIMap.swift checks/RunBrowserCheck.swift
"$out/runbrowser"
# A run's browser is never taken for one of the person's apps: nothing in the sources asks macOS for the running
# copies of an app by its id, or for every running app, but through the person's own lists (RunApps.swift's
# `persons(withBundleIdentifier:)` and `personsApplications`), apart from the places that mean every process: Petal's
# own copies (main, Doctor), macOS's Dock (NativeDock, Windows, MissionControl), the music players (Signals), the apps kept private
# (AssistMore), the events every app is listened to for (Windows), a bench, and the lists themselves.
perl -ne '
    next if $ARGV =~ m{/(RunApps|BrowserCheck|DisplayCheck|main|NativeDock|Signals|Windows|MissionControl|Doctor|AssistMore|Bench)\.swift$};
    if (/NSRunningApplication\.runningApplications\(withBundleIdentifier|NSWorkspace\.shared\.runningApplications/) { print "$ARGV:$.: asks for running apps without leaving out a run\x27s browser\n"; $bad = 1 }
    close ARGV if eof;
    END { exit($bad ? 1 : 0) }
' Sources/Petal/*.swift
echo "run browser: the dock, the tools and routines list only the person's own apps"
swiftc -parse-as-library -O -o "$out/vault" Sources/Petal/Vault.swift Sources/Petal/UIMap.swift checks/VaultCheck.swift
"$out/vault"
swiftc -parse-as-library -O -o "$out/agents" Sources/Petal/AgentAccess.swift Sources/Petal/AgentCallers.swift checks/AgentAccessCheck.swift
"$out/agents"
# The notes for the AI in the settings window: typing, changes made elsewhere, picks and late answers (no file).
swiftc -parse-as-library -O -o "$out/instructions" Sources/Petal/InstructionsState.swift checks/InstructionsCheck.swift
"$out/instructions"
swiftc -parse-as-library -O -o "$out/routinestop" Sources/Petal/RoutineStop.swift checks/RoutineStopCheck.swift
"$out/routinestop"
# Where routines may take files from and file them into: a folder's path as written, and where it really is once
# every link is followed, on throwaway folders in the temporary folder; the rule only answers, nothing moves.
swiftc -parse-as-library -O -o "$out/routinerules" Sources/Petal/RoutineRules.swift checks/RoutineRulesCheck.swift
"$out/routinerules"
# Which Petal processes are a dock: a benchmark, snapshot, the AI's tools or a command never count as a second one
# (PetalProcess; the Dock guard's shell test with pgrep and ps stood in for, never a real Petal).
swiftc -parse-as-library -O -o "$out/petalprocess" Sources/Petal/PetalProcess.swift checks/PetalProcessCheck.swift
"$out/petalprocess"
# UpdateTrust.swift: a downloaded Petal is installed only when it's signed as asked, whole. On tiny bundles the check
# makes and signs itself in the temporary folder. Then the three places that say whose signature that is (the app,
# get.sh, the release workflow) must say it in the same words: a release one of them refused would strand the others.
swiftc -parse-as-library -O -o "$out/updatetrust" Sources/Petal/UpdateTrust.swift checks/UpdateTrustCheck.swift
"$out/updatetrust"
maker=$(sed -n 's/^    static let maker = #"\(.*\)"#$/\1/p' Sources/Petal/UpdateTrust.swift)
[ -n "$maker" ] || { echo "update trust: couldn't read the maker's requirement from UpdateTrust.swift"; exit 1; }
grep -qF "MAKER='$maker'" ../get.sh || { echo "update trust: get.sh doesn't check the same signature as UpdateTrust.swift"; exit 1; }
grep -qF "MAKER: '$maker'" ../.github/workflows/release-macos.yml || { echo "update trust: the release workflow doesn't check the same signature as UpdateTrust.swift"; exit 1; }
echo "update trust: the app, get.sh and the release workflow ask for the same signature"
# WhatsNew.swift: after an update What's New opens once, with each version missed since the last one Petal ran as,
# never on a first install; and every notes file in macos/notes leaves its release-page-only lines out of the app.
swiftc -parse-as-library -O -o "$out/whatsnew" Sources/Petal/UpdateTrust.swift Sources/Petal/WhatsNew.swift checks/WhatsNewCheck.swift
"$out/whatsnew" notes
grep -q 'cp "$ROOT"/macos/notes/\*.md "$APP/Contents/Resources/notes/"' build.sh \
    || { echo "what's new: build.sh doesn't put the notes in the app"; exit 1; }
# AgentSetup.swift: turning other AI agents off takes back only Petal's own skill copy, command link and MCP
# registration (on throwaway folders: links never followed); DockImport.swift: importing macOS's Dock replaces only on
# the first setup and otherwise adds.
swiftc -parse-as-library -O -o "$out/agentsetup" Sources/Petal/AgentSetup.swift checks/AgentSetupCheck.swift
"$out/agentsetup"
# Every skill a released Petal copied into the agents' folders is known as Petal's own (AgentSetup.earlierSkills), so
# turning other agents off takes back what an older Petal left; the skill this source carries needn't be listed yet.
current="$(shasum -a 256 Resources/skill/SKILL.md | cut -d' ' -f1)"
for tag in $(git tag -l 'macos-v*' 2>/dev/null); do
    skill="$(git ls-tree -r --full-tree --name-only "$tag" 2>/dev/null | grep -E '(^|/)skill/SKILL\.md$' | head -1)"
    [ -n "$skill" ] || continue
    digest="$(git show "$tag:$skill" | shasum -a 256 | cut -d' ' -f1)"
    [ "$digest" = "$current" ] || grep -q "\"$digest\"" Sources/Petal/AgentSetup.swift \
        || { echo "agent setup: $tag's skill ($digest) isn't in AgentSetup.earlierSkills"; exit 1; }
done
echo "agent setup: every released skill is known as Petal's own"
swiftc -parse-as-library -O -o "$out/dockimport" Sources/Petal/DockImport.swift checks/DockImportCheck.swift
"$out/dockimport"
bash checks/PersonalUpdateCheck.sh
# The keychain Petal signs the person's own builds with is unlocked only while one build is signed: locked again on
# every way out, and set to lock by itself (PersonalSigning; no `security` command is run, no keychain touched).
swiftc -parse-as-library -O -o "$out/personalsigning" Sources/Petal/PersonalSigning.swift checks/PersonalSigningCheck.swift
"$out/personalsigning"
# IPC.swift on a throwaway socket in the temporary folder (never Petal's): a request whose client hangs up first is
# never done.
swiftc -parse-as-library -O -o "$out/ipc" Sources/Petal/IPC.swift Sources/Petal/AgentAccess.swift Sources/Petal/AgentCallers.swift checks/IPCCheck.swift
"$out/ipc"
# An act's or vault call's Acting.Cancel for a caller outside Petal stops the moment its request is hung up, on any
# thread, with the main thread blocked (IPC.Pending, no socket).
swiftc -parse-as-library -O -o "$out/cancel" Sources/Petal/ActingCancel.swift Sources/Petal/IPC.swift Sources/Petal/AgentAccess.swift Sources/Petal/AgentCallers.swift checks/CancelCheck.swift
"$out/cancel"
# What a note's helper does in the person's apps ends with every change of its run's state (the real RunToken,
# Acting.Cancel(run:) and the gate every change goes through): Pause with a press still waiting, and it never happens.
swiftc -parse-as-library -O -o "$out/runactions" Sources/Petal/ActingCancel.swift Sources/Petal/RunActions.swift Sources/Petal/Background.swift Sources/Petal/UIMap.swift Sources/Petal/NoteFile.swift Sources/Petal/NoteLibrary.swift Sources/Petal/NoteLayout.swift Sources/Petal/NoteShield.swift Sources/Petal/NoteHelp.swift checks/RunActionsCheck.swift
"$out/runactions"
# A run's hidden display is never the person's screen: everything that picks or lists screens asks `Screens`
# (Screens.swift), which leaves run displays out. So nothing else reads AppKit's or CoreGraphics' own lists
# (DisplayCheck.swift counts AppKit's on purpose, to show the display is in one and not in the other).
n=$(grep -n 'NSScreen\.screens\|NSScreen\.main\|CGGetActiveDisplayList\|CGGetOnlineDisplayList\|CGMainDisplayID' Sources/Petal/*.swift | grep -v '^Sources/Petal/Screens\.swift:\|^Sources/Petal/DisplayCheck\.swift:' || true)
if [ -n "$n" ]; then echo "screens: read outside Screens (Screens.swift):"; echo "$n"; exit 1; fi
echo "screens: only through Screens"
# One scale (Scale.swift): a font size is a TextSize step and a corner a Radius step, by name, never a number. The
# made-up documents drawn for checks and snapshots are content, not Petal's interface.
n=$(grep -n '\.system(size: [0-9]\|cornerRadius: [0-9]' Sources/Petal/*.swift | grep -v '^Sources/Petal/\(ViewerSnapshot\|ViewerSamples\|HelpersCheck\|Scale\)\.swift:' || true)
if [ -n "$n" ]; then echo "scale: a font size or corner radius that is a number, not a step of Scale.swift:"; echo "$n"; exit 1; fi
echo "scale: every font size and corner is a named step"
# A write into a helper program's input fails quietly when that program has gone (the throwing write): the other
# one raises, which would end Petal now that a broken pipe no longer does (IPC.surviveBrokenPipes).
n=$(grep -n 'fileHandleForWriting\.write(' Sources/Petal/*.swift | grep -v 'write(contentsOf:' || true)
if [ -n "$n" ]; then echo "pipes: a write that raises when its reader has gone:"; echo "$n"; exit 1; fi
echo "pipes: a reader that has gone never ends Petal"
# Whether a display is there is asked of macOS's own list (Screens.isOnline): CGDisplayIsOnline goes on saying yes
# for the id of a display that's gone, so nothing relies on it (DisplayCheck.swift prints what it says, as information).
n=$(grep -n 'CGDisplayIsOnline' Sources/Petal/*.swift | grep -v '^Sources/Petal/DisplayCheck\.swift:\|^Sources/Petal/Screens\.swift:[0-9]*: *///' || true)
if [ -n "$n" ]; then echo "displays: CGDisplayIsOnline is relied on:"; echo "$n"; exit 1; fi
echo "displays: online by macOS's own list"
# What another program on the Mac can ask the running Petal over its socket: these functions, no others. Each one
# that does something for the person on their own say (a chat, an Allow, a key, a tool) is one of these on purpose;
# a new one is added here only after weighing what any program could do with it.
n=$(grep -o 'ipc\.on\(From\)\{0,1\}("[A-Za-z]*")' Sources/Petal/App.swift | sed 's/.*("\(.*\)")/\1/' | sort | tr '\n' ' ')
want="agentKeys ask assist bench chat chats close desktop dock mcpCall newChat options restart reveal search settings stack testBounce update version "
if [ "$n" != "$want" ]; then echo "socket: the running Petal's functions changed: $n"; echo "        expected: $want"; exit 1; fi
echo "socket: only the functions weighed"
# AGENTS.md, docs/agents/ and Petal's skill keep each list item and heading on a line of its own (a merge that loses a line break
# runs them together, and agents read these files).
n=$(grep -nE '[^ ]\.- [`*A-Za-z]|[^#]\.##+ ' ../AGENTS.md ../docs/agents/*.md Resources/skill/SKILL.md || true)
if [ -n "$n" ]; then echo "docs: a list item or heading ran onto the line before it:"; echo "$n"; exit 1; fi
echo "docs: every list item and heading on its own line"
# Quitting answers later (notes are saved first), and AppKit waits for the answer inside `terminate`. Called from a
# block of the main dispatch queue (a signal's handler, an asyncAfter), that wait stops the queue, the answer never
# arrives and Petal never quits. So the one call to terminate is PetalApp.quit's, from the run loop, and the answer
# comes back on the run loop too.
n=$(grep -n 'NSApp\.terminate\|NSApplication\.shared\.terminate' Sources/Petal/*.swift | grep -vc 'RunLoop\.main\.perform(inModes: \[\.common\]) { MainActor\.assumeIsolated { NSApp\.terminate(nil) } }' || true)
r=$(awk '/func prepareToQuit\(/,/^    }$/' Sources/Petal/NoteDesk.swift | grep -c 'DispatchQueue\.main\.async' || true)
if [ "$n" != 0 ] || [ "$r" != 0 ]; then echo "quit: terminate is called outside PetalApp.quit, or its answer comes back on the main queue"; exit 1; fi
echo "quit: only from the run loop"
# Petal's words in other languages: every language has the same ones, with the same places for names, and what the
# dock, the welcome and the settings' Dock and Look pages say is there.
python3 checks/words.py
