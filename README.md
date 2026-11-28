# skey

skey lets you control the mouse from the keyboard on macOS: labels on clickable elements, text search,
vim-key scrolling, a screen grid, free cursor movement and labels on windows.

Version 0.2. Code structure and the exact behavior of every mode are described in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Screenshots

| Hints | Search |
|---|---|
| ![Labels on clickable elements](docs/screenshots/hints.png) | ![Text search](docs/screenshots/search.png) |
| **Grid** | **Subgrid** |
| ![Screen grid](docs/screenshots/grid.png) | ![Subgrid of the selected cell](docs/screenshots/grid-subgrid.png) |
| **Pastel preset** | **Scroll** |
| ![Grid with the Pastel preset](docs/screenshots/grid-pastel.png) | ![Scroll areas](docs/screenshots/scroll.png) |
| **Window switcher** | **Free mode** |
| ![Labels on windows](docs/screenshots/windows.png) | ![Free mode indicator](docs/screenshots/free.png) |

The screenshots are rendered by `skey-probe render-*` on a synthetic desktop.

## Install

With [Homebrew](https://brew.sh) (Homebrew 7 asks you to trust a third-party tap first):

```bash
brew tap wyarniko/tap
```

```bash
brew trust --tap wyarniko/tap
```

```bash
brew install --cask skey
```

The cask also links `skeyctl` into your PATH and clears the quarantine flag. Upgrade with
`brew upgrade --cask skey`.

Or by hand: download `skey-vX.Y.Z-macos-arm64.zip` from [Releases](https://github.com/wyarniko/skey/releases), unzip
it and move `skey.app` to `/Applications`. Release builds are for Apple Silicon, ad-hoc signed and not
notarized, so macOS blocks the first launch. Clear the quarantine flag once (or right-click the app →
Open):

```bash
xattr -dr com.apple.quarantine /Applications/skey.app
```

Then grant Accessibility access when skey asks (see below).

## Build and run

Requires macOS 13 or later and Xcode with Swift 6. On some machines a plain `swift` is not the Swift
toolchain (for example python-swiftclient), so all commands go through `xcrun`.

```bash
xcrun swift build
```

```bash
xcrun swift test
```

Build the app at `build/skey.app` (`skeyctl` is bundled inside):

```bash
./scripts/build-app.sh debug
```

Build, quit the running skey and open the new build:

```bash
./scripts/run.sh
```

skey lives in the menu bar and has no Dock icon.

## Accessibility access

skey needs access in System Settings → Privacy & Security → Accessibility. On first launch a window
guides you there and closes itself once access is granted.

By default the build is signed ad-hoc, so macOS treats every rebuild as a new app. The skey switch in
the list stays on, but access stops working. After a rebuild, remove skey from the list with the "−"
button and add `build/skey.app` again. To avoid this, sign the build with a stable certificate:

```bash
SKEY_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/build-app.sh debug
```

## Hotkeys

The defaults are chosen not to collide with other popular keyboard-mouse utilities. "Tap" means pressing
and releasing a modifier on its own. Everything can be changed on the Hotkeys tab in Settings.

| Mode | Default |
|---|---|
| Hints | tap right ⌘ |
| Scroll | ⌥⇧J |
| Grid | tap right ⌥ |
| Free mode | ⌥⇧M |
| Search | ⌥⇧/ |
| Window switcher | ⌥⇧W |

Pressing the same hotkey again closes the active mode. Another mode's hotkey switches to it.
With Hyperkey on (see below), combos like Caps Lock + letter are shown as "Hyper K".

### Hints

Short labels appear over the clickable elements of the active app. Letters come from the alphabet
`sadfjklewcmpgh`. Latin labels also work while a non-Latin layout (for example Russian) is active.

| Key | Action |
|---|---|
| label letters | click the element |
| ⌘, ⇧, ⌥ or ⌃ with the last letter | click with that modifier, e.g. ⌘-click opens a link in a new tab |
| Backspace | erase the last letter |
| Tab, ⇧Tab | change the action: left, right, double, middle click, move the cursor |
| Return | toggle chain clicks, where labels reappear after each click |
| / | switch to search |
| Esc | exit |

The "Show labels on" setting on the Hints tab chooses where labels appear: on all displays, only on
the display with the cursor, or only on the display of the active window. In "display with the cursor"
mode, if the active app has no windows there, the app of the topmost window on that display gets the
labels.

### Search

Type text: elements of the active app whose name contains it get labels. The best match is
highlighted. Non-Latin text is searched as is. If you type a word in the wrong layout ("ghbdtn"
instead of "привет"), skey finds it too.

| Key | Action |
|---|---|
| text | search and highlight the best match |
| ⇧ + label letter | click the element with that label |
| Tab, ↓, ⌃N / ⇧Tab, ↑, ⌃P | next / previous match |
| Return | left-click the highlighted match |
| ⇧Return, ⌥Return, ⌘Return, ⌃Return | right click, move the cursor, ⌘-click, double click |
| Backspace, ⌥Backspace, ⌘Backspace | erase a character, a word, everything |
| Esc | exit |

On the Search tab you can turn on an automatic click when a single match is left.

### Scroll

| Key | Action |
|---|---|
| j k h l or arrows | scroll while the key is held |
| ⇧ with them | scroll faster |
| d, u | half a page down or up |
| gg, G | to the top or the bottom |
| Tab, ⇧Tab, ⌃n, ⌃p | next or previous scroll area |
| 1–9 | pick an area by number |
| Esc | exit |

### Grid

The screen is split into 5×3 cells, and selection takes three steps:

1. The first key from `qwertasdfgzxcvb` picks a large cell.
2. The second key from `yuiophjkl;nm,./` picks a cell inside it. A 3×3 subgrid opens over it.
3. The third key from `wersdfxcv` performs the action in that part of the subgrid. Space performs it
   in the center of the cell.

| Key | Action |
|---|---|
| level keys | pick a cell; on the last step, perform the action |
| last key held + arrows | nudge the point inside the cell; the action runs when the key is released |
| Space | perform the action at the current point; before a cell is picked, under the cursor |
| arrows | move the point, bigger steps with ⇧ |
| Backspace | undo the last pick |
| Tab, ⇧Tab | change the action: clicks, move the cursor, drag |
| Return | continuous mode: the grid stays open after a click |
| [ and ] | move the grid to the neighboring display |
| Esc | exit, releasing the button if a drag is in progress |

The Grid tab sets:
- how many keys a selection takes (1, 2 or 3);
- which action to start with (click, right click, move the cursor and others);
- the nudge step of a held key;
- switching to free mode after moving the cursor;
- a separate grid layout per display and for portrait displays;
- **Backdrop opacity** (`grid.backdropOpacity`, 0–100 %) — opacity of the backdrop: cell fills, the
  dimming around the selected cell and the dark plates under letters. Lower values show more of the
  screen and the click target. As the plates fade, letters get a dark outline so they stay readable on
  any background. Lines, letters and the cursor marker do not fade;
- **Label size** (`grid.labelScale`, 50–200 %) — letter size relative to the automatic size, which
  depends on the cell size;
- **Opacity** (`grid.opacity`) — opacity of the whole grid including letters.

The "Quick select + free mode" button sets up this scheme: two keys move the cursor, then free mode
takes over.

A few more things can be turned on:
- **Hold keys** (`general.holdKeys`) work in the grid and in hints. A modifier held on the last key
  changes the action. For example: left ⌥ moves the cursor, left ⌘ starts a drag, right ⌘ right-clicks.
  Such a modifier is not passed to the click; the others are, as usual (⇧-click and so on).
- **Grid commands** (`grid.keys`): move the cursor without clicking, continuous mode, cycle the action
  level (subgrid → 2 → 1), neighboring display and opacity ± 10 %. Each one gets a combo or a modifier
  tap, e.g. tap left ⌥, tap left/right ⇧, `1`, `2`, ↑/↓. A tap that is also a global hotkey runs the
  grid command inside the grid. So a left ⌥ tap moves the cursor inside the grid and toggles free mode
  outside it.
- **"Hold the acting key to nudge"** (`grid.holdToNudge`). When off, the last key acts as soon as it
  goes down.
- **"Display the grid was last on"** monitor option (`grid.monitor: lastUsed`). The grid opens where it
  was last time.

### Appearance

The look of the grid, hint labels and the free mode dot is set on the Appearance tab. Start from a
preset:
- **skey dark** — the default look;
- **skey light** — light plates and dark letters;
- **Pastel** — pastel cells, thin white lines and yellow labels;
- **High contrast** — yellow lines and a large bold font.

After any change a Modified mark appears next to the preset. Reset to Preset brings the preset back.

What can be customized:
- **Cells:** a set of colors (up to 12), checkerboard or blocks in reading order, block size.
- **Lines:** style (lines, corner dots, crosses, none); color, width and outline for large cells,
  small cells and the subgrid.
- **Highlight:** dimming around the subgrid, its letter color, fill and border of the selected cell.
- **Letters:** colors of normal, first and typed letters, shadow, outline, size relative to the cell.
- **Plates under letters:** color, border, padding, corner radius.
- **Grid font:** any installed family (with a "monospaced only" filter), weight, italic, vertical
  offset.
- **Grid cursor:** radius and a color per action: click, right click, move, drag, other.
- **Hint labels:** background (gradients allowed), border, text, typed letters, corner radius, shadow,
  font.
- **Free mode dot:** size, offset from the cursor, colors for the normal state, a held button and
  scrolling.

On the right there is a full-size preview using your grid layout. Above it you can switch the
selection step (Start, Cell, Subgrid), the cursor action and a dark background under the overlay. The
overlay picks up the new look the next time a mode opens.

The theme on the Hints tab changes only the label colors. If the colors match no theme, it shows
Custom.

In `config.json` the look is stored under the `appearance` key. Only the differences from the preset
are written:

```json
"appearance": {
  "basedOn": "pastel",
  "grid": { "font": { "weight": 200 }, "cursor": { "radius": 7 } }
}
```

Presets: `skeyDark`, `skeyLight`, `pastel`, `highContrast`. Colors are written as `"#RRGGBBAA"`.
`#RGB`, `#RRGGBB` and an `[r, g, b, a]` array with values 0–1 are also accepted when reading. An
invalid value is replaced by the preset's value. A config without `appearance` opens as skey dark,
with label colors from the older `hints.theme`.

> An older skey build does not know about `appearance` and drops it the first time it saves the
> config. Restart the new build before editing the look.

### Free mode

The cursor moves while a direction key is held and accelerates smoothly.

| Key | Action |
|---|---|
| i j k l or arrows | move the cursor; two keys at once move diagonally |
| ⇧ + i j k l | jump to the screen edge |
| Space | left button: held while the key is held (dragging works the same way) |
| r, e, q, w | right, middle, "back", "forward" buttons |
| m , . / | scroll up, down, left, right |
| s, d, f | faster (held together, faster still) |
| a | slower, for precise pointing |
| Esc | exit |

Pressing Space again quickly gives a double and triple click. ⇧, ⌥, ⌘ and ⌃ held while pressing a
button are passed to the click. Combos with ⌘ and ⌃ (⌘C, ⌘Tab) reach apps as usual.
The mode turns itself off after a period of inactivity or when a click lands in a text field.
Speed, acceleration, smoothing, keys and the cursor indicator are set on the Free mode tab.

### Window switcher

Every visible window on the current desktop, on all displays, gets a letter. The letter brings the
window to the front. ⇧ with the last letter also moves the cursor to the window (or doesn't, if moving
is turned on in Settings). Backspace and Esc work as in hints mode.

If you open the switcher while Mission Control is showing, labels appear on window and desktop
thumbnails. Hints and search also switch to the window switcher while Mission Control is open. Mission
Control exposes this data through an undocumented interface, so this part may stop working on newer
macOS versions. The "Start in Mission Control" option on the Windows tab opens the switcher every time
Mission Control opens. It is off by default.

### Cursor after a click

The "After a click" setting on the General tab decides what happens to the cursor after clicks in
hints, search and grid:
- leave it in place;
- move it back to where it was;
- park it at the screen edge.

macOS does not let a background app hide the cursor, so skey moves it to a screen edge that has no
Dock and no neighboring display. The cursor avoids the top edge and the corners so that menus and hot
corners do not trigger. After a click on a menu the cursor stays put, otherwise the menu would close.

### Hyperkey

The "Caps Lock as Hyperkey" option on the General tab turns Caps Lock into Hyper: held Caps Lock acts
as ⌃⌥⇧⌘ at once. A short Caps Lock press can send Esc. No sudo, Karabiner or extra permissions
needed.

How it works: skey uses `hidutil` to remap Caps Lock to F18 and adds the four modifiers to keys while
F18 is held. The remap applies system-wide until reboot. skey removes it when the option is turned off
and when skey quits, and sets it again on launch.

Limitations:
- Caps Lock no longer toggles capitals or switches the input source ("Use Caps Lock to switch to and
  from ABC"). Switch input sources with ⌃Space or Globe.
- Only apps that read modifiers from the event itself see Hyper. Shortcut-recording fields (e.g. in
  Keyboard Maestro) and mouse clicks with Caps Lock held do not see it.
- Hyper does not work in password fields: macOS does not hand those keys over.
- Do not combine it with Hyper from Karabiner-Elements or Homerow, or with a Caps Lock remap in
  System Settings → Keyboard → Modifier Keys.
- If Caps Lock is already remapped (by your own `hidutil` mapping or in System Settings → Keyboard →
  Keyboard Shortcuts → Modifier Keys), skey leaves it alone and does not turn Hyperkey on. The reason
  is shown on the General tab.
- If skey crashes or is force-quit, a small guardian process `skey --hyperkey-guardian` restores Caps
  Lock within a couple of seconds. Activity Monitor shows it as a second skey; it exits on its own. If
  that fails too, Caps Lock comes back on the next skey launch or after a reboot. To clear all remaps
  at once:

```bash
hidutil property --set '{"UserKeyMapping":[]}'
```

### Other keyboard layouts

Default keys are defined by their position on a US keyboard. On first launch skey translates them to
your Latin layout: on AZERTY the grid starts with `azert`, on Dvorak and Colemak with the same physical
keys. Nothing changes for ABC and U.S. The General tab shows the layout and a "Match default keys to …"
button when the keys can still be translated.

## Control from other apps

skey accepts commands through `skey://` links and the `skeyctl` tool bundled inside the app
(`skey.app/Contents/MacOS/skeyctl`). Both share the same command set.

| Link | skeyctl | Action |
|---|---|---|
| `skey://hints` | `skeyctl hints` | toggle the mode (also `scroll`, `grid`, `free`, `search`, `windows`) |
| `skey://grid/on`, `/off`, `/toggle` | `skeyctl grid on` … | open, close or toggle the mode |
| `skey://exit` | `skeyctl exit` | close the active mode |
| `skey://toggle`, `skey://toggle-enabled` | `skeyctl toggle` | turn hotkeys on or off |
| `skey://enable`, `skey://disable` | `skeyctl enable`, `skeyctl disable` | turn hotkeys on or off |
| `skey://settings` | `skeyctl settings` | open Settings |
| `skey://reload` | `skeyctl reload` | reload config.json |
| — | `skeyctl status [--json]` | whether skey is enabled, the active mode, Accessibility access, version |

Installing into PATH: the "Copy install command" button on the About tab copies the command with the
right path. If `/usr/local/bin` is not writable, use sudo.

```bash
ln -sf "/Applications/skey.app/Contents/MacOS/skeyctl" /usr/local/bin/skeyctl
```

skeyctl exit codes:
- 0 — done;
- 1 — skey did not answer within a second or failed to launch;
- 2 — unknown command;
- 3 — `status` while skey is not running.

If skey is not running, the mode commands, `settings`, `enable`, `disable` and `toggle` launch it
through a `skey://` link without bringing it to the front. `exit`, `<mode> off` and `reload` do
nothing in that case.

Raycast (Script Command):

```bash
#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title skey grid
# @raycast.mode silent
/usr/local/bin/skeyctl grid
```

Karabiner-Elements, in a rule's `to`: `{ "shell_command": "/usr/local/bin/skeyctl hints" }`.

skhd, in `~/.skhdrc`: `hyper - g : /usr/local/bin/skeyctl grid`.

From a terminal without skeyctl:

```bash
open -g "skey://hints"
```

## Settings

Tabs: General, Hotkeys, Hints, Search, Scroll, Grid, Free mode, Windows, Appearance, Ignored Apps,
About.
All settings live in `~/Library/Application Support/skey/config.json` and are saved automatically.
You can edit the file by hand: skey reloads it after it is saved. If the file cannot be read, skey
keeps the current settings, puts a copy of the file next to it as `config.json.invalid.bak` and shows
the error on the General tab. A v0.1 file is read as is: "return the cursor after a click" moves to the
new "After a click" setting.

Apps in the Ignored Apps list do not react to hotkeys. You can add the active app from the skey menu
in the menu bar.

## skey-probe

skey-probe is a command line tool for development. It reads the Accessibility tree and the window
list and renders overlays to PNG. It never presses keys, clicks or installs a keyboard tap.
Scanning Chrome and Electron apps turns on their Accessibility tree by default (as skey itself does).
With `--no-chromium` the scan changes nothing.

```bash
"$(xcrun swift build --show-bin-path)/skey-probe" scan --bundle com.apple.finder
```

| Command | What it does |
|---|---|
| `scan [--bundle id \| --pid pid] [--search-text] [--no-menubar] [--ignore-occlusion]` | scans an app and prints the elements found; with `--search-text`, their search text; with `--ignore-occlusion`, also in windows covered by other apps |
| `prewarm [--bundle id \| --pid pid]` | walks the active window down to the web page, as skey does when switching to an app |
| `scroll-areas [--bundle id \| --pid pid]` | prints scroll areas |
| `search text [--bundle id]` | shows what search mode would find |
| `windows` | prints windows for the switcher and the label positions |
| `mc [--delay N]` | waits N seconds (open Mission Control by hand) and prints its thumbnails |
| `focused` | prints the focused element and the active window frame |
| `layouts` | prints keyboard layouts and the translated default keys |
| `render-hints out.png [--bundle id]` | renders labels from a live scan or test data |
| `render-grid out.png [--typed q\|qy] [--cursor-action move]` | renders the grid of the main screen; `--cursor-action` (primary, rightButton, move, drag, other) colors the cursor as for that action |
| `render-scroll out.png` | renders the scroll overlay |
| `render-hud out.png text` | renders a HUD message |
| `render-windows out.png [--live \| --mc]` | renders window switcher labels |
| `render-search out.png [--query q] [--bundle id]` | renders the search bar and labels |
| `render-free out.png` | renders the free mode indicators |

`render-hints`, `render-grid`, `render-search` and `render-free` share appearance options:
`--preset skeyDark|skeyLight|pastel|highContrast`, `--appearance file.json` (a file with an
`appearance` object, as in the config) and `--user-config` (the look from your `config.json`).

Scanning needs Accessibility access for the terminal it runs from.

## Known limitations

- **Not tested by hand.** Key interception, real clicks, scrolling, dragging, free mode, Hyperkey,
  window focus and Mission Control are covered only by tests, renders and Accessibility reads. They
  still need to be tried in practice.
- **Secure input.** While a password field is active, macOS does not hand keys to skey, so modes do
  not open. The skey menu shows a warning.
- **Other desktops.** Windows on other Spaces get no labels. If an app has no windows on the current
  desktop, only its menu bar gets labels.
- **Finder desktop.** Desktop icons do not get labels yet.
- **Apps without Accessibility.** Only elements an app exposes through Accessibility get labels.
  Terminals (Alacritty), games, Figma and other apps that draw their own UI show little or nothing:
  use the grid there. On web pages and in Electron apps, links, buttons and elements with a click
  handler get labels. If a site handles clicks on a shared container (as Obsidian's file tree does),
  individual rows get no labels.
- **Chrome and Electron on first access.** These apps build the page tree lazily. skey starts
  preparing it when the app becomes active and waits for it during a scan. If you open hints right
  after switching, the page may have no labels yet: try again.
- **Firefox and Zen.** Page content is visible thanks to the "Firefox / Zen web content" option on the
  Hints tab (on by default). It turns on Gecko's accessibility mode, which may slow the browser
  slightly. With it off, only the browser's menu bar gets labels.
- **Mission Control.** Labels in Mission Control rely on an undocumented macOS interface.
- **No v0.3 features yet.** The plan for upcoming versions is in [docs/ROADMAP.md](docs/ROADMAP.md).

## License

[MIT](LICENSE)
