# Files

The file browser and viewer.

The design system (tokens, kit, motion, words) is `docs/DESIGN.md`; this file holds what this screen does and why.


The question while supervising an agent is "what did it just touch?", so the
browser is built to be reached fast, scanned and not lost in.

- **Reached at once.** `openFileBrowser`, `openRemoteFile` and
  `pickRemoteDirectory` push the screen on the same frame and ask the host
  inside it: the browser works out its start folder (`FileBrowserViewModel`
  with `startDir`), a tapped path shows `FileResolvingPage` (Back, the name)
  and swaps in the viewer or the browser with a 120 ms cross-fade, or shows
  why it failed (Not found, No permission, Not reachable) with what to do. The
  skeleton (`DelayedSkeleton`) draws only after `Dwell.spinnerDelay` (120 ms), so a
  fast link never flashes grey. The same path (or the browser) is opened once
  while it is being found (`_opening`). Entry points: the pane bar's Files
  (pane's cwd), the machine screen (home), a path in output or chat, and
  Session options > Files (the agent session's folder).
- **A path the agent names is found where its work is.** An agent names a file
  from the folder it works in, not from the folder the session started in
  (52% of the names in 140 of the owner's own sessions were written while the
  two differed), and it hands work to subagents that write in sibling git
  worktrees. `resolveRemotePath` (`files_navigation.dart`) goes in stages,
  cheapest first, each stage as few round trips as it can be, and the first
  with an answer wins:
  1. **The plain attempt, alone** (folder, `~`, absolute: one `stat`). A file
     that is where the text says costs one request, as it always did; a
     permission error here is shown as it is, never turned into a search.
  2. **Every other cheap guess at once.** The folders above the session folder,
     git's `a/` `b/`, and what the session's own tool calls say (`PathHints`,
     `data/acp/path_hints.dart`, read from the transcript when the path is
     looked up, never kept, nothing asked of the host to build it): the name
     against a folder a call ran in (its `cwd`, or a `cd`); a path a call
     touched that ends with the name; the name against the folder of a touched
     file (a message that names `theme.dart` and `motion.dart` means one
     folder). Only the newest 400 calls are read; each hint step asks at most
     12 to 24 places, and all the places go out together, up to 24 at a time
     besides the few plain attempts (the agent helper carries them on its one
     channel, so a few round trips cover what was one each; 48 places need two
     waves). The steps' order still decides the winner. A place that fails is
     skipped. A `./x` or `../x` path is taken against the session folder only,
     so the folders above it are still asked here.
  3. **A search by name below the session folder, run by the machine.** For a
     distinctive name (not `README.md`/`main.dart`) or after the Search button.
     `PathFinder.byName` sends one `fs.search` (`docs/HOST_PROTOCOL.md`: the
     helper walks the folders where they are, shallow matches first, at most
     500 matches, depth 12; the phone stops waiting after 2 s) and keeps the
     exact name. A machine without the helper, or with an older one, is walked
     from the phone by the same call (`file_walk_search.dart`: 4 folders at a
     time, 3,000 entries; folder by folder it reaches a quarter as far). Hits
     that also end with what the tapped path says above the name
     (`ui/core/motion.dart`) are the answer when there are any, else every
     file of that name is (`docs/X.md` written, `app/X.md` on disk). Hidden
     folders are entered only for a hidden path, and `node_modules`, `build`,
     `.dart_tool`, `target`, `dist` and the like are skipped unless the path
     names them. A search that could not run (a root that cannot be read, a
     lost link) is not reported as "searched by name", and the Search button
     stays. An answer here is final: the tap does not wait for stage 4's
     checks. This replaced a phone-side walk (a `list` per folder, 400
     folders): on a real helper and a repository with a worktree it asked 68
     listings for one nested name, found none of the names that were above the
     session folder or only in another worktree, and opened `data/motion.dart`
     for `ui/core/motion.dart` because it matched the name alone.
  4. **Other checkouts** (`PathFinder`, `data/repositories/path_finder.dart`):
     the same relative path in the other worktrees of the session's repository
     (`.git/worktrees/*/gitdir`, or the main repo's list when the folder is
     itself a worktree; at most 12, 4 calls at a time, 3 s, lists remembered
     60 s per machine and folder). Then, for a name stage 3 ran for, the name
     in the repository's own root (the agent named a file above the session
     folder), and only if that has none, in the other worktrees (one search
     each, at most 6, at once). A worktree made from the same commit holds a
     copy of everything, so the root wins outright and never shows up beside
     its copies.

  Malformed `gitdir` files and permission errors are ignored; leaving the
  screen cancels (no call after, and a search stops on the machine). One hit
  opens with a toast naming its source (`From worktree herdr-mobile-ux`,
  `Found in app/lib/ui/core`); several open `showPathChoices` (path below its
  root, root name, modified; the most likely first, `Most likely first`: what
  the session's tool calls touched in the order the agent touched it, then
  what is inside the session folder, then the rest, newest first; at most 12,
  the title says `12+ places` when there were more; copies in other checkouts
  the agent worked in are listed below their common folder, so
  `wt-old/app/lib/x.dart` and `wt-new/app/lib/x.dart` differ; dismissing goes
  back). The wait is the viewer's skeleton with a line (`Looking for
  plan.md…`, from the moment the plain attempt missed). A miss is the Not
  found page
  and names the path and where it looked: `docs/X.md isn't in herdr-mobile
  (also looked in 3 worktrees and searched by name)` (path cut in the middle;
  Search offered only when the name search did not run). When a tool call of
  the session used the file and it is not there, the page says that instead:
  `/tmp/run/out.log isn't there any more (the agent used it earlier)`, because
  "isn't in herdr-mobile" would blame the wrong place. Terminal links, Markdown
  paths and chat content links all go through `openRemoteFile`, so all get the
  stages (the transcript guesses only where a session is known).
- **One stack, never deeper than the folder.** A walk down is one route per
  folder, all sharing one `FileBrowserSession`. A breadcrumb POPS to the
  ancestor that is on the stack (it keeps its listing and scroll; nothing is
  read again); an ancestor above where the session began points the first
  browser at it in place (`retarget`). Back goes up one level. A picker still
  answers down the whole stack.
- **What you chose stays** for the session (`FileBrowserOptions`, shared by every
  folder): hidden files, sort (Name A-Z, Modified newest first, Size largest
  first, Type), folders first, and the `Changed in the last hour` chip, which
  also sorts newest first with folders among the files (and restores the order
  when switched off, unless it was changed by hand). The filter covers THIS
  folder's listing only (SFTP lists one folder at a time): the empty state says
  so.
- **Rows** (`FileRow`) are on the `ListRow` grid: a 32 px glyph (a small picture
  for a raster image, `FileThumb`/`ThumbLoader`: only rows on screen, three at
  a time, 6 MB kept), the name cut in the MIDDLE so the extension stays
  (`middleEllipsize`), and one muted line `12 KB · 3m ago`. Where the picture
  comes from depends on the machine. With the agent helper the machine makes it
  (`fs.thumb`: a 256 px JPEG, a few KB to tens of KB, for any picture up to
  64 MiB; kept on disk under the one key the Photos grid shares, so a row seen
  again costs nothing; a row that scrolls away cancels the work on the machine).
  A big picture the helper cannot make a thumbnail of (HEIC, RAW, SVG) is asked
  once and remembered. Without the helper (SFTP) the file itself is read, and
  only when it is at most 512 KB (`thumbMaxBytes`: reading a phone photo to
  draw 32 pixels is the wrong trade), so a bigger picture keeps its glyph. An
  entry nobody can read (no read bit) or the host refused is dimmed and says
  `No permission`; it still opens to explain. Folders are never hidden by
  permissions.
- **Find in folder** (`foldForSearch`: lowercase, no diacritics, `đ` mapped by
  hand) filters the loaded listing as you type, from 8 entries up; it never
  asks the machine. **Search** (the header's magnifier, `FileSearchScreen`,
  `FileSearchViewModel`) looks below the folder: a field (`Name in <folder>`)
  and three chips, `Any time`, `Last hour` and `Today`; the two time chips work
  with an empty field ("what changed lately, below here"). The machine does the
  looking (`fs.search`, `docs/HOST_PROTOCOL.md`), shallow matches first, and the
  matches stay in the order they arrived (never re-sorted, so a row does not
  move while it is being read). A footer says `Searched 51,000 items` and, when the
  machine stopped at a limit, that there may be more with `Narrow the search`
  (it focuses the field); a folder that could not be read is counted there too.
  Typing waits for a pause (`Dwell.typingPause`) and a new question replaces the
  old at once. The search runs only while its screen is in front: the app
  backgrounded or another screen on top stops the stream, and it carries on when
  the person is back, without moving the rows shown. A tap opens the match as a
  tap on a row does, over the search, which stays. Without the helper, or with
  an older one (`unknown_method`), the app walks the folders over SFTP instead,
  capped at 3,000 entries and 4 s and saying so when it stops
  (`file_walk_search.dart`): one folder per round trip is the cost. The two
  searches coexist because they answer different questions: the field narrows
  what is on screen, Search goes looking.
- **The viewer notices the file changing.** While it is the screen in front
  (and the app resumed) it follows the file (`_DiskWatch`: `TickerMode` + app
  lifecycle; the subscription is ended otherwise): through the agent helper the
  host looks (`fs.watch`) and the phone only hears a change; without it the
  file is statted every 15 s over SFTP. A newer modified time shows the quiet
  `Changed on disk ·
  Reload` pill. A tap, or pulling the text down (`AppRefresh`), reads the file
  again with `FileViewerViewModel.refresh`: the old text stays on screen and in
  place (the line at the top is kept) until the new text replaces it, and stays
  with a `Couldn't refresh · Retry` strip if the read fails.
