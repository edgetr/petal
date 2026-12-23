"""Petal's words in other languages (Resources/<language>.lproj/Dock.strings): every language has the same words, each
with the English one's places for names, and every one of them is still said by the app; and what the app asks for
(`local("…")`, the settings' Dock and Look pages) is there to find."""
import json, pathlib, re, subprocess, sys

root = pathlib.Path(__file__).resolve().parent.parent
sources = {f.name: f.read_text() for f in (root / "Sources/Petal").glob("*.swift")}
wrong = []

tables = {}
for file in sorted((root / "Resources").glob("*.lproj/Dock.strings")):
    read = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(file)], capture_output=True, text=True)
    if read.returncode:
        sys.exit(f"FAIL {file}: {read.stdout or read.stderr}")
    tables[file.parent.stem] = json.loads(read.stdout or "{}")
    written = re.findall(r'^"((?:[^"\\]|\\.)*)" = ', file.read_text(), re.M)
    wrong += [f"{file.parent.stem}: “{key}” is there twice" for key in {k for k in written if written.count(k) > 1}]
if "en" not in tables or len(tables) < 2:
    sys.exit("FAIL the languages' lists aren't there")
tables.pop("en")

# What the app asks for.
asked = set()
for text in sources.values():
    asked |= set(re.findall(r'\blocal\(\s*"((?:[^"\\]|\\.)*)"', text))
    # (the second half of `on ? local("a") : local("b")` is found by itself)

def part(file, start, end):
    text = sources[file]
    at = text.index(start)
    return text[at:text.index(end, at)]

for rows in (part("SettingsPages.swift", "static let dock: [SettingsBlock]", "\n}\n"), part("SettingsPages.swift", "static let look: [SettingsBlock]", "\n}\n"),
             part("SettingsExtras.swift", "static let windows = ", "\n}\n"), part("Tiling.swift", "static let legend", "\n    ]")):
    for pattern in (r'title: "([^"]+)"', r'tip: "([^"]+)"', r'SettingsBlock\("([^"]+)"', r'SettingsEntry\("\w+", "([^"]+)"', r'\("\w+", "([^"]+)"\)',
                    r'\("[^"]+", "([^"]+)", \['):
        asked |= set(re.findall(pattern, rows))
asked |= set(re.findall(r'case \.\w+: "([A-Z][^"]*)"', part("SettingsWindow.swift", "var name: String {", "var symbol")))
for file, name in (("Onboarding.swift", "WelcomeRow"),):
    for call in re.findall(name + r'\(title: "([^"]+)"', sources[file]): asked.add(call)
    asked |= set(re.findall(r'hint: "([^"]+)"', sources[file]))
# Shown as a row's name, not looked up: names, and rows without one.
asked -= {"Petal", "Petal AI", "Which dock", "Tiling keys", "Shortcut keys", ""}

said = "\n".join(sources.values())
every = set().union(*tables.values())
for language, words in tables.items():
    wrong += [f"{language}: “{key}” isn't there" for key in sorted((every | asked) - set(words))]
    for key, value in words.items():
        if re.findall(r"%\S?@|%d", key) != re.findall(r"%\S?@|%d", value):
            wrong.append(f"{language}: “{key}” has other places for names in “{value}”")
        if not value.strip():
            wrong.append(f"{language}: “{key}” is empty")
wrong += [f"“{key}” is translated, but nothing says it any more" for key in sorted(every) if f'"{key}"' not in said]

for line in wrong:
    print("FAIL", line)
if wrong:
    sys.exit(1)
print(f"ok: {len(every)} words in {', '.join(sorted(tables))}")
