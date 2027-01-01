# Toolsy architecture

Toolsy is a macOS menu bar app. Its panel shows a dashboard of widgets the user arranges (readings
of the Mac and tiles of mods) and a list of *mods*: small features users install from a file and
switch on and off. The format of a mod is specified in [MOD_FORMAT.md](MOD_FORMAT.md), and for AI
models that write mods in [MOD_AUTHORING_FOR_AI.md](MOD_AUTHORING_FOR_AI.md).

## Why it is built this way

- **Swift, AppKit shell, SwiftUI content, no third-party dependencies.** Liquid Glass exists
  only as a native material (`glassEffect`, `NSGlassEffectView`), and a menu bar app that must
  idle at zero CPU should not carry a web runtime. Requires macOS 15; before macOS 26 the
  panel is drawn on the system's regular material instead of Liquid Glass.
- **Mods are data plus processes, not plug-in code.** A mod is a JSON manifest that Toolsy
  renders natively, and programs Toolsy starts on demand. Nothing of a mod is loaded into the
  app, so a mod cannot crash or slow it, mods can be written in any language, and a mod that
  is off costs nothing. The host needs no embedded interpreter.
- **Root work goes through one small helper.** macOS asks for the administrator password once,
  when the helper is installed. After that privileged mods run without prompts.

## Layout

```
Package.swift            the app (executable target Toolsy)
Sources/Toolsy/          App/ (shell, panel, system events, notifications), DesignSystem/,
                         Dashboard/, System/ (readings, processes, memory optimiser, overload
                         protection), Optimize/ (its page, advice, the Processes page), CleanUp/
                         (caches, apps, large files), Tools/ (clipboard, shelf, notes, network,
                         switches and actions), Mods/ (pages, controls, developer mode), Settings/,
                         Debug/ (scripted runs)
Packages/
  ToolsyShared/          the contract: mod format, command protocol, process runner,
                         PrivilegedExecuting. Foundation only.
  ToolsyEngine/          mod runtime: install/remove, state, commands, services, refresh,
                         the observable model the UI renders; the toolsy-mod tool. No UI.
  ToolsyPrivileged/      the root helper daemon, its XPC interface, and the client + installer
                         the app uses.
Mods/                    mods maintained in this repository (keep-awake, timer, network-info,
                         showcase), each with a test.sh and a build.sh
scripts/                 building the .app, packing mods
docs/                    MOD_FORMAT.md, MOD_AUTHORING_FOR_AI.md, ARCHITECTURE.md
```

Dependencies point one way: `Toolsy → ToolsyEngine, ToolsyHelperClient → ToolsyShared`, and
`ToolsyHelper → ToolsyShared`. The engine knows privileged execution only as the
`PrivilegedExecuting` protocol; the app hands it the XPC client.

## Running a mod

State of a mod is one flat JSON object: persisted *settings* plus *live* values reported by
commands. The UI is a pure function of manifest and state.

```
control changes / switch flips / timer fires
        │
        ▼
 engine: per-mod serial queue ──► unprivileged: ProcessRunner (child process, own process group,
        │                          timeout, bounded output)
        │                     └─► privileged:   PrivilegedExecuting ─XPC─► helper ─► ProcessRunner as root
        ▼
 stdout JSON patch ──► merged into state ──► SwiftUI re-renders, chart histories advance
```

A mod's `service` is the one long-lived process: the engine keeps it alive while the mod is on
and applies each line it prints as a patch. It runs beside the queue, not in it. `refresh` commands
are scheduled only while the panel is open unless the mod asks for background refresh. With the
panel closed and no service running, Toolsy has no timers.

A command ends when its program exits: whatever the program left running in its process group then
gets TERM and, two seconds later, KILL, so neither the timeout nor the helper's lock (below) is
outlived by a descendant. At most 64 lines of a service wait to be applied; one that prints faster
loses the oldest. Every command gets `LANG=en_US.UTF-8`, wherever it is started, and its scalar state
as `TOOLSY_STATE_*` variables only up to 32 KB a value and 256 KB in all, since the environment counts
against the 1 MB limit for starting a program; longer values go only to standard input. Everything
decoded from outside the app (manifests, command output, saved state) is refused past 64 levels of
nesting, and an expression past 32 levels or 256 tokens, before anything recursive reads it.

Each `Mod` keeps the history of every chart-bound key (as many samples as the largest chart showing
it) and its last 20 runs (`recentRuns`: command, cause, duration, outcome, the end of standard error;
never state or standard output, which can hold user data), each in a property of its own so that
recording one re-renders nothing else. Templates and expressions are parsed once per source text and
cached; a patch that changes nothing writes nothing.

