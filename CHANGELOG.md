# Changelog

All notable changes to Toolsy are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.4.0] - 2027-01-02

Tools for the small things of the day, pages for the dashboard, and a window with room for all of it.

### Tools

- **Clipboard** keeps what you copy, once you turn it on: text, links, colours, pictures and files. Search
  it, pin entries, save snippets, copy several at once or paste them one after the other. A quick list opens
  at the pointer over any app. Pause the history or leave an app out of it. Copies from password
  managers are never read, and the history stays on your Mac, out of backups.
- **Shelf** holds files on their way from one place to another. Drop them on the menu bar icon, then drag
  them out together, share, compress or convert them, read the text in a picture or combine them into a PDF.
- **Notes** takes a thought or a checklist.
- **Network** measures your speed with macOS's own test and shows your addresses, the programs listening on
  ports and the charge of your headphones, keyboard and mouse.
- Tiles that act: volume and microphone, Dark Mode, Night Shift, a screenshot, text from the screen, the
  colour picker, the lock, the screen saver, ejecting disks, clocks of other cities, and your apps, sites
  and shortcuts.

### Dashboard and window

- Up to six pages, each with a name and a symbol. The page **Tools** is there from the start, also on a
  dashboard you arranged, and ready-made sets fill a new one.
- A bar at the bottom of the panel leads to the dashboard, Mac Health, Processes and Clean Up.
- Toolsy also opens in a window, full screen, with all its pages in a sidebar.
- **⌘K** finds a page, an app, a note or a copy, and works out a sum.
- Global keys of your own, in **Settings → Shortcuts**. None is set until you want one.
- CPU, memory, network and battery can stay in the menu bar, with Toolsy's icon or without it.
- A tile is resized by its corner in Customise, and the catalogue of tiles has a search and categories.
- The standard look is plainer: simple figures, and gauges drawn as a bar. The looks of 1.3.0 are still in
  **Look**, and so is the switch for the new line that says how the Mac is doing.

### Cleaning up and protection

- **Apps** removes a program with the files it left behind, and **Large Files** finds what takes the most
  room. Both only move to the Trash, and both can be undone. Apple's apps stay, and data is offered only for
  an app whose signature proves whose it is.
- **Clean Up** groups what it found by kind, and chooses what it recommends, everything or nothing at once.
- **Antivirus** scans files with ClamAV, if you have installed it, when you ask for it. It leaves every file
  in place. It also shows whether Gatekeeper, System Integrity Protection and FileVault are on.

### Subscriptions

- **Subscriptions** keeps what you pay for regularly: a calendar of payments, the total of a month by
  currency, and a reminder before a payment if you want one.

### Fixes

- Checking an update's signature no longer holds up other work of the app.
- Compiles with Xcode 26 again, as well as with Xcode 27.

Going back to 1.3.0: the dashboard shows its first page there without the tiles of the tools, and the
clipboard, the shelf, notes and subscriptions stay on disk unused.

## [1.3.0] - 2026-12-26

A new look with much more of it yours to choose, and pages that help the Mac when it is busy, short of
memory or full.

### Optimising the Mac

- **Optimise**, a new page behind the gauge button of the dashboard: how the Mac is doing in words,
  and what would help it, each suggestion with its numbers and the one button that does it: apps
  not used for a while, programs left running, a busy program in the background, short memory, a
  full disk.
- **Processes**, a new page with everything that runs, by CPU, memory or energy, with a search.
  Programs outside apps are grouped and named after what they run (“vite · node ×3”). Slow one
  down, quit or stop it, or reopen an app.
- **Slow Down** gives a program the lowest priority and, on Apple silicon, the efficiency cores
  alone. It goes on working; switching to it or quitting Toolsy brings it back to full speed.
- **Overload Protection**, off until you switch it on, slows down the heaviest programs in the
  background while far more work is waiting than the Mac can do, and brings them back by itself.
- **Clean Up** removes caches, build products, browsers for tests and old logs, and says of each
  what removing it costs. It deletes nothing without asking, leaves alone what is in use, and
  measures what the disk has gained.
- The alerts about memory, heat and the disk open the page that helps.

### Dashboard

- A new look. A tile is an instrument: the scale of a gauge runs along the tile's own edge, a line
  reaches from side to side, and figures are large and wide, as on the face of a watch. When the panel
  opens the gauges come up like needles as the ignition is turned. Tiles are clear glass, lit from above.
