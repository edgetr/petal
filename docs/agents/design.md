Read this before changing how anything in the app looks or is worded, or anything in `site/`.

# Design language

## The app

- **Only what the person acts on.** Leave out any text, count, date or state they'd do the same thing without; an exact time goes in a tooltip. Each fact shows once in a window. Never cut what a choice needs for safety, privacy, consent, money or something that can't be undone: say it in fewer words.
- **Explanations go in tooltips** (`.help`), not in lines under a name. A line stays only for a risk to know before choosing (Allow everything) and for what macOS still needs from the person.
- **Words:** say what a thing does in the user's terms ("Buy on example.com?"), not how it works. One word for one thing everywhere (a hidden screen, a notebook, a chat). A button names what it does: "Don't allow" beside "Allow", "Cancel" beside "Buy", never "OK", "Yes" or "Don't". Names in made-up content use `example` domains.
- **Never join facts with a mark** ("a · b", "a | b", "a — b"): a comma, a space or a line of its own. What a note's file already holds keeps its marks and is shown without them (`NoteHelp.shown`).
- **No decoration that means nothing:** no sparkle or star for AI (its own mark, or none), no colored rule down a side, no pulsing dot, no glow or gradient. Working is one small spinner. A border only where two surfaces would run together, and never one inside another.
- **One filled button a view:** the thing the person most likely came for. A question's refusal is plain. A selected row or tab changes its ground or color, never its weight, so nothing moves.
- **A section with nothing in it isn't shown,** unless the person can add to it there; then it's one line and the button that adds. A long list shows a few and "Show more".
- **Color:** Petal's accent is pink `#d9367f`, the dock's own color, unless the person sets another (`accentColor`).
- **For people who've never opened a terminal.** Nothing in Petal's windows asks anyone to type a command; anything Petal needs (Claude Code, signing in, the Dock back), Petal does with a button.
- **Liquid Glass is macOS's own** (SwiftUI's `glassEffect`), never imitated with blur and gradients.
- **Color goes on content** (a symbol, the "+", a dot), in Petal's accent, not tinted into the glass: macOS's tinted icon style takes the color out of tinted glass.
- **Layers are glass on glass.** A control on the dock's glass or a panel's (the AI button, Finder's and the note pad's, "+", round × buttons, the chat's model button) has its own clear Liquid Glass (`.glassEffect(.clear…)`, `clearGlass` in `Dock.swift`), never a fill or a stroke stacked on the glass.
- Opening or focusing an app must not move the pointer.
- **One scale** (`Scale.swift`): every font size is a `TextSize` step (nine, 9 to 26 points) and every corner a `Radius` step (six, 4 to 24), by name, never a number; nested corners are concentric (the outer one is the inner one plus the padding between). A size worked out from a setting or a zoom stays worked out, and a symbol larger than the largest step is sized by its frame. Text is semibold at most; bold is for a window's one large title. `macos/checks/run.sh` refuses a numeric font size or corner radius.
- **A color for each part** (`Part`): the dock pink, Look yellow, Notes orange, Petal AI blue, the vault purple, routines green, the same ones the site and the video use. It goes on a tile, a symbol, a switch or a dot.
- **One glass layer in a window.** A window is macOS's glass once; inside it, groups are a label, rows and hairlines, never glass cards on glass. Clear glass is for the controls on it.
- **Nothing under a title.** A page or a window is its title and what it holds: no sentence beneath, no footer that only explains. Labels are sentence case, never uppercase and tracked; a note's stamps too (one saved by an older Petal keeps the words in its file).
- **A window opens where the person left it:** Settings on its last page.
- **Petal AI is its name.** Claude and Codex are named only where the engine is the fact: choosing it, signing in, paying, the model, and a card that says who is asking.

## Marketing site

`site/` is a painted garden: cream paper, poppies and leaves around one large headline, and the same garden at dusk in the dark. Under it, a dock the visitor can click, then Petal's real views, large, with few words beside them. It looks like none of Edgetr's other sites.

- **Home, top to bottom:** the header (the mark, Notes, Petal AI, Dock, Docs, GitHub, the light/dark switch); the first screen ("Sticky notes for your Mac", two sentences, Download for Mac, Watch the video, one line of what it costs and needs) with the dock; Notes stay in place; Ask Petal AI on a note; Also in Petal (the dock, routines, the vault, each one link); Get Petal; the footer.
- **Words:** a title, then at most two plain sentences that say what the visitor can do. No slogan, no "not this but that", no label over a title, no numbering, no adjective in place of a fact, no invented numbers, quotes, logos or badges, and no facts joined by "·" or "|". Each fact once on a page. A link or button names where it goes or what it does. One filled button a view: Download for Mac.
- **Look:** Instrument Serif for headlines, its second line in italic red; Geist for the rest. Solid fills, hairlines rather than boxes, no glows and no pulsing. The colors are the variables at the top of `style.css`, light and dark. The garden is `garden.webp`, `dusk.webp` and, on a phone, `garden-phone.webp`. Motion is opacity and transform only and stops for `prefers-reduced-motion`.
- **The dock** on the home page is an illustration with a made-up set of apps, and a click shows an example of what Petal does there (`landing.js`); nothing on it acts as if it were the app.
- **Pictures:** the views in `site/assets/` are Petal's own, with made-up content on `example` domains, never real screenshots. `PETAL_SNAPSHOT_SITE=1 Petal --snapshot <folder>` draws them and `python3 brand/site-views.py <folder>` cuts and writes them: change a view in the app, then run it again, never edit one by hand. Only the page in `sentence.webp` is drawn outside Petal (`brand/sentence.html`). A picture nothing shows any more is deleted.
- **Docs:** `docs.html` and `site/docs/`, plain pages in the same type: what to click, in the app's exact words. When a label in the app changes, change it there too.
- **The video:** `petal-promo.mp4` (the video's short cut, under 6 MB) with `petal-promo-poster.jpg`; it plays only when the visitor asks, with its sound.
- **The link preview and DMG background:** `site/og.png` (1200×630) is drawn from `brand/og.html` by `brand/og.sh`, as the home's first screen; `brand/dmg-background.png` (660×400) and `brand/dmg-background@2x.png` (1320×800) are drawn from `brand/dmg.html` by `brand/dmg.sh` and packaged into `Petal-<version>-macos.dmg` by `macos/dmg.sh`.
- **Files:** the home page is `index.html`, `style.css` and `landing.js`; the docs are `styles.css` and `site.js`; both use `theme.js` (light or dark before the first paint). No inline styles or scripts, no build step, only the self-hosted fonts, nothing from another host but Vercel's own visit count; reading and downloading work without scripts. `site/vercel.json` holds the redirects (`/install.sh` → `get.sh` on `main`, `/download/mac` → the newest release's dmg, `/github`); keep them. It also sends the site's security headers: a content policy that lets a page load only the site's own files (so an inline script or style, or anything from another host, is refused by the browser until the policy says otherwise), no framing by other sites, and no sniffing.