`ModStore` is created with the user's preferred languages. It loads every manifest through its first
matching `localizations` table (`ModManifest.localized(for:)`), so pages, tiles and the installation
confirmation are shown translated, and tells commands the first language as `TOOLSY_LOCALE`. State
keys, commands and settings are never translated.

System events reach mods through `SystemEventMonitor` in the app, which observes only the events
some installed mod declares (`ModStore.observedEvents`) and follows that set as mods come and go:
wake from `NSWorkspace.didWakeNotification`, power from `IOPSCreateLimitedPowerNotification` (posted
only when the providing source actually changes), network from the dynamic store keys of the
primary interface and of the interfaces' addresses, link-local IPv6 excluded and a burst settled
into one event after two quiet seconds. Power and network are posted only for real changes: each
source reports its condition (the providing power source; the primary interface, its router and
every interface's addresses) and an event is posted when it differs from the last one; a wake is an
event every time. Nothing is replayed after sleep.

A mod's `notify` goes through the store's rate limit (one per mod every 5 seconds, no repeat within
a minute) to `ModNotifier`, which asks for permission the first time one arrives, drops them while
permission is refused, posts each as a banner without sound grouped by mod (`threadIdentifier`), and
opens the panel on the mod's page when one is clicked. A debug run on scratch data prints
notifications instead of posting them.

On disk, per user (`~/Library/Application Support/Toolsy/`):

```
Mods/<id>/        the unpacked mod, exactly as installed
State/<id>.json   {"enabled": …, "settings": {…}}
Data/<id>/        the mod's writable folder (TOOLSY_DATA_DIR)
Run/<id>.json     pid and start time of the mod's running service
Signers/<id>      the public key that signed the installed copy, if it came signed (below)
Dashboard.json    the dashboard's layout (see below)
ModPreferences.json  how the user arranges and dresses the mods (see below)
Settings.json     alerts, overload protection and the programs it leaves alone, updates, what the
                  menu bar shows, recent commands
Subscriptions.json  the subscriptions and the payments recorded for them
Shortcuts.json    the global keys, by action, only once one is set
Clipboard/        History.plist, the index of what was copied, and one <uuid>.clip for each entry
Shelf.json        the files on the shelf, as bookmarks
Shelf/            files Toolsy made for the shelf: a dropped picture or link, an archive, a PDF
Notes.json        the notes
SpeedTests.json   the last 30 speed tests, without anything that names the connection
Slowed.json       the programs slowed down now, present only while there are any (see below)
DeveloperMode     an empty marker file, present while developer mode is on
```

Services are children of the app, each in its own process group. Quitting stops them. Should the
app die without doing so, the next launch reads `Run/` and stops whatever is still running before
it starts anything, so a crash never leaves a second copy of a service behind.

Installing a mod whose id is installed replaces it in place: the old instance is closed (its service
stopped, no hook run), the new files are moved in, and the new instance starts from the saved
settings and switch position, its first command waiting for the old one's last. `ModsModel` puts the
mod's widgets on the dashboard only when no folder with that id existed before, so an update leaves
the user's arrangement alone; removing a mod takes them off. An update waits until a removal of the
same mod is over, and a mod closed while its removal waited for a hook stays closed.

A `.toolsymod` file may be signed: `.toolsy-signature` in the archive holds an Ed25519 signature of the
payload digest and the public key. It lies beside the mod rather than in it, so it is never installed
and never part of what the helper approves. `ModPackage` verifies it and refuses a package changed
after it was signed; `ModStore` records the key of each installed signed mod in `Signers/<id>` and tells
the confirmation whether an update is signed by another key or not at all (`signerChanged`). The
confirmation shows the fingerprint, warns about such an update and about a changed author, and tells
the user of every mod, not only of one with administrator commands, that its programs run with the
user's permissions. A signature proves only that two packages come from the same key; Toolsy has no
list of trusted authors.

### Developer mode

A switch in Settings, saved as the marker file `DeveloperMode` in the data root, so a debug run on
scratch data never sees the user's choice. While it is on, `ModStore` watches the mods folder with
FSEvents and acts once changes have settled for 0.3 s: a changed `mod.json` (compared by digest)
reloads the mod, keeping its settings and switch position; changes to its other files restart its
running service, at most once a second, so a mod writing into its own folder cannot restart itself
as fast as it writes; a folder that appears is loaded and one that disappears is dropped, keeping
its saved settings. A folder that does not load is listed with its error on its page and comes back
once fixed. Each mod's page then ends with a Reload button, its folder and its recent runs. Nothing is
approved this way: a privileged mod edited in place loses its administrator access as always.

## The pages of the panel

`PanelState` knows which page is shown. Four of them are tabs (`PanelTab`): the dashboard, Mac Health (`optimize`),
Processes and Clean Up. The bar at the bottom of the panel (`PanelBar`) leads to them, to Settings and to the window;
the way to Customise is in the header of the dashboard.
Every other page is pushed on top of the tab it was opened from, and a page that is a tab always opens as one
(`push`), wherever the link to it is. The pages of the tools (Clipboard, Shelf, Notes, Network) are pushed ones in
the panel and tabs in the sidebar of the window. Clean Up has three parts (`CleanUpPart`): caches, apps and large files.
In Customise the bar holds what is being customised and Done instead. A page is as tall as its content, up to `maxPageHeight`, and scrolls beyond that; the bar stays.

## The dashboard

`DashboardStore` owns the layout: whether the device line and the line on how the Mac is doing are shown, the
face of the figures and the style of the gauges on every tile, and the widgets in reading order, each a
`PlacedWidget` (its `WidgetID` and the options the user chose: size, chart or gauge style, network rate unit;
an option left unset follows the widget's own default, for a mod widget its manifest, so an update can change
it). A built-in widget's id is its metric (`cpu`, `memory`, `battery`, `network`, `storage`, `gpu`, `disk`), a
mod's is `mod:<mod id>/<widget id>`, and `mod:<mod id>` is the tile of a mod that is among the widgets rather
than in a list. The layout is saved to `Dashboard.json` (`{"version": 1, "showsDeviceLine", "widgets",
"figures", "gauges", "showsCondition", "look"}`) after every change. Loading never fails: a missing,
unreadable, damaged or newer file gives the standard layout and is left alone until the user changes
something; ids that cannot be shown (a mod that is not installed) are kept in place, so the layout survives a
mod being reinstalled. `figures`, `gauges` and a widget's `gaugeStyle` came after 1.2.1, `showsCondition` and
`look` after 1.3.0: they are optional, and a value that is not known costs only itself. `look` numbers the
standard look the file was written with. Before the second one the styles were written whether the user had
chosen them or not, so in a file without `look` the standard ones of then (`wide`, `edge`) are read as no
choice.

The dashboard can have several pages. `widgets` holds the tiles of the first one, where every version looks for them, and
the optional `pages` all of them (`DashboardPage`: an id, a name, a symbol, its widgets); an older Toolsy shows the first
page. A widget is on one page at a time.

Packing the grid is a pure function of the widgets and their sizes (`GridPacking.pack`). A size is a
`TileSpan` of columns and rows: small, medium and wide take one row, tall and large two. Tiles keep their
order and take the first free cells; a tile stretches right over cells no later one can take, and at the end
down, so the grid has no holes. In Customise a tile is resized by its corner (`ResizeHandle`), which takes the
nearest of the sizes. `TileGrid` lays out the dashboard and every list of mods: the packing, every row as tall
as its tallest tile, and a detail or options under the last row of a tile. Its `GridShape` is three columns of
tiles, which fill their rows, four of icons, which do not, or the rows of a list.

In Customise tiles are dragged within a grid and between them. A `TileBoard` spans the page: each grid
tells it where it is, what it holds, which tiles it takes (a list of mods only those of mods) and how it
shows one. The board follows the pointer, picks the closest grid and the place in it
(`GridPacking.insertionIndex`), draws the floating tile above all grids as the one under it would show it,
and tells that grid when it is let go. A tile has the same key everywhere (`mod:<mod id>`), and the view a
drag began in stays in its grid without a place, for the gesture belongs to it. While a drag lasts a grid
only grows, so nothing moves away under the pointer, and at the top or bottom edge the page scrolls.

A tile's content is a `TileFace`: a caption, `Readout`s (large figures in the face the user chose, small
units; `Reading` tells them apart), one `TileVisual`, part of the tile rather than a picture on it, and on a tile with room
for them a few `TileFact`s. A gauge is drawn by `GaugeFill` with Core Animation layers: a bar, the standard, is one stroke,
ticks along the edge of the tile, under the
figure or around a dial are one dashed line, a level is one stroke as wide as the tile. A line is a
monotone cubic through its samples, so it shows no peak that was not measured, and spans the tile from
its first sample on (`TileChart.spanned`): the panel is open for a few seconds, in which a chart of a
fixed minute would stay all but empty. Gauges come up from nothing and lines are traced once when the
panel opens (`panelOpenedAt`), unless Reduce Motion is on.