- **Look** in Customise changes all tiles at once: five faces for the figures, and gauges along the edge,
  as a scale, as a level that fills the tile or as a dial. Each widget can have a style of its own, and
  the CPU and the GPU can be drawn as a chart or as a gauge.
- Two new sizes, tall and large, take two rows.
- A chart fills its tile from the first second instead of growing in from the right.
- The header names the Mac, with its chip, thermal state and uptime below. The standard layout is new
  too; a dashboard you arranged stays as it is.

### Your mods

- Customise is the page itself with its tiles loose: drag a mod into another place, into another list or
  among the widgets. The page scrolls when a tile is held at its edge.
- Groups: lists of mods with a name of your own. Each list is a grid, rows or, new, icons, and stands
  above or below the widgets.
- A mod can be in the menu bar beside Toolsy's icon, with the value it measures.
- Tile finishes, for all tiles or one mod: quiet, tinted, solid or outline. The light of a mod's badge
  spreads over the tile as the mod is switched on.
- Tall and large tiles show a value the mod measures, which one and how it is drawn is yours to choose,
  and each tile can leave out its status, its quick controls or its value.
- Quick controls share their row by what their texts need, and show their symbol where there is no room,
  instead of ending in "…". A tile no longer says its status twice.
- Appearance has a live preview, any colour from a spectrum or a hex value, and any SF Symbol by name.
  The size of a mod's tile moved there from its page.

### Mod format

- `refresh` also runs with the panel closed while the user has the mod's value in the menu bar and the
  mod is on.

Going back to 1.2.1: a dashboard with a tall or large tile shows the standard layout there, a mod whose
tile was among the widgets is back in the list, and groups, finishes and the menu bar are ignored.

## [1.2.1] - 2026-12-25

A hardening release: the administrator helper, the mod packages, updates and the panel check more of
what they are given, and a number of races are gone.

### Security

- Installing the administrator helper checks the binary's SHA-256 as root before it replaces the
  installed one.
- A `.toolsymod` with unsafe paths, links or special files is turned away before anything is written
  to disk, and a file name holding wildcard characters can no longer make another archive be checked
  instead. Signature and key files are read only if they are regular files.
- The helper refuses XPC messages whose collections hold unexpected types instead of crashing.
- Toolsy opens a release page only if it is on this repository's releases at GitHub.

### Fixes

- Closing the panel while mods are queued for installing no longer asks about the next one on the
  closing panel.
- A tile can be dragged when a tile's options are open above it.
- Services: a restart that was cancelled no longer stops a service switched on again, and stopping or
  quitting waits until the processes of a service that had exited are gone.
- A failed install no longer leaves an administrator approval behind.
- Charts, gauges and rates cope with readings that are not numbers.
- On an IPv6-only network, Network Info 1.1.2 shows the stable address rather than a temporary one,
  and it accepts VPN service names with `.` and `_`.
- Keep Awake 1.1.2, Focus Timer 1.1.2 and Showcase 2.1.2 refuse numbers with a leading zero, which
  the shell read as octal.
- Versions with prerelease parts are ordered as Semantic Versioning orders them.
- VoiceOver and Reduce Motion are honoured in more of the controls.

### Mod format

- `lifecycle.refresh.every` is at most 604800 seconds, and `args` and `shell` may not contain a NUL
  character.
- `TOOLSY_VALUE` is not set for a value longer than 32 KB; it is still on standard input.

## [1.2.0] - 2026-12-01

The mods are a bento grid of tiles you switch with a click on their badge, Toolsy runs on macOS 15
Sequoia too, and the app does less work for the same panel.

### Mods

- The list of mods is a grid of tiles in the dashboard's three columns instead of a full-width card
  per mod, so many more mods fit without scrolling. A mod without quick controls, or with only a
  button with an icon, starts as a small tile and any other as a medium one; each can be made small,
  medium or wide.
- A mod's round badge is its switch: a click turns the mod on or off, and while it is on the badge is
  lit and the tile glows in its colour, as in Control Center; a spinner shows while it changes. A
  square badge marks a mod without a switch. A click elsewhere on the tile opens the mod's page.
- A medium tile shows two quick controls along its bottom and a wide one four; a small tile shows a
  button with an icon in its corner. The context menu has them all, and a toggle cut short by a
  narrow tile says all of its label in its tooltip.
- Customise arranges the mods as it arranges the dashboard: drag a tile to another place, click it
  for its size, whether it is listed and its appearance, or hide it with the eye in its corner. The
  size is also in the mod's context menu and on its page.
