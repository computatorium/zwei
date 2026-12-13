---
icon: magnifyingglass
summary: Prefixes, web search, file search, folder browsing, previews and ranking.
---
# Search and Files

The main search asks every source at once: apps, commands, windows, files, calculations, web searches and the sources your packages add. A prefix or a keyword narrows the search to one source.

## Prefixes

Type a prefix as the first character. Once a prefix matches, only that source is searched.

| Prefix | Example | What it does |
| --- | --- | --- |
| `'` | `'invoice` | Searches the file index |
| `>` | `>brew update` | Runs a shell command; `>gi` lists tools such as `git` |
| `=` | `=os.date()` | Previews simple Lua; Return runs it and shows the result |
| `?` | `? snippets` | Searches this Help |
| `/`, `~` | `~/Doc` | Lists a folder, filtered by the rest of the name |

A one-character punctuation prefix needs no space. A longer prefix, such as one a package defines, needs a space after it.

## Run shell commands

`>` runs what follows in your terminal app (Settings › Advanced › **Terminal**). Turn on **Run Shell Commands in Background** (`system.background`) to run it in Zwei and show the output.

| Key | Action |
| --- | --- |
| Return | Run in the chosen app |
| ⌘Return | Run and show the output in Zwei |
| ⌘T | Run in the terminal |
| ⌘C | Copy the command |

While you type a single word, Zwei lists the command-line tools that start with it. Return completes the name; ⌘M opens its manual page. Zwei finds tools on the same PATH your login shell uses (zsh, bash, fish or nushell), plus the usual Homebrew, MacPorts, Nix, mise, asdf, Cargo, Go, Bun, pnpm, npm, Volta and pyenv folders. It reads your shell's PATH in the background at launch, at most once an hour, and keeps it in `~/.local/share/zwei/state/path`.

## Quick answers

Type a calculation or a question in the main search. The answer is the first result, and Return copies it.

| Type | Example |
| --- | --- |
| Arithmetic and functions | `24*7`, `2^10`, `2pi`, `sqrt 2`, `5!`, `sin 30°`, `log(8, 2)`, `0xff + 1`, `255 in hex`, `0.75 to fraction`; drill in for hex, binary and scientific forms |
| Words | `5 plus 3 times 2`, `10 divided by 4`, `5 squared`, `half of 80`, `cube root of 27` |
| Units | `1.8 m to ft`, `5 ft 10 in to cm`, `180 cm in ft and in`, `60 mph in m/s`, `1h 30m in seconds`, `-40 °C to F`, `3 GB in MiB`, `8 L/100km to mpg`; type a quantity alone (`10 km`) for its metric or US counterpart, and drill in for every other unit |
| Unit math | `5 km + 300 m`, `100 km / 2 h`, `2 m * 3 m`, `1 GB / 10 MB/s`, `2 em to px at 18px` |
| Currencies | `20 usd to eur`, `€15 in gbp`, `100 yen to dollars`, using the European Central Bank's daily rates |
| Percentages | `15% of 80`, `80 + 15%`, `15% off 80`, `20 is what % of 80`, `what % of 80 is 20` |
| Dates | `days until dec 25`, `weeks until christmas`, `days since jan 1`, `what day is jul 4` |
| Time zones | `time in Tokyo`, `london time`, `3pm london to new york`, `9am pst in berlin` |

Currency rates come from api.frankfurter.dev and are cached for 12 hours. Turn off `calc.currency` to keep the calculator offline. **World Clock** keeps a list of cities for the launcher and the menu bar.

## Search the web

Type a search engine's key, a space and your search: `g swift concurrency`, `w Lua`, `gh zwei`, `yt lofi`. The built-in keys include `g` (Google), `ddg`, `gh`, `yt`, `w` (Wikipedia), `maps`, `so`, `crates`, `npm`, `tr`, `amz`, `r`, `x`, `wa`, `pplx`, `gpt`, `cl`, `imdb`, `ebay`, `mdn`, `hn`, `pypi`, `brew`, `docs`, `dev`, `li` and `gmail`. Keywords such as `google` or `wiki` work too (see [Use keywords](start.md#use-keywords)).