Toolsy 1.2.1 and earlier do not know the sizes `tall` and `large`: they read a `Dashboard.json` that
has one as damaged, so they show the standard layout, and leave the file alone until something changes.

A mod's widget is drawn from its manifest and the mod's state on every change, like a page: the
caption, the rendered `value`, a chart from `Mod.history(of:)`, a gauge, or for a widget with neither the
symbol, large and faint, in the widget's tint, dimmed while a mod with a switch is off. Expanding it lays out its `detail` controls with the same
views as the mod's page, followed by a row that opens the page; without `detail` the tile opens the
page.

## The list of mods

`ModPreferences` keeps what the user changes about the mods apart from each mod's own settings: the
order (the ids the user placed; the other mods follow by the name they are shown with), the mods
hidden from the list, the user's groups (`ModGroup`) and which mod is in which, the style (a grid of
tiles, compact rows or icons) and the place (above or below the dashboard) of each list, the size the
user chose for a mod's tile, the parts left out of it (`ModTilePart`) and the value it shows
(`ModReading`: a widget and its style), the mods in the menu bar, the finish of the tiles, and a look per
mod (`ModLook`: a name, an SF Symbol, a colour as `Tint` reads it and a finish, each nil to follow the
manifest or, for the finish, the one of all tiles). It is saved to `ModPreferences.json`
(`{"version": 1, "listStyle", "order", "hidden", "looks", "tileSizes", "leftOutParts", "readings",
"menuBar", "groups", "groupIDs", "listPlace", "tileFinish"}`) after every change and loads like `Dashboard.json`: a missing,
unreadable, damaged or newer file gives the defaults and is left alone until the user changes
something. The `cards` that 1.1.1 wrote as its style, a full-width card per mod, read as the grid that
replaced them; 1.1.1 reads `grid`, which it does not know, as its cards and ignores `tileSizes`. The
fields after `tileSizes` came later and are optional, and a value in them that is not known costs only
itself; an older Toolsy ignores them and drops them when it saves.

