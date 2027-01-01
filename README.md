# ![Toolsy, a menu bar toolkit for macOS](docs/images/toolsy.webp)

<p align="center">
  Spot busy apps, free up space and pin a focus timer to your menu bar.
</p>

<p align="center">
  <a href="https://github.com/sowhoia/toolsy/releases/latest"><strong>Download</strong></a>
  &ensp;<a href="#install">Install</a>
  &ensp;<a href="#mods">Mods</a>
  &ensp;<a href="#writing-mods">Write&nbsp;a&nbsp;mod</a>
</p>

<p align="center">
  <img src="docs/images/dashboard.webp" width="348"
       alt="Toolsy in dark mode with seven live system widgets, Focus Timer and Keep Awake">
  <img src="docs/images/customise.webp" width="322"
       alt="Customise in light mode with a live preview of number styles, gauges and mod tiles">
</p>

## Install

**macOS 15 or later** · Apple silicon and Intel · English and Russian

1. Download the Toolsy ZIP from the [latest release](https://github.com/sowhoia/toolsy/releases/latest).
2. Unzip it, move `Toolsy.app` to `/Applications` and open it.
3. Click the wrench and screwdriver in the menu bar. To try [Focus Timer](Mods/timer), drag
   `timer.toolsymod` from the same release onto the icon and review the installation prompt.

Toolsy opens at login by default. You can turn this off in **Settings → Open at Login**.

<details>
<summary>If macOS blocks the first launch</summary>

Check that the archive came from the release page and matches its entry in `SHA256SUMS`.
If you trust the download, open **System Settings → Privacy & Security** and choose **Open Anyway**.

</details>

<details>
<summary>Build from source</summary>

Use Xcode 26 or later, or the corresponding Command Line Tools. Run these commands from the repository root.
The install script replaces any existing copy in `/Applications` and starts the new one.

```sh
scripts/install.sh
scripts/build-mods.sh
```

The second command packs and validates the [included mods](Mods) and puts the `.toolsymod`
files in `dist/`. To build without installing, see [Development](#development).

</details>

## The dashboard

Click a tile to open its details below the row. **CPU** shows the busiest apps and system
processes. **Memory** ranks apps by RAM use. **Battery** shows cycle count and capacity.
You can also track network traffic, free space, GPU and disk activity.

Choose **Customise** with the button at the top of the dashboard or by right-clicking a tile.

- **Arrangement** lets you drag a timer next to the CPU chart, give a graph a full row or add a
  widget from the list. Click any tile to change its size and style.
- **Look** changes the figures, gauges and mod tiles together. Try a dial, a scale or a gauge
  around the edge of each tile. Turn off **Device Info** to hide the Mac model, chip, thermal
  state and uptime.

Add pages with **+** and name them. The page **Tools** is there from the start, and a ready-made set fills a new one.

Dashboard sampling stops when you close the panel. Mods, alerts, Overload Protection, clipboard history, a clean-up
in progress and update checks can still run in the background.

## Tools

- **Clipboard** keeps what you copy once you turn it on: text, links, colours, pictures and files. Search it, pin what
  you need, save templates, copy several entries at once or paste them one after the other. The quick list opens at the
  pointer over any app. Pause the history for a while or leave an app out of it. Copies from password managers are never
  kept, and everything stays on your Mac.
- **Shelf** holds files on their way from one place to another. Drop them on the menu bar icon, then drag them out
  together, share, compress or convert them.
- **Notes** takes a thought or a checklist without opening another app.
- **Network** measures your speed, shows your addresses, the programs listening on ports and the charge of your devices.
- **Tiles that act**: volume and microphone, Dark Mode, Night Shift, a screenshot, text from the screen, the colour picker, the
  lock, ejecting disks, clocks of other cities, your apps, sites and shortcuts.

Press **⌘K** to find a page, an app, a note or a copy, and to work out a sum. The button in the bottom right corner opens
Toolsy in a window. Set global keys in **Settings → Shortcuts**, and choose there which readings stay in the menu bar.

## Optimising the Mac

Click the headline above the dashboard or the gauge in the bar at the bottom, or right-click the
menu bar icon and choose **Optimise…**.
Toolsy shows what’s keeping your Mac busy and suggests actions based on current readings.

- **Processes** lets you search by name and sort by CPU, memory or energy use. You can quit an
  idle app, stop a leftover development server or slow down a background job while it finishes.
- **Clean Up** finds caches, Xcode build data, test browsers, downloaded models and old logs.
  See what you’ll need to rebuild or download again before you confirm. Toolsy skips files
  in use and measures how much space you freed. **Apps** removes a program with the files it left behind and
  **Large Files** finds what takes the most room. Both go to the Trash and can be undone.

<details>
<summary>Slow Down and Overload Protection</summary>

**Slow Down** lowers a program’s priority for CPU, disk and network access. On Apple silicon,
it runs on the efficiency cores. The job keeps running and may take longer. Choose **Full Speed**,
switch to the app or quit Toolsy to restore its priority. After a crash, Toolsy restores it on
the next launch. A child process running as root can stay at low priority until it exits.

**Overload Protection** is off by default. When the CPU queue gets too long, it temporarily slows
heavy background programs and restores them as the queue clears. It skips apps you’re using or
just used, programs playing audio or keeping the display awake, and anything you’ve excluded.
To protect a long-running command, exclude the command itself. Toolsy treats it separately from Terminal.

</details>

<details>
<summary>What Free Up Memory does</summary>

In **Memory** or **Optimise**, **Free Up Memory** uses the administrator helper to flush the file
cache and ask apps to release memory through a three-second memory pressure warning. Apps stay open.

Toolsy reports the drop in memory use separately from the drop in cached files. macOS can already
reclaim the cache on demand. Clearing it may mean reading those files from disk again.

</details>

## Mods

A mod adds a tool to the panel. Install one by opening a `.toolsymod` file, dropping it on the
panel or menu bar icon, or clicking **+**. The round badge switches a mod on or off. Click
anywhere else on the tile to open its controls.

<p align="center">
  <img src="docs/images/focus-timer.webp" width="336"
       alt="Focus Timer counting down a work session with Pause and Reset controls">
  <img src="docs/images/keep-awake.webp" width="336"
       alt="Keep Awake set to one hour with the option to keep the display on">
</p>

| Mod | What you can do |
| --- | --- |
| [Focus Timer](Mods/timer) | Set work and break lengths and get notified when each ends. |
| [Keep Awake](Mods/keep-awake) | Prevent idle sleep for a set time or until switched off. Keep the display on if needed. |
| [Network Info](Mods/network-info) | Check your address, router, DNS and Wi-Fi details locally. Copy an address in one click. |
| [Showcase](Mods/showcase) | Try the controls, charts and widgets available to mod authors. |

**Install only mods you trust.** A mod’s programs can read and change your files and use the network.
The confirmation shows the signing key’s fingerprint for signed packages and lists any commands that
will run as administrator. Toolsy warns if an update changes the named author, changes the signing key
or drops a previous signature.

<details>
<summary>Arrange mods and pin controls to the menu bar</summary>

Right-click Toolsy’s menu bar icon to reset a timer or change how long your Mac stays awake.
For a countdown beside the icon, select the timer tile in **Customise** and choose
**In the Menu Bar → Icon and Value**. The countdown stays current while the mod is on,
even with the panel closed.

- Drag tiles onto the dashboard or into a **New Group**. Each group can appear above or below the
  widgets as a **Grid**, a **List** or **Icons**. Deleting a group keeps its mods.
- Open **Appearance** to change a mod’s name, icon, colour and finish. Choose which controls and
  readings appear on the tile. Larger tiles can show a chart or gauge.
- Click the eye to hide a mod without stopping it. Find it again under **Hidden**. To uninstall it,
  open its page and choose **Remove Mod…**.

Toolsy adds a mod’s widgets on first install. Manage them in **Customise** or on the mod’s page.

</details>

<details>
<summary>Administrator access</summary>

Installing a mod with administrator commands authorises those commands to run as root without
further prompts. The first time a mod or **Free Up Memory** needs the helper, macOS asks for
your administrator password.

The helper starts on demand and exits when idle. It accepts requests only from the build of Toolsy
that installed it and runs only the copy of the mod it stored at installation. If the mod’s files
change, reinstall it from its package to restore administrator access.

After updating or rebuilding Toolsy, authorise the helper again when prompted. You can remove it
in **Settings** without a password. See [Privileged execution](docs/ARCHITECTURE.md#privileged-execution)
for the design and threat model.

</details>

## Writing mods

A mod is a folder with a `mod.json` manifest and any programs it calls. Define controls, charts
and widgets in the manifest. Toolsy renders them natively and runs commands in separate
processes, so you can use any language.

Use the `toolsy-mod` command bundled with Toolsy to build a battery widget. In a new folder,
create the mod, preview it with a reading from your Mac and pack it for installation.

```sh
alias toolsy-mod=/Applications/Toolsy.app/Contents/Helpers/toolsy-mod
toolsy-mod new my-mod --template widget
toolsy-mod validate my-mod
reading=$(toolsy-mod run my-mod read --json | /usr/bin/jq -ce '.output.patch')
toolsy-mod preview my-mod --state "$reading"
toolsy-mod pack my-mod
```

Open `my-mod.toolsymod` to install it. Turn on **Settings → Developer Mode** to reload the installed
mod when its manifest changes and restart its service when other files change. The mod’s page shows
its folder, a **Reload** button and recent runs with any errors.

- [Mod format](docs/MOD_FORMAT.md) covers the `basic`, `switch`, `service` and `widget` templates,
  controls, events and command protocol.
- [Authoring guide for AI](docs/MOD_AUTHORING_FOR_AI.md) is a self-contained specification.
  Give it to a model with a description of the mod you want. It includes steps to build,
  test and package the mod.

<details>
<summary>Sign a mod for distribution</summary>

Create a private key once, outside the mod folder. Back it up and use the same key for updates.

```sh
toolsy-mod keygen author.key
toolsy-mod pack my-mod --sign author.key
```

</details>

## Settings and updates

Toolsy checks GitHub shortly after launch and about once a day. Select **What’s New** to read the
release notes or **Update and Restart** to download and install the update. Dismiss the banner
to skip this version on the dashboard. The update stays available in **Settings**.

<details>
<summary>Alerts for memory, heat, battery and disk space</summary>

In **Settings**, choose when to get notified. The four alerts cover high memory pressure, a hot
Mac, 20% battery or less while unplugged, and less than 10 GB free on the startup disk.

All are off by default. Each fires once until the condition clears. Toolsy listens for system events
and checks disk space when you enable its alert, on wake and about every 30 minutes.

</details>

<details>
<summary>Update checks, verification and diagnostics</summary>

In **Settings**, turn off **Auto-check for updates** or choose **Check for updates**. The request
uses `Toolsy/<version>` as its user agent and a fixed language, with no cookies or cache.

Before replacing the app, Toolsy verifies the release signature, archive size and SHA-256,
then checks the app’s identity, version, code signature and compatibility with your Mac.
It waits for operations such as mod installation and file removal to finish. If Toolsy cannot
replace itself, **Download Update** opens the release page. See [Updating Toolsy](docs/ARCHITECTURE.md#updating-toolsy)
for the full sequence.

**Copy Diagnostics** includes version numbers, Mac details, installed mods and recent commands.
It excludes mod settings and command output.

</details>

<details>
<summary>Files on disk and uninstall instructions</summary>

Toolsy keeps your files in `~/Library/Application Support/Toolsy/`. Two files store your layout.
`Dashboard.json` holds the widgets, tile positions, figures and gauges. `ModPreferences.json`
holds your groups, menu bar items, hidden mods and tile styles.

| Path | Contents |
| --- | --- |
| `Mods/` | Installed mods, one folder each |
| `State/` | Each mod’s settings and switch position |
| `Data/` | Each mod’s own files |
| `Run/` | Records of running mod services for crash recovery |
| `Signers/` | Public keys for installed mods from signed packages |
| `Settings.json` | Alerts, Overload Protection, its exceptions, menu bar readings, recent commands and update settings |
| `Shortcuts.json` | Your global keys |
| `Clipboard/` | The clipboard history and snippets, readable only by you and left out of backups |
| `Shelf.json`, `Shelf/` | The list of files on the shelf, and the ones that exist only there |
| `Notes.json` | Your notes |
| `SpeedTests.json` | The last 30 speed tests |
| `Subscriptions.json` | Your subscriptions and the payments recorded for them |
| `Slowed.json` | Programs to restore to full speed after a crash |
| `DeveloperMode` | Present while Developer Mode is on |

The optional helper lives at `/Library/PrivilegedHelperTools/app.toolsy.helper`. Its launchd job
is `/Library/LaunchDaemons/app.toolsy.helper.plist`. The helper stores approved copies of mods
in `/Library/Application Support/Toolsy/`.

To uninstall Toolsy, remove the helper in **Settings** if present, quit the app and delete
`/Applications/Toolsy.app`. Delete `~/Library/Application Support/Toolsy/` only if you also want
to remove your mods, settings and saved data.

</details>

## Development

Toolsy uses Swift, AppKit and SwiftUI, with Liquid Glass on macOS 26 and later. It has no
third-party dependencies. Start with the [architecture guide](docs/ARCHITECTURE.md) and
[repository rules](AGENTS.md).

<details>
<summary>Source layout and tests</summary>

| Source | Responsibility |
| --- | --- |
| [Toolsy](Sources/Toolsy) | Menu bar, dashboard, system readings, optimisation and mod controls |
| [ToolsyShared](Packages/ToolsyShared) | Manifest format, command protocol and process runner |
| [ToolsyEngine](Packages/ToolsyEngine) | Mod runtime and `toolsy-mod` |
| [ToolsyPrivileged](Packages/ToolsyPrivileged) | Administrator helper, XPC interface and client |
| [Mods](Mods) | Mods maintained in this repository |
| [Scripts](scripts) | Build, install, release and icon generation |

```sh
swift test --no-parallel
(cd Packages/ToolsyShared && swift test)
(cd Packages/ToolsyEngine && swift test)
(cd Packages/ToolsyPrivileged && swift test --no-parallel)
scripts/build-app.sh --debug
```

[CI](.github/workflows/ci.yml) runs these tests, ShellCheck, a universal build on macOS 26,
mod packaging and each mod’s `test.sh` on pushes and pull requests to `main`. The engine tests
check the mod documentation and validate every mod, including its Russian translations.

Documentation is in English. App translations live in
[Localizable.strings](Resources/ru.lproj/Localizable.strings). Each mod provides its own
`localizations`. Keep the mod format, `toolsy-mod` commands and files on disk compatible with
existing mods and saved state.

</details>

<details>
<summary>Build options and releases</summary>

`scripts/build-app.sh` builds a universal `build/Toolsy.app` for arm64 and x86_64 and keeps
debug symbols in `build/*.dSYM`. Use `--native` for a release build for this Mac, `--debug` for a
local debug build or `--app-only` to omit the helper and `toolsy-mod`. Signing is ad hoc by default.
Set `TOOLSY_SIGN_IDENTITY` to a Developer ID Application identity for a secure timestamp.

Run `swift scripts/make-icon.swift` to regenerate the app icon. Each mod’s `build.sh` packs the
same bytes from the same sources.

[The release script](scripts/release.sh) requires a clean tree and a `vX.Y.Z` tag matching
`Info.plist`, `ToolsyVersion.swift` and the newest dated entry in the [changelog](CHANGELOG.md).
It builds and verifies the app, notarises and staples it using `TOOLSY_NOTARY_PROFILE`,
signs the update archive and packs the mods.

The updater’s public key is `ToolsyUpdatePublicKey` in `Resources/Info.plist`. The release script
reads its private key from `~/.config/toolsy/update-signing.key` unless `TOOLSY_UPDATE_KEY`
specifies another file. Keep the key backed up, outside the repository and reserved for real
releases. The [signing script](scripts/sign-update.swift) refuses a key that does not match
the public key in the app. Installed copies need an update signed with the key they already trust.

Find the ZIP, its `.sig` file, mods, `SHA256SUMS`, release notes and debug symbols in
`dist/release/`. Use `--publish` to create the GitHub release. The debug symbols stay local.
The `--ad-hoc`, `--skip-notarization` and `--allow-beta` flags do not skip the update key check.

</details>

## License and security

Toolsy is released under the [MIT License](LICENSE). To report a vulnerability, see
[SECURITY.md](SECURITY.md).