- The styles of the list are now Grid and List. The Cards of 1.1.1 become the grid; their order,
  hidden mods and looks are kept. `ModPreferences.json` keeps the sizes in `tileSizes`.

### Compatibility

- Toolsy runs on macOS 15 Sequoia too. There the panel is drawn on the system's regular material:
  Liquid Glass needs macOS 26.

### Performance

- Readings are taken off the main thread, and a reading that did not change no longer redraws
  anything; the battery's health and cycle count are read once a minute.
- A tick of a mod's state no longer redraws the dashboard: a widget's `when` is evaluated by the mod,
  and the grid changes only when it flips.
- Templates and expressions are parsed from UTF-8 in one pass: 1 000 renders of a page of 40
  controls take 0.10 s instead of 0.17 s (debug build, M4, `TOOLSY_BENCHMARK=1 swift test
  --filter renderingAPageOfFortyControls`).
- Charts and gauges rebuild their shapes only when their size, form or colour changes; the CPU
  detail's per-core bars are one layer-backed view; the list of processes renders once per sample.
- Keep Awake 1.1.1 and Focus Timer 1.1.1 no longer start `jq` for every report, Network Info 1.1.1
  asks `scutil` once, and Showcase 2.1.1 reads its traffic with one `netstat`.
- The helper's connection no longer stays open for an hour after a call, and a mod's folder is
  hashed in chunks instead of read whole.

### Fixes

- On macOS 27 the battery detail shows the full charge again: the system moved the battery's
  capacities into `BatteryData`.
