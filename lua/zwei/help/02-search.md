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
| `:` | `:heart:` | Finds emoji by name or meaning |
| `/`, `~` | `~/Doc` | Lists a folder, filtered by the rest of the name |

A one-character punctuation prefix needs no space. A longer prefix, such as one a package defines, needs a space after it.

## Find an emoji

Type `:wave` or `emoji heart`. Press Return to paste or ⌘C to copy. Press ⌘F to add or remove a favorite. Use ⌘K to choose a skin tone for one paste. Settings › Emoji controls the default skin tone, Return action and recent list.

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

Return copies a calculation. Type `date`, `time` or `next Friday` and press Return to open Agenda. Press ⌘K on a date to create an event or reminder, start a relative timer or copy the date. **New Event** opens an editable draft for the next half hour.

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
- The final search rows use the engines in `web.fallbacks` (Google and DuckDuckGo by default). Run **Search the Web** to choose an engine for one search.
- Add your own engine in Settings or in `init.lua`. Write `{q}` where the search text goes:

```lua
zwei.opt.web.engines = { jira = "https://example.atlassian.net/browse/{q}" }
```

- **Quicklinks** lists your named addresses. Run **Manage Quicklinks** to edit them in Settings. Use `{q}` for a query or `{argument:Name}` for a named field. [Quicklinks](start.md#quicklinks) lists the available placeholders.
- `web.browser` picks the browser that opens results.

## Find files

Run **Search Files** or type `'` followed by a name. Leave the name blank or type `recent files` in the launcher to see files you opened from search results. Press ⌘K to remove one, run **Clear Recent Files** to forget them all, or set **Recent Files** to zero to clear the list and stop recording.

**Recent Downloads** opens Downloads by date modified without changing the sort order for other folders. Use **New Text File** to choose a folder and name a new empty file. Existing files are preserved.

By default, file matches also appear in main search after three characters. Choose **Search More Files** or press ⇧⌘Return on a file when more matches are available. The Files view keeps your query. Press Escape to go back. Turn off `files.root` to keep files out of main search.

Put a filter before or after the name to narrow results. You can also include a folder in the search.

| Example | Matches |
| --- | --- |
| `'ext:pdf invoice` | PDFs with invoice in the name |
| `'ext:jpg,png` | JPEG and PNG files with those extensions |
| `'kind:folder` | Only folders |
| `'kind:folder projects` | Folders matching projects |
| `'~/Downloads/ext:pdf` | PDFs in Downloads and its subfolders |
| `'kind:code ~/Projects/main` | Source files matching main under ~/Projects |
| `'kind:image logo` | Images matching logo |

Other extension groups include `audio`, `video`, `archive`, `font`, `json`, `markdown` and `text`.

On a match, choose **Sort By** to order the top results by relevance, name, date modified or size. Choose **Exclude from File Search** to skip the selected path. You can remove an exclusion in Settings › Files › Index.

Zwei scans in the background, saves a snapshot for the next launch and watches for changes. Press → on **Rebuild File Index** to see the file count, unavailable locations and any problems with permissions, limits or live updates. Press Return on the command to scan again.

| Setting | Default | What it controls |
| --- | --- | --- |
| `files.roots` | `/` | Folders to index. An empty list stops indexing. |
| `files.skip` | System, Library, node_modules, .git… | File and folder names or paths to skip |
| `files.hidden` | off | Index hidden files |
| `files.depth` | 24 | How deep to go |
| `files.index_limit` | 1,500,000 | Maximum files |
| `files.limit` | 60 | Results for file searches |
| `files.root_limit` | 4 | File matches in main search |
| `files.recent_files` | 10 | Recent files to keep |
| `files.search_sort` | `relevance` | Order of the top matches in Search Files |

You can choose a symbolic link as an indexed location. Inside that location, Zwei skips symbolic links and the contents of app bundles.

### Search file contents

Run **Search File Contents** and enter at least three characters. Spotlight searches file contents in `files.roots`. Zwei applies the index rules for skipped folders, hidden files and depth, then shows up to `files.limit` results. Only files indexed by Spotlight can appear. If results are partial, try a more specific phrase.

## Browse folders

Type a path that starts with `/` or `~` to list that folder. Keep typing to filter it. Start the name with a period to see hidden files.

| Key | What it does |
| --- | --- |
| Tab or → | Open the selected folder inside Zwei |
| ← (with an empty filter) or ⌘↑ | Go to the enclosing folder |
| ⇧⌘O | Recent folders and locations |
| ⌘F | Search the selected folder or the file’s enclosing folder, including indexed subfolders |
| ⇧⌘. | Show or hide hidden files |

**Finder: Search Front Folder** starts a file search in the current Finder folder. Type a name or a filter like `ext:pdf` after the slash.

**Browse Folders** shows recent folders, favorites and mounted volumes. Press ⌘K on a folder to change its favorite status or remove it from recents. Run **Clear Recent Folders** to forget all visits. **Sort By** orders folder contents by name, date modified or size. `files.browse_sort` defaults to the last order you used.

In Settings › Files › Browse, edit **Favorite Folders** (`files.locations`), hide mounted volumes (`files.volumes`) or set **Recent Folders** (`files.recent`) to zero to stop recording visits. Turn on `files.folders_first` to keep folders above files before typing a filter. Turn on `files.enter_folder` to open folders in Zwei with Return. The hidden file setting for browsing (`files.browse_hidden`) is separate from indexing.

### Collect files in the buffer

The buffer lets you gather files from different folders and act on them together. Press ⌥↑ to add the selected file or ⌥↓ to add it and move to the next result. Added files show **In Buffer**. Press ⌥← to remove the last file or ⌥→ to choose an action for everything in the buffer. **Finder: Add Selection to File Buffer** adds a whole selection at once.

Open **File Buffer** to see what you collected. If a file is missing, choose **Remove Unavailable Files** before acting on the rest. Press ⌘K on an item to move it earlier or later, or ⌥Delete to remove it from the buffer. Copy all files, names, paths or Markdown links in order. You can also share files, combine PDFs and images, or compress items from the same folder.

## Act on files

Press ⌘K on a file to see all actions and shortcuts.

| Shortcut | Action |
| --- | --- |
| ⌘Return | Reveal in Finder |
| ⌘Y | Toggle Quick Look |
| ⇧⌘I | Toggle the preview pane |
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

The menu also has **Open With**, **Move to…**, **Compress** and actions for images, PDFs, video, audio, JSON, apps, fonts, disk images, installers and archives. Press ⇧⌘X to extract an archive. If you trash something by mistake, run **Undo Move to Trash**.

For PDFs selected in Finder, run **Preview: Compress Selected PDFs** or **Preview: Extract PDF Pages…**. Enter a page range like `1-3, 5` to extract those pages.

You can drag a file result out of the launcher into another app. Press ⇧⌘K on a file, text, or link result to search available Universal Actions. Run **Selection Actions** for text selected in another app or files selected in Finder. **Clipboard Actions** starts from the current clipboard.

## Preview results

Press ⇧⌘I (`keys.preview`) to toggle the pane beside the list. It can show previews for the following file types.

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

Press ⌘Y to open a Quick Look window and press it again to close it. Packages can add more previews. See the [Lua Guide](lua.md#previews).

## Apps

Zwei scans `/Applications`, `/System/Applications`, `~/Applications` and `/Applications/Setapp`. It watches the main and user Applications folders and rescans every minute. Turn off `apps.spotlight` to skip looking for additional apps with Spotlight.

Copies with the same name show their folders. When several instances of one copy are running, press ⌘K and choose an instance by process ID to switch, hide, show or quit it. Force Quit asks for confirmation.

| Shortcut | Action |
| --- | --- |
| ⌘Return | Show in Finder |
| ⇧⌘C | Copy Path |
| ⌘H | Hide or show |
| ⌘Q | Quit |
| ⌥⌘Q | Force Quit |

Choose **Hide from Search** to hide one copy. In Settings › Search › Sources, edit **Hidden Apps** (`apps.exclude`) by name, path or bundle ID. Turn on **Show Locations** (`apps.paths`) to see every app’s folder. You can mark running apps with `apps.show_running` and raise them in results with `apps.running_boost`.

**Search Menu Items** searches the active app’s menus by command or menu name. It requires Accessibility access.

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