The mods in no group are a list of their own after the groups (`ModPreferences.lists`), and a list's
mods keep the one order all mods share, so a mod that changes groups keeps its place among its
neighbours. A mod whose tile is among the widgets is in no list; that it is there is the dashboard's to
know (`ModsModel.home(of:)`), and its size and look stay with the mod. `TileSurface` turns a finish, the mod's tint and whether it is on into what a tile is drawn
on: `quiet` is lit by the badge (`LampLight`) only while the mod is on, `solid` is filled then, and
`onTile` picks black or white labels by the luminance of the fill.

The grid of mods is a `TileGrid` like the dashboard's. A tile asks for the size the user chose, else
small for a mod without quick controls or with only a button with an icon, which fits its corner, and
medium for any other, read from the manifest so that a tile never changes size by itself; choosing that
size is no choice, so the tile follows an update of the mod. It draws what fits the columns it gets
(`ModTileControls`), and `FittedRow` shares the width among the controls by what their texts need.
The tile's button lies under its face (`tileButton`), whose texts let clicks through, so that a click on
the badge, which is the mod's switch, or on a quick control is theirs. In Customise the same grid holds every mod, hidden ones dimmed, and its
accessory under a tile's row is that tile's options. Moving a mod among the listed ones keeps the places
of ids that are not listed, as the dashboard does. Removing a mod forgets its entries.

`ModAppearance` resolves a mod's look over its manifest, and every view that names or draws an
installed mod uses it; the mod's colour reaches its controls through the `modTint` environment value.
A widget's own title, icon or colour still wins over the mod's. The install confirmation shows what
the package says it is, never the user's look. The menu bar icon's menu is built each time it opens
(`AppDelegate.makeMenu`) from `ModsModel.menuEntries`: the listed mods that have a switch or a quick
control shown, in the user's order, each with what its submenu holds. The mods beside the icon are
`ModsModel.menuBarReadings`, drawn with it as one template image whenever one of them changes. The ids of
those that show a value are the engine's `ModStore.watchedMods`: while such a mod is on, its `refresh`
schedule runs with the panel closed too, as with `background`.

A mod's `quick` controls are the controls of its page reduced to three kinds. A tile draws them with
the page's components (a toggle as a chip), as many as fit: two on a medium or large tile, four on a
wide one, two under each other on a tall one (one when it shows a value too), and on a small one a
first button with an icon, in its corner. The context menus draw them all as
SwiftUI menu items, the menu bar icon's submenu as `NSMenuItem`s that call `ModsModel.useQuickControl`.
Every button of a mod, on the page, a tile or a menu, goes through `ModsModel.press`, which asks a
`confirm` in the panel and, from
the menu bar icon's menu, first opens the panel on the mod's page; so do toggles and pickers whose
command needs administrator access the mod lacks.

## Readings of the Mac