- Typing a web address shows an **Open** result for it.
- When nothing else matches, the **Use “text” with…** rows at the bottom search with the engines in `web.fallbacks` (Google and DuckDuckGo by default).
- Add your own engine in Settings or in `init.lua`. Write `{q}` where the search text goes:

```lua
zwei.opt.web.engines = { jira = "https://example.atlassian.net/browse/{q}" }
```

- **Quicklinks** lists your named addresses. Run **Manage Quicklinks** to edit them in Settings. An address with `{q}` prompts for a value, URL-encodes it, and shows the resulting address before opening it.
- `web.browser` picks the browser that opens results.

## Find files

Type `'` and a name to search every file Zwei has indexed. Results also appear in the main search, below the apps and commands, once you type three letters. When there are more matches, choose **Search More Files** or press ⇧⌘Return on a file in the main search. The Files view opens with the same query. Press Escape to return to the main search. Turn off `files.root` to keep files out of the main search.

Put a filter before the name to narrow results. You can also include a folder in the search.

| Example | Matches |
| --- | --- |
| `'ext:pdf invoice` | PDFs with invoice in the name |
| `'ext:jpg,png` | JPEG and PNG files with those extensions |
| `'kind:folder projects` | Folders matching projects |
| `'kind:code ~/Projects/main` | Source files matching main under ~/Projects |
| `'kind:image logo` | Images matching logo |

Other extension groups include `audio`, `video`, `archive`, `font`, `json`, `markdown` and `text`.

Zwei keeps its own index in memory. It scans in the background, saves a snapshot so searches work right after launch, and watches for changes. To rebuild it, run **Rebuild File Index**; its subtitle shows the number of files indexed.

| Setting | Default | What it controls |
| --- | --- | --- |
| `files.roots` | `/` | Folders to index |
| `files.skip` | System, Library, node_modules, .git… | Folder names never entered |
| `files.hidden` | off | Index hidden files |
| `files.depth` | 24 | How deep to go |
| `files.index_limit` | 1,500,000 | Maximum files |
| `files.limit` | 60 | Results for file searches |
| `files.root_limit` | 4 | File matches in main search |

Zwei doesn't enter app bundles or follow symbolic links.

### Search file contents

Run **Search File Contents** and enter at least three characters. Spotlight searches file contents in `files.roots`. Zwei applies the index rules for skipped folders, hidden files and depth, then shows up to `files.limit` results. Files that Spotlight has not indexed do not appear.

## Browse folders

Type a path that starts with `/` or `~` to list that folder. Keep typing to filter it. Start the name with a period to see hidden files.

| Key | What it does |
| --- | --- |
| Tab or → | Open the selected folder inside Zwei |
| ← (with an empty filter) or ⌘↑ | Go to the enclosing folder |
| ⇧⌘O | Recent folders and locations |

**Browse Folders** shows recent folders, favorites and mounted volumes. Press ⌘K on a folder to add or remove a favorite. Use **Navigate** to clear recent folders and **Sort By** to order by name, date modified or size. Press ⇧⌘. to toggle hidden files while browsing.

In Settings › Files › Browse, edit **Favorite Folders** (`files.locations`), hide mounted volumes (`files.volumes`) or set **Recent Folders** (`files.recent`) to zero to stop recording visits. Turn on `files.folders_first` to keep folders above files before typing a filter. Turn on `files.enter_folder` to open folders in Zwei with Return. The hidden file setting for browsing (`files.browse_hidden`) is separate from indexing.

### Collect files in the buffer

The buffer lets you gather files from different folders and act on them together. Press ⌥↑ or ⌥↓ to add the selected file and move on, ⌥← to remove the last file, and ⌥→ to choose an action for everything in the buffer. **Finder: Add Selection to File Buffer** adds a whole selection at once.