- Network Info 1.1.1 names the Wi-Fi security on macOS 27 ("WPA3 Transition" instead of "Pairport
  Security Mode WPA3 Transition").
- Diagnostics no longer turn a folder whose name starts with the home folder's into `~`
  (`/Users/al` in `/Users/alice`).
- Toolsy hides its panel at once when the Mac sleeps or Toolsy quits, instead of leaving the end of
  its animation for later.

### Build and release

- `scripts/build-app.sh` compiles the app, its helper and `toolsy-mod` together, once per
  architecture, and `--native` builds a release for this Mac only; `scripts/install.sh` uses it.
- The example mods are built in parallel, and every package is the same byte for byte wherever it is
  built.

## [1.1.1] - 2026-11-19

The list of mods shows which are on and is yours to arrange: rename, recolour, reorder and hide
mods, show the list compactly, and use a mod's switch and quick controls from its card or from the
menu bar icon's menu.

### Mods

- The list shows which mods are on: a mod that is on glows in its colour, with a lit badge and a
  switch in its colour; one that is off keeps its icon, unlit.
- Appearance, from a mod's page or its context menu: a name, a colour and an icon of your own, used
  wherever Toolsy shows the mod, each falling back to the mod's own.
- Customise (formerly Edit Widgets) arranges the mods too: drag them into order, hide some, and show
  the list as cards or as compact rows. Hidden mods keep working and wait, folded, at the end of
  the list. The arrows beside + lead there, and so does a mod's context menu, which also turns the
  mod on or off and hides or shows it.
- Quick controls: a mod can put up to four buttons, toggles and pickers under its name, on its card,
  in its context menu and in the menu bar icon's menu, to use them without opening its page. Keep
  Awake offers its duration and the display, Focus Timer Reset, Network Info Copy Address.
- The menu of a right click on the menu bar icon switches mods on and off without the panel; a mod
  with quick controls has a submenu with its switch, its quick controls and a way to its page.
- A mod's widget on the dashboard opens the mod, switches it or uses its quick controls from its
  context menu.
- The choices are kept in `ModPreferences.json` in the data root; removing a mod forgets them.

### For mod authors

- `quick` in `mod.json`: up to four `button`, `toggle` and `picker` controls with the rules they have
  on the page. They count toward the 200 controls of a manifest and are translated like the page.
  Toolsy 1.1.0 ignores the field.
- `toolsy-mod preview` shows the quick controls above the page, and `validate` checks them and warns
  about them like the page's controls.
- docs/MOD_FORMAT.md describes quick controls, and docs/MOD_AUTHORING_FOR_AI.md tells a model when a
  mod deserves them and what the user can change about a mod.
- Keep Awake 1.1.0, Focus Timer 1.1.0, Network Info 1.1.0 and Showcase 2.1.0 have quick controls.

## [1.1.0] - 2026-11-17

Toolsy updates itself in one click, warns about memory pressure, heat, a low battery and a nearly
full disk, runs on Intel Macs, and shows who signed a mod before it is installed.

### Dashboard

- Alerts in Settings, each off until switched on: memory pressure getting high, the Mac getting hot,
  the battery at 20 % or less on battery power, less than 10 GB free on the startup disk. Each
  notifies once when its condition starts and again only after it has cleared. They follow the
  system's events; only the disk is looked at, every 30 minutes while its alert is on.
- The CPU detail lists other users' processes too (WindowServer, `mds_stores`, …), read with `ps`
  while the list is shown.
- The battery detail shows the cycle count and the full charge as a share of the design capacity.
- Free Up Memory reports what the apps gave back (the fall of Memory used) and, apart, how far the
  file cache shrank, instead of the rise of free memory, which was mostly the flushed cache.
- Read-ahead file pages are no longer counted as both cached files and free memory.
- The "Last minute" charts start afresh when the panel opens instead of running on from an earlier
  opening.
- The network detail finds the interface of an IPv6-only network and names adapters plugged in
  after launch; GPU memory is shown in binary units like all other memory.
- VoiceOver announces the result of Free Up Memory, a copy and a dialog, and reads the network chart
  in the unit chosen for it.

### Panel

- A mod's file can be dropped on the open panel: a click elsewhere closes the panel on release, and
  only away from it.
- The panel closes when the displays or the Mac go to sleep or another user takes the Mac, so
  nothing is measured while nobody can see it.
- The page behind a dialog no longer takes Return or ⌘[; Esc while an input method composes text
  goes to the field; after the open panel, the app that was active gets activation back.

### Updates and settings

- Toolsy checks GitHub for a new version shortly after it starts and about once a day, says so once
  with a notification, and offers it at the top of the panel and in Settings. Update and Restart
  downloads it, checks that Toolsy's release key signed exactly that archive and that it holds Toolsy
  in that version for this Mac, puts it in the place of the running app in one step and opens the new
  version, which says it was updated. Nothing is downloaded before the click, and a copy that cannot
  replace itself offers the download instead. The requests identify nothing but the version of
  Toolsy. Switch the check off in Settings, or check now.
- Copy Diagnostics in Settings: text for a bug report, without mods' settings or output.

### Mods

- The install confirmation says of every mod that its programs run with your permissions, shows who
  signed the package, and warns when an update is signed by another key, is not signed while the
  installed version is, or names another author.
- Signed packages: `toolsy-mod keygen` makes a key and `toolsy-mod pack --sign` signs with it. Toolsy
  verifies the signature and refuses a package changed after it was signed.
- `toolsy` in `mod.json` names the oldest Toolsy a mod works with; `toolsy-mod --version`.
- What a command leaves running is stopped when it exits, so neither its timeout nor the helper's
  lock is outlived by a process it started.
- Every command gets `LANG=en_US.UTF-8`, in Toolsy and in `toolsy-mod run` alike. A state value over
  32 KB, or past 256 KB of them, reaches commands only on standard input: one long value made every
  command of its mod fail with "Argument list too long".
- A package whose `when` or JSON is nested thousands of levels deep no longer crashes Toolsy before
  its confirmation.
- At most 64 lines of a service wait to be applied, where a runaway service could hold gigabytes.
- Reloading, removing and updating one mod at the same time no longer runs two copies of it, revives
  a mod being removed or deletes the update; the helper's status after an update is no longer
  overwritten by an earlier check.

### toolsy-mod

- `pack -o` must name a `.toolsymod` file and replaces no folder: `-o dist` deleted a folder of that
  name with everything in it. A packed folder leaves out `.git`, `.hg`, `.svn` and `.toolsymod` files,
  and the same files always make the same archive.
- An archive's folder entries no longer count against the file limit, and `--option=` with an empty
  value no longer takes the next argument.

### Build and release

- The app, its helper and `toolsy-mod` are universal binaries, for Intel Macs on
  macOS 26 too; the bundle is 11.0 MB, where 1.0.0, for Apple silicon alone, was 5.4 MB.
- `scripts/release.sh` builds, checks, notarizes and packs a release with `SHA256SUMS`, signs the
  app's archive for Toolsy's updater, and keeps the debug symbols for crash reports.
- `scripts/build-app.sh` stops when a build fails, where it packed the previous binaries, and signs
  with a secure timestamp when given an identity.
- CI on macOS 26; the helper's tests no longer fail now and then; ShellCheck finds nothing.
- The example mods call `/usr/bin/jq` and pack reproducibly; the format document's examples check
  their input before using it.
- An MIT license and a security policy.

## [1.0.0] - 2026-11-16

The first public release: a menu bar app for macOS 26 with a dashboard of the Mac and mods.

### Dashboard

- A Liquid Glass panel under the menu bar icon opens on a line about the Mac (model, chip, system,
  uptime, thermal state) and a grid of widgets.
- Built-in widgets for CPU, Memory, Battery, Network, Storage, GPU and Disk Activity; a Mac shows
  only those it can measure.
- Edit Widgets: drag tiles into place, choose a tile's size, chart style and whether the network
  rate is shown in bytes or bits, remove tiles, add them back, hide the line about the Mac, or reset
  to the standard layout. The layout is kept across restarts.
- Click a tile to unfold its details under its row. The CPU and Memory details list the apps that
  use the most CPU or memory, counted the way Activity Monitor does; the Memory list can ask an app
  to quit, after a confirmation.
- Mods can add their own widgets: a value with a small chart or level bar, and quick controls when
  unfolded. A mod's widgets appear on the dashboard when it is installed for the first time, and
  are switched on and off on its page.

### Memory

- Free Up Memory in the Memory detail: flushes the disk cache and asks every app, through a
  three-second mild memory warning, to return memory it does not need. No app is closed.
- The result says how much more memory is free, measured a second later, and whether everything
  could be done.
- The first time, Toolsy offers to install its administrator helper; macOS asks for the password
  once.
- The Memory detail also shows cached files and free memory.

### Mods

- Install a mod by dropping its `.toolsymod` file on the menu bar icon or the panel, with the **+**
  button, or by double-clicking it; remove it from its page.
- Mods show switches, sliders, steppers, pickers, text fields, buttons, values, facts in rows, text,
  gauges, charts, lists and foldable sections, all drawn natively, and run their work in their own
  processes, so a mod cannot slow Toolsy down and costs nothing while it is off.
- Mods can answer the Mac waking, the network or the power source changing and Toolsy starting, and
  can show notifications, which open the mod's page when clicked.
- Mods appear in your language when they include a translation; Keep Awake, Focus Timer, Network
  Info and Showcase are in English and Russian.
- Mods that need administrator access run their commands through a helper installed once; the
  installation confirmation lists every command that will run as root, and a mod whose files are
  changed afterwards loses that access until it is installed again.
- Included mods: Keep Awake (keeps the Mac awake for a while or until switched off), Focus Timer
  (work and break phases with notifications), Network Info (addresses, router, DNS and Wi-Fi,
  read locally) and Showcase (every part of the format).

### For mod authors

- `toolsy-mod` ships inside Toolsy (`Toolsy.app/Contents/Helpers/toolsy-mod`): `new` writes a
  working mod from a template (basic, switch, service, widget), `validate` runs the checks of
  installing and points out likely mistakes, `run` runs one command exactly as Toolsy does and
  explains what Toolsy makes of its output, `preview` prints what the page and widgets show for a
  state, `pack` writes the `.toolsymod` file.
- The mod format ([docs/MOD_FORMAT.md](docs/MOD_FORMAT.md)): widgets, system events,
  notifications, localization, template paths and filters (sizes, rates, durations, times, dates,
  relative times, arithmetic, text and lists), arithmetic and `contains` in expressions, pickers
  fed from state, value formats for gauges and charts, foldable sections, copy buttons, tooltips.
- Developer mode in Settings: an installed mod reloads when its manifest changes and restarts its
  service when its other files change, and its page shows a Reload button, its folder and its
  recent runs with their errors.
- [docs/MOD_AUTHORING_FOR_AI.md](docs/MOD_AUTHORING_FOR_AI.md): a self-contained specification to
  give an AI model that writes a mod for you.

### Performance

- Toolsy idles at zero CPU with the panel closed: readings are taken only while the panel is open,
  only for the widgets on the dashboard, and processes only while a list of them is shown.
- The open, idle dashboard uses about 0.6 % of one core, and a mod's page with three gauges and two
  charts updated every second about 1 % (M4, release build, measured with `top` over 10 s): moving
  charts and gauges are animated by the system's render server, not by the app.
- The app bundle is 5.4 MB.

### Fixes

- The panel stays in place and inside its glass when its height changes, such as when opening
  Settings or a tile's details.
- An idle network or disk reads "0 KB/s" instead of "Zero KB/s".
