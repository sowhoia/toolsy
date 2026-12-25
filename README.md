# Toolsy

A menu bar app for macOS 15 and later. Its panel opens on a dashboard of the Mac — CPU, memory,
battery, network, storage, GPU and disk activity — that you arrange yourself, and below it a grid of
**mods**: small features you install from a file and switch on and off, such as keeping the Mac
awake or a focus timer. Mods can show switches, sliders, pickers, text fields, buttons, gauges,
charts and lists, put their own tiles on the dashboard, offer buttons, toggles and pickers right on
their tile and in the menu bar icon's menu, send notifications, and do their work with administrator
privileges without asking for the password every time.

Toolsy is native (Swift, AppKit, SwiftUI, Liquid Glass on macOS 26), has no third-party dependencies
and idles at zero CPU: nothing runs while the panel is closed except what a mod, an alert or Overload
Protection you switched on needs, a clean-up you started, and a check for updates about once a day
(which you can switch off).

## Install

**From a release.** Download the release archive from the repository's Releases page, unzip it and
move `Toolsy.app` to `/Applications`. It runs on Apple silicon and Intel Macs, and `SHA256SUMS`
beside it lists the checksum of every file of the release. If macOS refuses to open it the first
time because it cannot check it for malicious software, open **System Settings → Privacy &
Security** and click **Open Anyway**. From then on Toolsy updates itself (see [Updates](#updates)).

**From source.** Requires macOS 15 or later and Xcode 26 (or its command line tools).

```sh
scripts/install.sh       # builds, installs /Applications/Toolsy.app, restarts it
scripts/build-mods.sh    # builds the mods in Mods/ into dist/*.toolsymod
```

Toolsy starts at login (switch it off in its settings). To install a mod, drop its
`.toolsymod` file on the menu bar icon or the panel, press **+**, or double-click the file.
To remove one, open its page and choose **Remove mod…**.

## The dashboard

The panel opens on the name of the Mac, a line with its chip, thermal state and uptime, and a grid
of tiles, three columns wide. A tile reads like an instrument: a large figure inside a scale that runs
along the tile's own edge, or over a line that reaches from side to side. Click a tile to unfold its
details under its row: CPU lists the apps and the system's own processes (such as WindowServer) using
the most of it, memory the apps holding the most, the battery its cycles and how much it holds next
to when it was new, and the memory detail can also free up memory (below).

**Customise** (the grid button, or a tile's context menu) shows the same page with its tiles loose.
Under **Arrangement** you drag any tile where you want it, the widgets on the dashboard and the mods
anywhere (see [Your mods](#your-mods)); click one for its options or remove it with the badge on its
corner, and add widgets from the list underneath. A tile is small, medium or wide (one, two or three
columns), or tall or large (one or two columns and two rows). A chart is an area, a line or bars; a
gauge runs along the edge, lies under the figure as a scale, fills the tile up or is a round dial; the
CPU and the GPU can be drawn both ways. Under **Look** you choose, for all tiles at once, the face of
the figures (extended, plain, rounded, mono or serif), the style of the gauges and the finish of the
mods' tiles, and whether the header names the Mac.

The built-in widgets are CPU, Memory, Battery (on a Mac with one), Network, Storage, GPU and Disk
Activity. The dashboard measures only the widgets on it, and only while the panel is open.

Mods can add widgets of their own. A mod's widgets are placed on the dashboard when the mod is
installed for the first time; afterwards you switch each one on or off on the mod's page or in the
list of Customise. A mod's widget unfolds the quick controls the mod gives it, or opens the mod's page;
its context menu opens the mod or turns it on or off.

## Freeing up memory

The memory detail has a **Free Up Memory** button. It flushes the disk cache and then puts the Mac
under brief, mild memory pressure for three seconds, which is how macOS itself asks every app to
return memory it can do without. It closes nothing and never uses the level at which apps may drop
work in use. Afterwards it says how much memory the apps gave back, measured a second later as the
fall of Memory used, and how far the file cache shrank. That cache is memory macOS hands out the
moment anything needs it, so clearing it gains nothing by itself, and the Mac reads those files from
disk again. It needs Toolsy's administrator helper: the first time, Toolsy asks whether to install
it, and macOS asks for your password once.

## Optimising the Mac

The gauge button at the top of the dashboard, or **Optimise…** in the menu bar icon's menu, opens a
page that says in words how the Mac is doing, shows the processor, memory and startup disk, and
lists what would help. There is no score, and nothing is offered that does not help: each
suggestion comes with its numbers, what it costs and the one button that does it.

- **Apps not used for a while** that hold memory, to quit together or one by one. Never one that
  plays sound, keeps the display on or is working.
- **Programs left running** although what started them has ended, such as development servers of a
  Terminal window that was closed: which folder they run in, since when and how much they hold, to
  stop one or all.
- **A program working hard in the background**, to slow down.
- **Memory is short**, with what holds the most, and **the startup disk is nearly full**, with the
  way to Clean Up.

**Processes** lists every app and program by CPU, memory or energy (in watts, where the Mac tells
it), and searches them. Programs are grouped and named after what they run: “vite · node ×3” rather
than three rows called node. Click one to see what it is, and to slow it down, quit or stop it, or
reopen an app that has grown too large. What belongs to macOS or runs as another user is listed
too, as it is what uses the CPU, and left alone.

**Slow Down** gives a program the lowest priority: on Apple silicon it runs on the efficiency
cores, and its disk access waits for everybody else's. It goes on working, only slower, without
heating the Mac or holding up what you do. **Full Speed**, switching to the app, or quitting Toolsy
brings it back; if Toolsy ever crashes, its next start does. Only what the program runs as root,
through `sudo`, is out of Toolsy's reach and stays slow until it ends.

**Overload Protection**, off until you switch it on, does that by itself. When far more work is
waiting than the processor can do, it slows down the programs that ask for the most, never the app
you are using or have just used, one that plays sound or keeps the display on, or one you told it
to leave alone, and brings them back once there is room. It says so once, with a notification.
Programs that run at a low priority already give way by themselves, so it does not count them.
While nothing is wrong it reads two numbers every ten seconds and nothing else. A command in a
Terminal window is a program of its own, not a part of Terminal: tell Toolsy to leave it alone if
you wait for it.

**Clean Up** finds files you can do without: Xcode's build data, the caches of package managers and
apps, browsers for tests, downloaded models and old logs. Each line says what removing it costs;
only what comes back by itself or nobody needs any more is ticked. You choose what goes; what a
running program is using cannot be chosen. It deletes nothing else and nothing without asking, and
says afterwards how much more free space the disk really has.

## Alerts

Settings has four alerts, each off until you switch it on: memory pressure getting high, the Mac
getting hot, the battery at 20 % or less while on battery power, and less than 10 GB free on the
startup disk. Each notifies once when its condition starts and again only after it has cleared. They
follow the system's own events; only the disk, which reports nothing, is looked at when its alert is
switched on, on wake and about every half hour. An alert that is off costs nothing.

## Updates

Toolsy checks for a new version shortly after it starts and then about once a day, says so once
with a notification, and offers it at the top of the panel and in Settings. **Update and Restart**
downloads it, checks it, puts it in the place of the running app and opens the new version, which
says what it was updated from; **What's New** opens the release's page. Put the offer away with its
cross and the panel offers the next version again; Settings keeps offering this one. Nothing is
downloaded before you click, and nothing changes until every check has passed:

- the release's archive must carry a signature by Toolsy's release key, whose public half is in the
  app (`ToolsyUpdatePublicKey` in its Info.plist), over the version, the size and the SHA-256 of
  exactly that archive;
- the app in it must be Toolsy in that version, for this Mac and its version of macOS, with an
  intact code signature, by the same Developer ID team once Toolsy is signed with one;
- Toolsy waits until no dialog is open, no mod or helper is being installed and no clean-up is
  removing files, and the new app takes the old one's place in a single rename, so one or the other
  is there at every moment.

A copy that cannot replace itself (one macOS runs from where it was downloaded, or one in a folder
you may not change) offers the download instead and says why. The check asks GitHub's API for the
latest release of this repository and sends nothing about you: an `Accept` header,
`Toolsy/<version>` as its user agent and a fixed language, without cookies or a cache; downloading
the update sends the same. Switch off **Check for Updates Automatically** in Settings to stop
checking, or use **Check Now**. After an update, macOS asks once more for the administrator password
the next time the helper is needed (see [Administrator access](#administrator-access)).

Settings also has **Copy Diagnostics**: text for a bug report with the versions, this Mac, the mods
and what they ran lately, never their settings or what they printed.

## Mods

A mod is a folder with a `mod.json` manifest and, optionally, the programs it runs. Toolsy
renders the manifest natively and starts the programs on demand, in their own processes — a
mod is never loaded into the app, can be written in any language, and costs nothing while it
is off.

Mods in this repository:

| Mod | What it does |
| --- | --- |
| [`Mods/keep-awake`](Mods/keep-awake) | Keeps the Mac awake for a while or until switched off, optionally with the display on. |
| [`Mods/timer`](Mods/timer) | A focus timer: work and break phases with a notification when each ends. |
| [`Mods/network-info`](Mods/network-info) | Addresses, router, DNS and Wi-Fi details of the current connection, read locally. |
| [`Mods/showcase`](Mods/showcase) | A harmless demo of every part of the mod format. |

Each mod's README says what it runs and what it never does. `scripts/build-mods.sh` packs them all.

Installing asks first, and the confirmation says what matters: every mod runs its own programs with
your permissions, so it can open and change your files and use the network; which commands run as
root, for a mod that has them; and who signed the package. An author can sign packages with a key
of their own, and Toolsy remembers which key signed each installed mod: an update signed by another
key, or not signed at all, comes with a warning that it may not be from the same author, as does an
update that names another author.

### Your mods

The mods are tiles in a grid like the dashboard's, a bento box you arrange yourself. The round badge of
a mod is its switch: a click turns the mod on or off, and while it is on the badge is a lamp that lights
the tile in the mod's colour; one that is off keeps its icon, unlit. A square badge marks a mod without a
switch. A click anywhere else on a tile opens the mod's page.

A mod can put a few **quick controls** on its tile: buttons, toggles and pickers for what you do with it
most, such as resetting the timer, copying the address or choosing how long to keep the Mac awake. A
medium tile shows two of them along its bottom and a wide one four, or one alone at its end; where their
texts do not all fit, buttons and then toggles show their symbol alone. A small tile shows a button with
an icon in its corner. A tall or large tile also shows a value the mod measures, with its chart or gauge.
A mod starts as a small tile when it has no quick control or only such a button, and as a medium tile
otherwise.

**Where a mod is** you decide by dragging its tile in Customise: into another place of its list, into
one of your groups, or onto the dashboard among the widgets.

- **New Group** makes a list with a name of your own. Each list, and the one of the mods in no group, is
  a **Grid** of tiles, a **List** of rows or **Icons**, four badges to a row, and stands above or below
  the widgets. Deleting a group keeps its mods.
- The eye on the corner of a tile hides a mod you rarely open. It keeps working and keeps its widgets,
  and waits in **Hidden** at the end of the list.
- **In the Menu Bar**, among a tile's options, shows the mod's icon beside Toolsy's, with its value if you
  like: a timer's time left, a VPN's latency. A value there stays fresh with the panel closed, so its mod
  reads it as often as it does with the panel open, while the mod is on.

**How a mod looks** is set on its **Appearance** page, from its tile's options, its context menu or its
page, with a live preview:

- **Look**: a name, a colour (one of the palette, any point of the spectrum or a hex value) and an icon
  (one of those offered or any SF Symbol by its name). They apply wherever Toolsy shows the mod, and
  each falls back to the mod's own, which **Use the Mod's Own Look** brings back. The mod's page then
  names it as its author did under your name.
- **Tile**: a finish, **Quiet** (lit only while the mod is on), **Tinted**, **Solid** or **Outline**,
  which wins over the one of all tiles; its size; and what it shows: the status, the quick controls, and
  which value, drawn how.
- **Place**: the same places as above, without dragging.

A right click on the menu bar icon lists the mods that have a switch or quick controls, but the hidden
ones, ticked while on: one click switches a mod that has only its switch, and a mod with quick controls
has a submenu with its switch, its quick controls and a way to its page. Nothing of this needs the panel
open.

## Writing mods

`toolsy-mod` writes, checks, runs and packs mods without the app. It ships inside Toolsy:

```sh
alias toolsy-mod=/Applications/Toolsy.app/Contents/Helpers/toolsy-mod
toolsy-mod new my-mod --template widget     # a working mod to start from: basic, switch, service, widget
toolsy-mod validate my-mod                  # the checks installing runs, and likely mistakes
toolsy-mod run my-mod read                  # one command, run exactly as Toolsy runs it
toolsy-mod preview my-mod                   # what the quick controls, page and widgets show for a state
toolsy-mod pack my-mod -o my-mod.toolsymod
toolsy-mod keygen author.key                # once: a key to sign your mods; keep it private
toolsy-mod pack my-mod --sign author.key    # a signed package
```

**Developer mode**, a switch in Toolsy's settings, helps while you work on an installed mod: Toolsy
reloads a mod when its `mod.json` changes and restarts its service when its other files change, and
each mod's page ends with a Reload button, its folder and its recent runs with their errors.

Two documents describe mods:

- [docs/MOD_FORMAT.md](docs/MOD_FORMAT.md) — the format, for people.
- [docs/MOD_AUTHORING_FOR_AI.md](docs/MOD_AUTHORING_FOR_AI.md) — a self-contained specification for
  AI models that write mods. Give it to the model together with a sentence describing the mod you
  want; it tells the model how to choose the mod's shape (and which actions deserve quick controls),
  write it from a template, check every command with `toolsy-mod`, and hand you the files, the packed
  mod and what it runs. If the model cannot run commands, it gives you the exact `toolsy-mod` commands
  to run and asks for their output.

## Administrator access

Some mods must act as root. The first time you install one, Toolsy installs a small helper;
that is the only time macOS asks for an administrator password. Installing such a mod is what
allows it: the confirmation lists the commands that will run as root, and from then on the mod
works without prompts. Freeing up memory uses the same helper.

The helper starts on demand and exits when idle. It accepts requests only from the build of
Toolsy it was installed by, and it runs only the copy of a mod it stored when you installed it.
If the files of an installed mod are changed later, its root commands stop until you install
it again from its file. After Toolsy itself is updated or rebuilt the helper has to be
authorised once more. Remove the helper from Toolsy's settings; that needs no password. The
design and its threat model are described in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Where things are

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/Toolsy/Mods/` | Installed mods, one folder each |
| `~/Library/Application Support/Toolsy/State/` | Each mod's settings and switch position |
| `~/Library/Application Support/Toolsy/Data/` | Each mod's own files |
| `~/Library/Application Support/Toolsy/Run/` | The running service of each mod, so a crash leaves none behind |
| `~/Library/Application Support/Toolsy/Signers/` | The key that signed each installed mod, for mods that came signed |
| `~/Library/Application Support/Toolsy/Dashboard.json` | The dashboard's widgets, the mods' tiles among them, their order and options, and the face of the figures and the style of the gauges |
| `~/Library/Application Support/Toolsy/ModPreferences.json` | The order of the mods, the hidden ones and those in the menu bar, your groups, the style and place of each list, the size, finish, parts and value of each tile, and the names, colours and icons you gave them |
| `~/Library/Application Support/Toolsy/Settings.json` | The alerts switched on, overload protection and the programs it leaves alone, whether to check for updates and the version that ran last |
| `~/Library/Application Support/Toolsy/Slowed.json` | The programs slowed down now, so that a crash leaves none of them slow; there only while there are any |
| `~/Library/Application Support/Toolsy/DeveloperMode` | Present while developer mode is on |
| `/Library/PrivilegedHelperTools/app.toolsy.helper` | The helper (only after administrator access was set up) |
| `/Library/LaunchDaemons/app.toolsy.helper.plist` | Its launchd job |
| `/Library/Application Support/Toolsy/` | The copies of mods allowed to run as root |

To uninstall: remove the helper in Toolsy's settings, quit Toolsy, then delete
`/Applications/Toolsy.app` and `~/Library/Application Support/Toolsy`.

## Development

```
Package.swift            the app (target Toolsy)
Sources/Toolsy/          shell, design system, dashboard, system readings, mods UI
Packages/ToolsyShared/   the contract: mod format, command protocol, process runner
Packages/ToolsyEngine/   mod runtime and the toolsy-mod tool
Packages/ToolsyPrivileged/  the root helper, its XPC interface and client
Mods/                    mods maintained here
scripts/                 build-app.sh, build-mods.sh, install.sh, release.sh, sign-update.swift,
                         make-icon.swift
docs/                    MOD_FORMAT.md, MOD_AUTHORING_FOR_AI.md, ARCHITECTURE.md
.github/workflows/       ci.yml: what every push and pull request is checked with
AGENTS.md                the rules for coding agents working on this repository
```

```sh
swift test                                          # app
(cd Packages/ToolsyShared && swift test)
(cd Packages/ToolsyEngine && swift test)            # also checks the docs and every mod in Mods/
(cd Packages/ToolsyPrivileged && swift test)
scripts/build-app.sh --debug                        # build/Toolsy.app
```

`scripts/build-app.sh` builds universal binaries (arm64 and x86_64) and keeps their debug symbols in
`build/*.dSYM`; `--native` builds a release for this Mac's architecture only, `--debug` builds a debug
app for this Mac only, and `--app-only` skips the embedded helper and `toolsy-mod`. It signs ad hoc by
default; set `TOOLSY_SIGN_IDENTITY` to a Developer ID Application identity to sign with it and a
secure timestamp.
`scripts/release.sh` makes a release from a commit tagged `vX.Y.Z` whose version Info.plist,
`ToolsyVersion.swift` and the newest heading of the changelog agree on: it builds and checks the
app, notarizes and staples it with the notarytool profile `TOOLSY_NOTARY_PROFILE`, packs the mods and
writes the archive, `SHA256SUMS` and the release notes to `dist/release/`, keeping the debug symbols
there unpublished; `--publish` creates the GitHub release (`--ad-hoc`, `--skip-notarization` and
`--allow-beta` exist for trying it out). It also signs the archive for the updater with the release
key, `~/.config/toolsy/update-signing.key` unless `TOOLSY_UPDATE_KEY` names another file: a key made
once with `toolsy-mod keygen`, kept out of the repository, whose public half is
`ToolsyUpdatePublicKey` in `Resources/Info.plist` (`swift scripts/sign-update.swift --public-key
<key>` prints it). Keep a backup of it: installed copies refuse an update signed with any other key
and only link to its page. To move to a new key, publish one release signed with the old key whose
Info.plist names the new one. CI runs the four test suites,
ShellCheck, `scripts/build-mods.sh`, each mod's `test.sh` and a universal build on macOS 26. The mods'
`build.sh` pack the same bytes from the same sources. `swift scripts/make-icon.swift` regenerates the
app icon. Each mod in `Mods/` has a
`test.sh` that runs its commands as Toolsy does. The engine's tests require every mod there to
translate all of its text into Russian, with an entry even
for text that reads the same (`"macOS": "macOS"`). The mod format, the `toolsy-mod` command line and
the files on disk are contracts: existing mods and saved state must keep working.

The documentation is in English; the app is in English and Russian
(`Resources/ru.lproj/Localizable.strings`).

## License and security

Toolsy is released under the [MIT License](LICENSE). To report a vulnerability, see
[SECURITY.md](SECURITY.md).