Open **File Buffer** to see what you collected. Press ⌘K on an item to move it earlier or later, or ⌥Delete to remove it from the buffer. Copy all files, names, paths or Markdown links in order. You can also share files, combine PDFs and images, or compress items from the same folder.

## Act on files

Press ⌘K on a file to see everything you can do with it. Common actions have shortcuts:

| Shortcut | Action |
| --- | --- |
| ⌘Return | Reveal in Finder |
| ⌘Y | Quick Look |
| ⌘I | Get Info |
| ⇧⌘S | Share |
| ⌘C | Copy File |
| ⇧⌘C | Copy Path |
| ⌥⌘C | Copy Name |
| ⌘R | Rename |
| ⌘D | Duplicate |
| ⌘T | Open in Terminal (`launcher.terminal`) |
| ⌘E | Open in Editor |
| ⌘Delete | Move to Trash |

The menu also has **Open With**, **Move to…**, **Compress** and actions for the file's type: images, PDFs, video, audio, JSON, apps, fonts, disk images, installers and archives (⇧⌘X extracts an archive). If you trash something by mistake, run **Undo Move to Trash**.

You can drag a file result out of the launcher into another app. Press ⇧⌘K on a file, text, or link result to search available Universal Actions. Run **Selection Actions** for text selected in another app or files selected in Finder. **Clipboard Actions** starts from the current clipboard.

## Preview results

When the selected result can be previewed, a preview pane opens beside the list. Zwei previews:

- Source code and text, with syntax highlighting (`files.preview.highlight`)
- Markdown, CSV, JSON, property lists and SVG
- Images, PDFs, audio and video
- Folders, apps, fonts and archives (`files.preview.archives` lists their contents)
- Disk images, installers, calendar and contact files, mail messages and web locations
- Anything else Quick Look understands

| Setting | Values |
| --- | --- |
| `launcher.preview` | `auto`, `always` or `never` |
| `appearance.preview_position` | `right` or `left` |
| `appearance.preview_width` | Percent of the launcher width (default 56) |
| `files.preview.font` | The code font |

Press ⌘Y for a full Quick Look window. Packages can add previews for more file types; see [Lua Guide](lua.md#previews).

## Apps

Zwei finds apps in /Applications, /System/Applications, ~/Applications and /Applications/Setapp. It watches /Applications and ~/Applications and rescans every minute. Running apps are marked.

| Shortcut | Action |
| --- | --- |
| ⌘Return | Show in Finder |
| ⇧⌘C | Copy Path |
| ⌘H | Hide |
| ⌘Q | Quit |
| ⌥⌘Q | Force Quit |

`apps.exclude` hides apps by name. `apps.paths` shows each app's folder as its subtitle. **Search Menu Items** searches the menus of the frontmost app; it needs Accessibility access.

## Tune the ranking

Settings › Search › **Ranking** controls how results are ordered.

- `search.match`: `fuzzy` (the default) or `substring`.
- `search.case`: `ignore`, `smart` (case matters only when you type a capital) or `respect`.
- `search.strictness`: from 0 to 0.9. Higher values drop weak fuzzy matches.
- **Boosts** add to a result's score: frequent and recent use (`search.rank.frecency`), prefix matches, exact matches, alias matches and keyword matches.
- `search.learn` remembers which result you pick for a given search and ranks it higher next time. Run **Reset Learned Ranking** to clear those associations and the usage history behind Suggestions.

Settings › Search › **Sources** controls the sources themselves. Name a source by its name or title:

- `search.disabled` turns a source off, including its prefix.
- `search.hidden` keeps a source out of the main search but leaves its prefix working.
- **Source Order** (`search.order`) lets you add sources and move them up or down. Main search puts their matches first in the order you choose, then ranks the other matches by relevance. Leave the list empty for relevance throughout. Suggestions and web fallbacks keep their own sections.
- `search.weights` scales a source's results, for example `{ Files = 0.5 }`.
- `search.min_query` sets how many characters a source waits for.
- `search.reserve` keeps room for matching sources in crowded results. Source Order takes precedence.