`SystemMonitor` samples about once a second, only while the panel is visible, and only the metrics
of the widgets on the dashboard (`shownMetrics`, set by the dashboard): a metric that is not placed
costs nothing. A page that shows readings of its own, such as Mac Health, asks for them while it is on
screen (`startShowing`). Rates (CPU, network, disk) take a fresh baseline whenever sampling starts; slow
readings are taken less often (battery every 5 seconds, storage every 30, the primary interface's
name and address every 10 and only while something shows them). A chart's history starts empty with
its metric, so samples of an earlier opening never read as if they ran on into the new ones. GPU
utilisation, disk activity and the battery's health (its full charge over its design capacity, and
its cycles) come from the I/O Registry; the dashboard offers only the metrics this Mac reports. The
primary interface comes from the store's global IPv4 entry, or its IPv6 one on a network without
IPv4, and the interfaces' localized names are read again when one is asked for that they lack.

`ProcessMonitor` lists what runs by memory, CPU and energy, for the details of the dashboard, the
Mac Health page and the Processes page. It is demand-driven like the system monitor: views that show a
list start and stop it (counted, so several can want it), and it samples only while one wants it and
the panel is visible, every 2.5 seconds, off the main thread, with libproc. It groups processes the
way a person thinks of them: everything inside one outermost `.app` bundle, XPC services with the
app macOS holds responsible for them, and outside apps by program (`ProgramNaming`): the
executable's name, or for an interpreter that of the script it runs, so that three dev servers are
"vite" and not three rows called "node". For that the arguments of interpreters, and of nothing
else, are read once per process and dropped at once, for they can hold secrets. A group's id names
the program, not its processes, so it can be saved. Its role (`ProcessRules`) says what may be done
to it: apps and programs of the user are theirs to slow down and end; parts of macOS, other users'
processes and what Toolsy or a mod runs are only shown.

Memory is the physical footprint (Activity Monitor's Memory column), CPU is per core, energy is
what the kernel attributes to a process, in watts, where the Mac tells it. libproc tells a process
that is not root nothing about other users' processes, so while a CPU list is shown each sample
also runs `/bin/ps` (setuid root) once for their CPU time and reads the kernel's process table for
their owner and start. Their memory and energy are unknown, so only the CPU list ranks them.

`MemoryOptimizer` drives the **Free Up Memory** buttons. With the helper ready it asks
it to reclaim memory (below); with the helper missing or outdated it first asks in the panel and
installs it through `ModStore`, so the mods' access is refreshed too, and a dismissed password prompt
is an answer, not an error. The result is measured, before and a second after: what it calls freed
is the fall of memory used (never negative), what the apps gave back; the cached files are reported
apart, since clearing them frees nothing the system could not take at once; and the helper reports
which steps it carried out.

## Optimising the Mac

`MacConditionModel` puts how the Mac is doing into a headline and a sentence, from the readings the page
or the line on the dashboard asks for; both show the same one.

`ProcessControl` slows programs down and ends them, whoever asks: the pages or overload protection.
Slowed down is macOS's own background state (`setpriority` with `PRIO_DARWIN_PROCESS` and
`PRIO_DARWIN_BG`): the lowest priority, the efficiency cores alone on Apple silicon, throttled disk
and network. Nothing is suspended, for a stopped process holds locks and connections others wait
for. The state belongs to the process and not to Toolsy, which has consequences:

- It outlives Toolsy. `Slowed.json` is written before anything is slowed down, with the kernel's
  boot session, and the next launch undoes what it names. Quitting restores everything and waits
  for it.
- It is handed down to whatever the process starts and stays there when the parent is restored.
  Restoring a program therefore looks for its heirs (`SlowedLineage`: parents, process groups,
  responsibility).
- A process that is just starting another program can lose the restoring call, so what was restored
  is looked at again after one and ten seconds.
- What had it before from somebody else (`taskpolicy`, macOS itself) is not touched. What the user
  puts into it while something is slowed down cannot always be told apart, and may be taken out of it.
- What a slowed program runs as root (`sudo`) inherits it, and only root could take it out.

Each process is looked up again by pid, start time and name right before anything is done to it.
The app in front is never slowed down, and switching to a slowed app lifts it at once
(`AppActivity`, which follows the workspace's notifications). Every system call goes through
`ProcessCalls`; a debug run on scratch data gets `SimulatedProcessCalls`, which only pretends.

`OverloadGuard` is overload protection, off until switched on. It has a tolerant ten-second timer
only while it is on and somebody is at the Mac, and reads two numbers with it: how busy the
processors are, and the load. Only when those say overload does it sample the processes, with how
many threads of each wait for a core (`ProcessDemand`): in an overload the CPU a program gets says
little about what it asks for. `OverloadPolicy` decides, a pure state machine stepped with
readings: the heaviest first, one step at a time, never what is in front, was used in the last five
minutes, plays sound, keeps the display on (`PowerAssertions`), carries the network connections of
others (`ConnectionCarrier`), or is on the user's list. It restores after 30 seconds of calm, and
waits longer after each relapse.

`Advisor` turns samples into at most four suggestions for the Mac Health page, also pure. It
remembers the last samples, so that nothing comes and goes with every one, and offers for each
program the one action that helps most. There is no score.

`CleanUpModel` finds and removes files the user can do without, most of which programs make again by
themselves. The page shows what a scan found as a tile for each kind (`CleanUpSection`), which opens
its places, and offers three choices for all of it: what the scan recommends, everything, or nothing.
`CleanUpCatalogue` is a closed list of places below the home folder, each with what it costs to remove; no function that
deletes takes a path or URL from anywhere else. The engine works with open folders and not paths
(`OpenFolder`, `O_NOFOLLOW_ANY`), so a link put in the way after the scan leads nowhere.
`CleanUpRemover` checks that nobody uses an item, moves its contents aside into a hidden folder
within it, checks again, and only then deletes; if a program was faster, everything goes back. The
free space reported afterwards is measured, not added up. The user's own home folder can only be
had in a release build of the app; tests and debug runs get a folder of their own (`<data
root>/Home`), and one that is, holds or lies in the real one is refused.

`CleanUpDisk` moves what the user picks among apps and large files to the Trash, and only that. An `Item` is a path with the
identity of the file and of its folder: both are checked again when it is moved and when it is put back, no link is
followed on the way, and nothing is overwritten. `AppRemoval` walks the Applications folders itself, so a dropped or passed
path alone authorises nothing. It leaves Apple apps and Toolsy alone. An app can be removed on its own, but its data
requires a valid Apple-issued signature matching the bundle identifier and no other installed, registered or running copy.
The check skips executable and resource scans. Group containers stay in place, since another app’s extension can use them.
An exact bundle identifier selects a match by default. Name matches are listed unchecked.
`LargeFileScan` asks Spotlight for candidates and then looks at the files. A debug run has a Trash of its
own in the stand-in for the home folder.

## Tools

A tool is a tile that is there to be used: `tool:<kind>` among the widgets, `tool:<kind>:<argument>` for one that can be
there more than once (`Tool`). `ToolBehaviour` says what a click does: open a page, unfold, switch or act. `Toolbox` makes
their models once at launch. On scratch data each gets a stand-in for the Mac (`isSimulated`), so a debug run neither reads
the clipboard nor changes the sound, the appearance or the screen.

- **Clipboard.** Off until the user turns it on. macOS does not announce a copy, so `ClipboardModel` compares the
  pasteboard's change count every 0.6 seconds while somebody is at the Mac, and reads only what is new. What a program marks as
  concealed or transient, what comes from a password manager and what comes from an app the user excluded is never read.
  An entry's content is written once and only the small index changes afterwards; both are readable by the user alone and
  excluded from backups. Pasting for the user needs Accessibility, goes to the app that was in front, and only while
  the clipboard still holds what was chosen. Pasting in turn (`Turn`) puts the next entry on the clipboard only after the
  one before it was pasted. A pause ends at `pausedUntil`, kept in the settings of the history; what was copied meanwhile
  is never read.
- **Shelf and notes.** The shelf holds bookmarks, so a file that is moved is still found; removing it from the shelf
  leaves the file where it is.
- **Switches and actions.** Sound goes through CoreAudio. Dark Mode, Night Shift and locking the screen have no public
  interface: `DisplaySwitches` looks the private ones up when it needs them, and a switch that is not there is shown as
  unavailable. A screenshot is macOS's own `screencapture`; text is read from the picture in memory with Vision.
- **Network.** The speed test is macOS's `networkQuality`, run only when asked. Listening ports come with the
  processes of `ProcessMonitor`, and ending one goes through the same checks as on the Processes page.
- **Keys.** `HotKeys` registers combinations with Carbon, which needs no permission. None is set until the user wants one.

## Alerts, updates and the panel

`SystemAlerts` watches only the alerts switched on in Settings (`Settings.json` in the data root): a
memory-pressure dispatch source, the thermal state notification and power-source notifications are
created when their alert is switched on and released when it is switched off; the startup disk,
which reports nothing, is read at start, on wake and every 30 minutes through
`NSBackgroundActivityScheduler`. Each alert notifies once per episode and re-arms only past a margin,
and the pressure Toolsy's own memory reclaim holds is no episode. `UpdateChecker` asks GitHub's API
for the latest release shortly after launch and about daily through `NSBackgroundActivityScheduler`
while its setting is on (never on scratch data), compares the tag as a semantic version, and takes
from the release's files the app's archive `Toolsy-X.Y.Z.zip` and its signature `….zip.sig`, both
downloads of this repository's releases; a release without them is only linked to. It remembers the
version that ran last in `Settings.json`, so a newer one says once that Toolsy was updated, and the
version whose offer the user put away on the dashboard. `UpdateInstaller` installs one (below).
`ModNotifier` posts these, and overload protection's, in groups of their own; clicking one opens
the page that helps.

The panel closes when nobody can see it: the displays or the Mac going to sleep, the session
switching to another user. An outside press of the left button closes it on release, and only away
from the glass, so a file dragged from Finder can be dropped on it. After its open panel made Toolsy
the active app, activation goes back to the app that had it once the panel closes.

## Updating Toolsy

`UpdateInstaller` installs a new version when the user clicks Update and Restart, and only then is
anything downloaded. Nothing on disk changes until every check has passed:

1. The signature file comes first, at most 4 KB: JSON with the version, the archive's size and its
   SHA-256, and an Ed25519 signature of the three by the release key (`UpdateSignature`). Its public
   half is `ToolsyUpdatePublicKey` in Info.plist, sealed by the app's code signature like its code. The
   version must be the release's.
2. The archive is downloaded (`ReleaseDownload`, an ephemeral session like the check's) into a staging
   folder on the app's volume, refused as soon as more than the signed size is announced or arrives,
   and must have the signed size and SHA-256.
3. Only then is it unpacked, with `ditto` and without quarantine, and the app in it checked
   (`UpdateBundleCheck`): one real folder, not a link; this bundle identifier; the signed version; a
   minimum macOS this Mac meets; code for the architecture the app runs as; a code signature that
   seals every file of every architecture, and, when the running app is signed by a Developer ID
   team, by the same team.
4. Toolsy waits until no dialog is open and no mod, helper, memory reclaim, clean-up or quitting of
   apps is in progress, then the
   new app and the running one swap places in one `renamex_np(RENAME_SWAP)`: either is at the app's
   path at every moment, and the old one goes with the staging folder. The running process keeps what
   it has loaded.
5. A shell in a session of its own waits until Toolsy's process has exited and opens the app again,
   with the panel open if it was open, and Toolsy quits the normal way, stopping mods' services.

A copy that cannot replace itself says why and offers the download: one without the release key (a
bare executable), one macOS runs translocated from where it was downloaded, one on a read-only disk or
one that cannot swap, and one in a folder the user may not change. Only the download can be cancelled;
once checking has begun it runs to the restart or to a failure, and a failure leaves the app as it was.

What this defends against: whoever controls the network, GitHub's servers or the repository's
releases can withhold an update but not install one, nor an older release as a newer one. The
release key is the trust anchor: it is kept outside the repository by whoever publishes releases
(`scripts/release.sh` signs with it), and losing it means users update by hand once to a release
whose Info.plist names a new key. The helper accepts only the build that installed it, so after an
update macOS asks for the administrator password once more, when the helper is next needed.

## Privileged execution

```
/Library/PrivilegedHelperTools/app.toolsy.helper      the helper (root-owned)
/Library/LaunchDaemons/app.toolsy.helper.plist        starts it on demand for the Mach service
/Library/Application Support/Toolsy/                  root-owned store
    client-requirement                                code requirement the app must satisfy
    client-user                                       the user the helper works for
    Mods/<id>/                                        approved snapshots        (Mods and Data are
    Data/<id>/                                        TOOLSY_DATA_DIR of        readable by root only)
                                                      privileged commands
```

The helper is a launchd daemon started on demand and exiting when idle. It offers six
operations over XPC: list approved mods, approve (store a snapshot), revoke, run a privileged
command of an approved mod, reclaim memory, and uninstall itself.

Reclaiming memory is the one operation not tied to an approved mod. It runs `/usr/sbin/purge`
(flushes the disk cache), then `/usr/bin/memory_pressure -S -l warn -s 3`, which holds the system
at the *warn* memory-pressure level for three seconds: every process gets the standard warning, on
which the allocator returns free pages and apps drop caches they can rebuild. Nothing is terminated;
the *critical* level, on which apps may discard work in use, is never used. `memory_pressure` sets the
level back itself only when its sleep ends, so whenever it does not exit successfully the helper runs
`memory_pressure -S -l normal -s 0`. `memory_pressure` runs in a process group of its own, so the
helper dying does not take it along: it finishes its sleep and resets the level. The level stays at
*warn* (until the next reclaim or a restart) only if `memory_pressure` itself is killed after setting
it by something other than the helper's timeout.

Threat model: code running as the logged-in user must not be able to become root through
Toolsy without the user's consent.

- **Only the app can talk to the helper.** At install time the app's code directory hash is
  written to `client-requirement`; the helper rejects every XPC peer that does not satisfy
  `cdhash H"…"`. An ad-hoc signature is enough for this, and unlike a certificate-based
  requirement it cannot be satisfied by other code signed with the developer's own key. The
  cost: after the app is rebuilt or updated the helper must be re-authorised once.
- **Only for the user who installed it.** The installer also records that user's id, and the
  helper refuses peers running as anyone else: one user's administrator password must not give
  root to every account that can start the app. Another administrator of the same Mac takes
  the helper over by installing it again; the approvals of the previous user's mods end there.
- **The helper never executes user-writable files.** A mod is approved while it is being
  installed: the app reads the package into memory, checks it, builds the confirmation from
  those bytes and sends exactly those bytes over XPC. The helper writes them into its store and
  runs commands only from there, with the command definitions of the stored manifest.
- **Nothing is approved from a mod's folder.** That folder is writable by the user, and so by
  every mod and every other program running as the user. The app compares the digest of the
  installed files with the approved one; when they differ, the mod's privileged commands are
  refused, and the only way back is to install the mod again from a package. That is a
  deliberate act with its own confirmation, not a routine click on a familiar mod.
- **Approvals do not outlive their mods.** Removing a mod, or updating it to a version that runs
  nothing as root, revokes its approval. If the helper cannot be asked at that moment (it awaits
  an update), neither goes through, except a forced removal, which leaves the approval behind.
  Whenever the helper is reachable, the app revokes approvals that belong to no installed mod
  with privileged commands. That cleanup takes the approval only: whether a mod's folder exists
  is in the hands of every program of the user, and must not be enough to make root delete the
  mod's data.
- **Reclaiming memory takes nothing from the client.** The request has no parameters: the two
  programs, their absolute paths, argument lists, environment (`PATH` only), working directory and
  timeouts are constants in the helper, and their output only reaches the helper's log when a
  step fails. A client can only decide
  when it runs, and only one runs at a time (a second request is answered "busy"). The worst a
  hostile or buggy client that passed the checks above can do is run it repeatedly: a cold disk
  cache and apps rebuilding caches slow the Mac down, but no data is changed and no process is
  stopped.
- **What the app passes at run time is data.** The command input goes to the program's stdin
  and to `TOOLSY_*` variables, never into a command line. Privileged programs validate it.
- **A privileged command that has started runs to its end** (or its own timeout) even if the app
  quits or crashes meanwhile: a root program is never killed halfway through changing the system
  because its client went away. Requests that would pull its files from under it (removing the
  helper, replacing or revoking the mod's approval) are answered "busy" until it has finished. The
  same holds for a memory reclaim: the helper does not go idle and refuses its own removal over XPC
  in the middle of one. (Installing or updating the helper, which needs the administrator password,
  replaces the running helper without asking it, as it always has for privileged commands.)
- **The app is hardened.** It is signed with the hardened runtime and without
  `get-task-allow`, so other user processes cannot inject code into it to borrow its identity.
- Consent is the confirmation shown when a mod is installed, which lists the commands that will
  run as root; it is not a password prompt. This is the convenience the product is for; the
  residual risk is someone with control of the user's session clicking through that
  confirmation.
- The administrator prompt remains the trust boundary for the helper itself: whoever can replace
  the app on disk, or the helper inside its bundle (which the app then offers as an update), can
  make it ask for the password, as with any software that installs a privileged component.
  Toolsy does not try to defend a user who authorises a tampered app.

The helper is installed by a fixed script run once through the system administrator prompt.
Removing it (from Settings) needs no password: the helper deletes its own files.

## Performance rules

- No polling while the panel is closed, except what an enabled mod explicitly declares or the user has
  in the menu bar, the clipboard history while it is on (one number every 0.6 seconds while somebody is at the
  Mac), the disk alert while it is on (every 30 minutes), and the check for updates (about
  daily, unless off), both coalesced by `NSBackgroundActivityScheduler`; and overload protection while
  it is on (two numbers about every ten seconds while somebody is at the Mac, processes only in an
  overload).
- System metrics are sampled only while the panel is visible, and only those a widget on the
  dashboard or a page shows; processes only while a list of them is on screen, something is slowed
  down, or overload protection sees an overload.
- Charts are drawn with paths; no charting framework is loaded.
- Nothing that changes by itself animates in SwiftUI. A reading that ticks every second replaces
  its text at once (`tickingValue()`), and the motion that is worth seeing, a chart sliding by one
  sample or a gauge moving to its new value, is a Core Animation animation of a layer, which the
  render server runs. SwiftUI drives its animations from the app's process, a transaction per frame,
  so a handful of values animating every second keeps the panel busy all the time: the open, idle
  dashboard used 10.6 % of a core that way and uses 0.6 % now, a mod's page with three gauges and
  two charts fed every second 9.2 % and now 1.0 % (M4, release build, `top` over 10 s).
- Everything a mod does happens outside the app process.
