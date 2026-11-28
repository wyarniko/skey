# skey — architecture and behavior spec (v0.1 + v0.2 + extended keymap)

macOS 13+ menu bar app. Swift 6.2 toolchain, Swift 5 language mode, Swift Package Manager.
Build with `xcrun swift build` (plain `swift` on this machine is a Python tool). Tests: `xcrun swift test`.

The public signatures in `Sources/**` are the contract between modules. Doc comments on those
declarations are part of the spec. This file adds behavior that spans modules.

## Modules

```
SkeyCore      pure logic, no AppKit         config, key model, labels, grid geometry, hotkey matcher, scroll parser
SkeyPlatform  macOS integration             Input/: event tap, key translation, mouse synthesis, screens, permissions
                                            AX/:    Accessibility scanning of clickable elements and scroll areas
SkeyOverlay   click-through overlay panels  hints, grid, scroll frames, HUD; offscreen PNG snapshots
SkeyModes     keyboard-modal state machines HintMode, ScrollMode, GridMode, FreeMode, SearchMode, WindowMode,
                                            ModeCoordinator (routing + hotkey recorder)
skey          the app                       AppDelegate, status item, SwiftUI settings, onboarding, URL scheme,
                                            command server, Hyperkey lifecycle
skey-probe    developer CLI (read-only)     AX scan stats, scroll areas, window list, overlay PNG rendering
skeyctl       command line tool             sends SkeyCommands to the running app (Raycast, Karabiner, skhd)
```

SkeyPlatform also has `Windows/` (window list and focusing for the window switcher) since v0.2.

Dependency direction: Core ← Platform ← Overlay ← Modes ← app. Nothing depends on the app target.

## Coordinates

Every rect and point in models and between modules is **CG global**: origin top-left of the primary
display (`NSScreen.screens[0]`), y grows down. AX positions and CGEvent locations already use it.
Only SkeyOverlay converts to window coordinates (via `ScreenGeometry`), and its content views are
flipped so drawing also uses y-down.

## Threading

Main thread for everything except AX traversal and the Hyperkey remapper's hidutil runs, which run on private
serial background queues and deliver results on main. The event tap runs on the main run loop; its handler must return in
microseconds (no AX calls, no disk I/O). If the main thread stalls, the tap gets disabled by timeout
and `KeyboardInterceptor` re-enables it.

## Safety rules for development

- Never post synthetic mouse/keyboard events or install event taps from tests or skey-probe.
  This development machine is the user's real Mac.
- skey-probe and tests may read the AX tree of running apps (read-only) and render PNGs.

## Event flow

```
CGEventTap ─► KeyboardInterceptor ─► ModeCoordinator.handle(KeyEvent)
                                        1. hotkey recorder (settings UI)  → consume
                                        2. HotkeyMatcher → toggle/activate/switch modes
                                        3. active Mode.handle(event)      → consume / pass
                                        4. pass
```

flagsChanged (modifier) events are always passed to the system. A consumed keyDown makes the
interceptor consume the matching keyUp. Modes therefore return `.pass` for key ups they do not care
about and `.consume` for every non-modifier key down while active (so typing never leaks into the app).

## Default global hotkeys

Chosen to not collide with Homerow (⇧⌘Space, ⇧⌘J) and other keyboard-mouse apps (left ⌘ tap, left ⌥ tap).

| Mode | Default |
|---|---|
| Hints | Right ⌘ tap |
| Scroll | ⌥⇧J |
| Grid | Right ⌥ tap |

Pressing the hotkey of the active mode closes it. Pressing another mode's hotkey switches modes.

A modifier tap is cancelled by any other key and by a mouse button press while the modifier is down
(`KeyEvent.pointerInputCount`, read from the HID mouse-down counters), so ⌘-click is never a tap.

## Hint mode

Activation:
1. If the frontmost app is nil, flash HUD "No active app" and finish.
2. Create `ActionCycle.hints`, chain = `config.hints.chainByDefault`, empty `LabelMatcher`.
3. Start `AccessibilityScanner.scanFrontmostApp(options: ScanOptions(config.hints))`. While scanning,
   keys are buffered (characters and Backspace) and replayed when results arrive. If the scan takes
   longer than 150 ms, show HUD "Scanning…".
4. On results: empty → flash HUD "No clickable elements", finish. Otherwise sort targets in reading
   order (rows: visibleFrame.minY bucketed by 8 pt, then minX), generate
   `LabelGenerator.labels(count:alphabet: config.hints.normalizedAlphabet)`, show
   `HintOverlayState` with theme, font size and position from config and `style` = `appearance.hints`.

Scan scope (see `AccessibilityScanner`): on-screen windows of the frontmost app on the current Space,
focused window first; only the focused window while it is an app-modal panel or alert; open menus,
context menus and pop-up menus; sheets and popovers; menu bar items when `includeMenuBar`. Windows on
other Spaces are left out, so an app with no window on this Space yields only menu bar targets.
Elements covered by another window (the app's own or another app's) are left out. Chromium and Electron
apps get `AXManualAccessibility`. Gecko browsers (Firefox, Zen) get `AXEnhancedUserInterface` only when
`hints.enableGeckoAccessibility` is on (on by default; without it a Gecko browser exposes only its
menu bar; it adds Gecko accessibility overhead, a 35–90 ms scan of a Zen window). Both are switched back
off when skey quits. Labels are laid out with collision avoidance, so pills never overlap.

Web content (`ScanWalker`):
- Targets are links, buttons and the other control roles, outline rows, and generic elements (AXGroup,
  AXImage, AXCell, AXRow) that list AXPress. Chromium lists AXPress only on elements with a click action
  (measured 2026-11: 52 of 225 groups in Obsidian, 63 of 376 on a Chrome page; text runs never), so
  divs with a click handler get labels. Not in Gecko, which lists AXPress on nearly every node. Not
  below a web button or link, not for elements covering half the window; at most 800 lookups per pass
  (~0.05 ms each).
- A press-only element that holds two or more smaller targets (centers inside) is a container with a
  click handler (a tab strip, a delegated list) and is dropped. A press-only element and a control of
  the same size (> 90 % overlap, a div around a button): the control keeps the label.
- Lists that delegate clicks to their container (Obsidian's file tree) expose no click action on their
  items, so the items get no labels.
- Chromium builds the web tree lazily: Electron within about a second of `AXManualAccessibility`, Chrome
  (which rejects the attribute) only after the first Accessibility queries, within a few seconds. A scan
  repeats its pass every 150 ms (at most 8 times, within the scan budget) while the web tree is missing:
  right after switching it on, no web area or an empty one; in a Chromium app (a framework with
  `Resources/chrome_100_percent.pak`) without the switch, no web area at all (an empty one is a blank page).
- `AccessibilityScanner.prewarm` runs when an app becomes frontmost (`ModeCoordinator`, not for ignored
  apps or while skey is off) and when skey starts: it switches the web tree on as a scan would and, in
  Chromium apps, reads the focused window breadth-first down to its web areas (at most 150 reads /
  100 ms; Chrome ~60 reads, Electron apps ~15), so the tree is ready by the first hint key.
  `skey-probe prewarm` runs the read part; `skey-probe scan --ignore-occlusion` also walks windows other
  apps cover.

Keys while active (key down):

| Key | Effect |
|---|---|
| alphabet character | `LabelMatcher.type`. Partial → redraw with typed prefix. Matched → perform on that target. No match → ignore (sound if enabled). |
| Backspace | remove last typed character |
| Tab / ⇧Tab | next / previous action in `ActionCycle.hints` (left, right, double, middle, move); HUD shows the action |
| Return | toggle chain clicks; HUD shows "Chain on" / "Chain off" |
| Esc | finish |
| anything else | consumed, ignored |

The HUD is visible only while scanning, or when the action is not the default or chain is on
(text like "Right click · Chain").

Perform on a target:
- Click point = `target.clickPoint`. Held modifiers of the final key event (⌘ ⇧ ⌥ ⌃) are passed to the
  click, so ⌘ + last letter is ⌘-click (open link in new tab).
- `.click` → `MouseController.click(at:button:count:modifiers:)`; `.move` → `move(to:)`.
- `config.hints.restoreCursor` → after the click, move the cursor back to where it was (50 ms later).
- Chain on, action is a click, and the target is not a text input → hide labels, reset matcher,
  rescan after `config.hints.chainDelay`, relabel. Otherwise finish.
- `config.general.playSounds` → NSSound "Tink" on click, "Funk" on no match.

## Scroll mode

Activation:
1. Remember the cursor position.
2. `ScrollAreaFinder.findScrollAreas()`. Keys are buffered until it returns. Empty → flash HUD
   "Nothing to scroll", finish. Like the hint scan, it only looks at windows on the current Space.
3. Active area = the smallest area containing the cursor, else index 0 (largest).
4. Show `ScrollOverlayState` (numbers shown when there is more than one area) and HUD "Scroll".
5. If `moveCursorToArea`, move the cursor to the active area's center (scroll wheel events go to the
   view under the cursor).

Keys come through `ScrollKeyParser` (vim keys + arrows map as documented there):
- `.start(dir)` / `.stop(dir)`: maintain a set of held directions. A 60 Hz timer (only running while the
  set is non-empty) posts `MouseController.scroll(dx:dy:)` with velocity
  `config.scroll.speed × (shift held ? dashMultiplier : 1)` per held direction, scaled by real elapsed
  time, with sub-pixel remainders carried over. Shift is read live from every event's modifiers
  (including modifier events), so pressing Shift while holding j speeds up immediately.
  Lost key ups (tap timeout): each held direction remembers the key that started it, and every tick after the
  first drops a direction whose key `CGEventSource.keyState(.hidSystemState, key:)` reports up.
- `.halfPage(dir)`: `area.height × halfPageFraction`, animated as ~10 events over ~120 ms.
- `.edge(dir)`: a burst of 20 events of 5000 pt each in that direction.
- `.nextArea` / `.previousArea` / `.selectArea(i)`: change the active area, move the cursor if configured,
  redraw.
- `.exit`: finish.
- `config.scroll.invert` flips every direction.
- Arrow keys map like hjkl (↑ up, ↓ down, ← left, → right). Tab/⇧Tab switch areas.

Deactivate: stop the timer, restore the cursor if `restoreCursorOnExit`, hide overlay and HUD.

## Grid mode

Activation: screen = screen with mouse (`monitor == .withCursor`) or primary. Bounds = its full CG
frame. Spec = `config.grid.spec`, or `GridSpec()` when invalid. Action cycle = `ActionCycle.grid`,
continuous = `continuousByDefault`. Draw level-1 cells and all leaf labels.

Keys while active (key down):

| Key | Effect |
|---|---|
| level / subgrid key | `GridSelection.type`. `.advanced` → redraw (level 2: highlight level-1 cell and dim other labels; subgrid stage: highlight leaf and show its subgrid). `.selected(point)` → execute at point. |
| Space | execute at `selection.virtualCursor`; at level 1 (nothing selected) execute at the current mouse position |
| Backspace | `selection.undo()` |
| ← → ↑ ↓ | nudge virtual cursor by `nudgeStep` (×4 with ⇧) |
| Tab / ⇧Tab | next / previous action in `ActionCycle.grid` (left, right, double, middle, move, drag); HUD shows it |
| Return | toggle continuous mode; HUD |
| [ / ] | move the grid to the previous / next screen (left-to-right order), reset selection |
| Esc | release a drag in progress (mouseUp at cursor), finish |
| anything else | consumed, ignored |

Execute at a point with the final key's held modifiers:
- Drag in progress → `dragMove(to:duration: dragDuration)` (at most 2 s, `MouseController.maxDragDuration`) then `mouseUp`; drag ends; finish unless
  continuous (then reset selection).
- Action `.drag`, no drag yet → `mouseDown(at:)`, remember drag origin, reset selection, keep the grid
  open with the origin marker; HUD "Drag: choose drop point".
- `.click` → hide the overlay first when not continuous, then click. `.move` → move.
- Not continuous → finish. Continuous → reset selection, redraw.

Deactivate: if `MouseController.isButtonDown`, `mouseUp` at the cursor. Hide overlay and HUD.

Grid mode works in screen coordinates, so while it is continuous or holds a drag it stays active when
the frontmost app changes (usually because of its own click). Otherwise an app switch ends it.

## Coordinator extras

- Frontmost app change while a mode is active → deactivate, unless skey itself became frontmost or
  the grid is continuous or dragging (see Grid mode).
- Activation (hotkey, menu, URL scheme) is blocked while the keyboard tap is not running or Secure Event
  Input is on, because no key would reach the mode. A HUD says why. While a mode is active, both
  conditions are polled every 0.25 s and end the mode with that HUD. The status menu shows a line while
  secure input is on.
- The HUD appears on the screen with the cursor, above the mode overlays.
- Overlays are rebuilt when the display configuration changes.
- `config.general.enabled == false` → hotkeys do nothing (menu and URL scheme toggles still work).
- Hotkey recorder for settings (`recordNextCombo`), see its doc comment. A pending recording is
  cancelled when another app becomes frontmost, and a mode hotkey pressed while recording is recorded,
  not run.

## App

- `main.swift`: NSApplication with an `AppDelegate` held strongly, accessory activation policy.
- `applicationWillFinishLaunching`: register the `kAEGetURL` Apple Event handler for the `skey://` scheme.
- `applicationDidFinishLaunching`: `ConfigStore.shared.load()`, create `KeyboardInterceptor` and
  `ModeCoordinator`, `coordinator.start()`, status item. If Accessibility is trusted, `interceptor.start()`;
  otherwise show onboarding and poll `Permissions.isAccessibilityTrusted` every second until it is, then
  start the tap (retry if `start()` returns false) and close onboarding.
- `config.general.launchAtLogin` changes → `LoginItem.setEnabled`; a failure is shown in the General tab.
- Config file: `~/Library/Application Support/skey/config.json`, saved with a debounce and written
  atomically (a symlinked file is written through to its target). Edits by someone else (an editor) are
  picked up `ConfigStore.reloadDelay` after the file changes. A file that fails to parse is copied to
  `config.json.invalid.bak`; at launch defaults are used, later the live config is kept. A missing file gives
  defaults at launch; a later reload ("Reload from Disk", `skeyctl reload`) that finds none keeps the live config
  and writes it back. The reason is in `ConfigStore.lastLoadError` and shown in the General tab. Quitting flushes a pending save only, so
  it never overwrites a hand edit.
- URL scheme: `skey://hints`, `skey://scroll`, `skey://grid` (toggle), `skey://toggle-enabled`,
  `skey://settings`.
- Status item: SF Symbol `keyboard` (template), `keyboard.fill` while a mode is active. Menu:
  Hints / Scroll / Grid (titles show the hotkey), separator, Enabled (checkmark), "Ignore <frontmost app>"
  (toggles it in ignoredApps; computed in menuWillOpen), separator, Accessibility status
  ("Accessibility: granted" or "Grant Accessibility access…"), Settings… (⌘,), Quit skey (⌘Q).
  Mode items run 0.2 s after the menu closes so the previous app is frontmost again.
- Settings window (SwiftUI in an NSWindow, activates the app when opened), tabs:
  General, Hotkeys, Hints, Scroll, Grid, Ignored Apps, About. Every control binds to
  `ConfigStore.shared.config`; changes save automatically. Hotkey rows use a recorder button backed by
  `ModeCoordinator.recordNextCombo`, plus a clear button. Grid tab validates each level (keys count and
  uniqueness) and shows an inline error. Each mode tab shows its in-mode key reference.
  General tab: reveal config file in Finder, reset to defaults (with confirmation).
- Onboarding window: why Accessibility is needed, "Open System Settings" button, live status, note that
  after a rebuild with ad-hoc signing the entry must be removed and re-added.
- Bundle: `scripts/build-app.sh [debug|release]` builds the `skey` product and assembles
  `build/skey.app` with `Resources/Info.plist` (bundle id `dev.skey.app`, `LSUIElement`, URL type `skey`,
  min macOS 13.0), signs with `$SKEY_SIGN_IDENTITY` or ad-hoc. `scripts/run.sh` builds, quits a running
  skey (not its Hyperkey crash guardian) and opens the bundle.

---

# v0.2 additions

v0.2 adds free mode, search mode, the window switcher, grid presets and per-display grids, label display
selection, cursor handling after clicks, the Hyperkey, layout-aware defaults, more URL commands and the
`skeyctl` tool. Everything from v0.1 above still holds unless a section below changes it.

The v0.2 public declarations were added first, as compiling stubs marked `STUB(v0.2)`. Their doc comments are
part of this spec. Every `STUB(v0.2)` must be gone when v0.2 is done.

## Default global hotkeys (v0.2)

| Mode | Default | Why |
|---|---|---|
| Hints | Right ⌘ tap | v0.1 |
| Scroll | ⌥⇧J | v0.1 |
| Grid | Right ⌥ tap | v0.1 |
| Free mode | ⌥⇧M | M for mouse; same ⌥⇧ family as scroll |
| Search | ⌥⇧/ | / searches in vim and Vimium; also `/` inside hint mode |
| Window switcher | ⌥⇧W | W for window |

All of them can be changed or cleared on the Hotkeys tab. The status menu lists every mode.

## Mode handover

`Mode.switchMode(kind)` replaces the active mode (see its doc comment). Uses:
- grid → free mode after a move when `grid.freeModeAfterMove` is on (the cursor is already at the point);
- hint mode → search mode on `/` when `/` is not in the hint alphabet.

The coordinator treats a handover like a hotkey switch: no intermediate idle notification, same blockers.

## Cursor after a click

`general.afterClick` (`CursorAfterClick`) replaces v0.1's `hints.restoreCursor` (an old file with
`hints.restoreCursor: true` and no `general.afterClick` migrates to `.restore`). It applies to clicks made by
hint mode, search mode and grid mode (not to move or drag actions, not to continuous-grid clicks, not to free
mode). `AfterClick.apply` runs 50 ms after the click:
- `.stay`: nothing;
- `.restore`: move back to where the cursor was before the mode moved it;
- `.hide`: `MouseController.parkCursor(near: clickPoint)`, see "Hide cursor" below. Skipped when the clicked
  element is menu-like (AXMenuButton, AXPopUpButton, AXMenuBarItem, AXMenuItem): moving away closes the menu.
  Grid mode does not know the clicked element: the click point is hit-tested on a background queue (the element
  and two ancestors; AXMenu counts too), and the cursor is parked unless a menu is there. The hit test keeps the
  process's default AX messaging timeout (a timeout set on the system-wide element would apply to every AX call of
  the process; the role reads set 0.1 s on each element they read); no answer within 0.25 s parks.

`general.playSounds` now also covers search, grid and free-mode clicks ("Tink") and no-match ("Funk"). The
modes play them from the tap's callback, so `ModeSounds.play` only schedules the playback on the main queue; the
coordinator preloads the sounds once `general.playSounds` is on (no disk I/O on the first click).

## Label displays

`hints.displays` (`HintDisplays`) applies to hint and search mode through `HintScanPlan` (SkeyModes), which picks
the process to scan and sets `ScanOptions.displayFilter`. The scanner skips windows that do not intersect the
filter and drops targets whose visible frame does not intersect it. Menu bar items count like any target.

## Free mode

Moves the cursor with the keyboard (mouse keys). Keys come from `free.keys`
(`FreeKeys`, resolved by `FreeKeymap`). Defaults:

| Key | Effect |
|---|---|
| i j k l (or arrows) | move up / left / down / right while held; diagonals by holding two |
| ⇧ + i j k l | jump to that edge of the current screen (one step, no hold) |
| Space | left button: down on key down, up on key up (hold and move = drag) |
| r / e / q / w | right / middle / back / forward button, same hold semantics |
| m , . / | scroll up / down / left / right while held |
| s d f | while held, speed × `fastMultiplier` each (they stack) |
| a | while held, speed × `slowMultiplier` |
| Esc | exit (a held button is released first) |

Modifiers:
- ⇧, ⌥ (and ⌘, ⌃ on the left-button key only) held while pressing a button key are passed into that press
  (⌘-click opens a link in a new tab, ⇧-click extends a selection).
- Any other key event with ⌘ or ⌃ held passes through to the app, so shortcuts like ⌘C, ⌘W, ⌘Tab still work.
- Every other key down is consumed (counts as activity, does nothing).

Buttons:
- One button at a time: pressing another button key while one is down releases the first.
- Repeated presses of the same button key within `NSEvent.doubleClickInterval` and 4 pt of the previous press
  raise `clickCount` (double, triple click) through `MouseController.mouseDown(clickCount:)`.
- Moving while a button is down posts dragged events (`MouseController.move` already does).

Motion (`FreeMotion`, SkeyCore), per tick with `dt` clamped to 0…1/30 s:
- direction d = (right − left, down − up); u = d / |d| (diagonals are not faster), 0 when nothing is held;
- `held` grows by dt while a direction is held, resets to 0 when none is; ramp = slow ? 0 :
  min(1, held / accelerationTime)²;
- speed = (startSpeed + (speed − startSpeed) × ramp) × fastMultiplier^(held fast keys) × (slow ? slowMultiplier : 1),
  capped at 6000 pt/s; target velocity = u × speed;
- easing e = `easing` while a direction is held, max(easing, 0.5) after release; α = 1 − (1 − e)^(dt × 60);
  velocity += (target − velocity) × α; with nothing held and |velocity| < 5 pt/s the velocity becomes 0;
- displacement = velocity × dt.
Defaults (250 → 1500 pt/s over 0.6 s, fast × 2 each, slow × 0.25) give about 21 pt for a 0.1 s tap, about 5 pt with
slow held, and a 1728 pt wide screen in about 1.5 s (the easing lag included).

Clock and position:
- A 120 Hz `Timer` (tolerance 0) on the main run loop in `.common` mode runs while any direction or scroll key is
  held or the velocity is not zero; it uses real elapsed time (`CACurrentMediaTime`). While free mode is active the
  app holds `ProcessInfo.beginActivity([.userInitiatedAllowingIdleSystemSleep, .latencyCritical])` (no App Nap, precise
  timers; idle system sleep stays allowed, also with `free.idleTimeout` 0). It is begun and ended on the next
  main-queue turn, not inside the event tap callback.
- Lost key ups (tap timeout, Space switch): every tick, a held key whose
  `CGEventSource.keyState(.hidSystemState, key:)` is false is released.
- The mode keeps a floating-point cursor position, starting at the cursor location and re-synced whenever the real
  cursor is more than 2 pt from where the mode last put it (the user moved the mouse).
- The new point is kept on screen: if it is on no screen, it is clamped into the screen it came from.
- Scrolling: `scrollSpeed × multipliers` points per second along held scroll directions,
  `MouseController.scroll(dx:dy:)` per tick with sub-pixel remainders carried, like scroll mode.

Exit and indicators:
- `free.idleTimeout` seconds after the last key down (0 = never), with nothing held: exit with HUD "Free mode off".
- `free.exitOnTextInput` (left button only; `FreeTextInputCheck`, AX reads on a background queue): the focused
  element is read when the left-button key goes down (before the mouse down is posted) and again 150 ms after its
  release. Exit with HUD "Text field: free mode off" when `FocusedElement.isTextInputFocused()` is then true and
  either the focused element differs from the one at the press (or nothing had focus then), or the element under the
  release point (`AXUIElementCopyElementAtPosition` on the focused app, up to 6 ancestors) is the focused element.
  A click on a toolbar, tab, scroll bar or title bar while a text view keeps focus does not exit.
- `free.indicator`: `.dot` shows `OverlayManager.showCursorIndicator` (style `.buttonDown` while a button is held,
  `.scrolling` while a wheel key is held, else `.normal`), updated every tick and at 20 Hz while idle so it follows
  the real mouse; `.hud` shows the HUD "Free mode"; `.both`; `.none`. The Accessibility pointer size that sets the
  dot's offset is cached by the overlay (read at launch, on display changes, on app activations and when the dot
  hides), never read inside the event tap.
- Free mode tolerates app switches (`AppSwitchTolerant`, always true): its own clicks activate other apps.
- Deactivate: stop timers, release a held button where the mode last put the cursor (the real cursor when the user
  moved the mouse; the reported location trails the posted points by up to a frame), hide the indicator and HUD.

## Grid mode (v0.2)

- Layout per display: on activation and on every screen switch the spec is
  `config.grid.spec(forDisplayName: screen.localizedName, isPortrait: frame.height > frame.width)`.
- `grid.actionLevel` (`GridActionLevel`): `GridSelection(geometry:actionLevel:)` returns `.selected` at that stage.
  With `.level1` the overlay labels the level-1 cells with their single key (pass the level-1 cells as the leaf
  cells); with `.level2` there is no subgrid stage. The selected point is the cell's center plus the nudge made at that stage, except that a level-1 key ignores a level-1 nudge (that nudge moves the virtual cursor, not a point in a cell), so it acts at the cell center whether or not the mouse is on the grid.
- `grid.startAction`: the action cycle starts there (`ActionCycle.select`); Tab still cycles.
- Held-key nudges (`grid.nudgesPerCell`): the key that returns `.selected` does not act on key down. The mode
  remembers the key code, the point and the key-down modifiers, highlights `selection.lastSelectedCell` and shows
  the virtual cursor (at the subgrid stage the leaf stays highlighted with its subgrid, and the overlay outlines that
  subcell inside it). While that key is held, arrows move the point by (cell width / nudgesPerCell, cell height /
  nudgesPerCell), clamped to the grid bounds. The action runs at the point on that key's key up. Another grid key
  down while one is pending runs the pending action first. Esc while pending cancels it and ends the mode.
  (v0.1's arrow nudge by `nudgeStep` at the other stages stays.)
- `grid.freeModeAfterMove`: after a `.move` action, `switchMode(.free)` instead of finishing (also in continuous
  mode). The Grid tab has a "Quick select + free mode" preset button (`GridConfig.applyQuickSelectPreset`).
- Clicks honor `general.afterClick` (one-shot grid only) and `general.playSounds`.

## Search mode

Homerow-style search: type text, the matching clickable elements of the frontmost app get labels, Return clicks.

Activation:
1. `HintScanPlan.make(hints: config.hints, collectSearchText: true)`; nil → HUD "No active app", finish.
2. Show the search bar at once (`OverlayManager.showSearchBar`, placeholder "Type to search") on the screen of the
   frontmost app's focused window (`FocusedElement.focusedWindowFrame`), else the screen with the mouse.
   Scan in the background; keys are buffered while scanning; HUD "Scanning…" after 150 ms like hint mode.
3. No targets → HUD "No clickable elements", finish. Otherwise sort in reading order (like hint mode).

State: the typed keys as `KeyboardLayouts.Stroke`s plus the text each produced, shown as the query. The text
comes from a `KeyboardLayouts.TypingSession` (current layout, dead keys composed; a pending dead key is shown dimmed),
or `KeyEvent.text` when the session returns nil (input methods give Latin text, no composition); `SearchIndex(entries: targets.map(\.searchText))` built once per scan; `matches` =
`index.rank(queries:limit: Int.max)` with the queries = the typed text (weight 1.0) plus, from 2 characters on,
`KeyboardLayouts.shared.alternativeTexts(for: strokes)` (weight 0.9 each); `focused` index into the labeled
matches. The first `search.maxResults` matches get labels from the
hint alphabet (`LabelGenerator`, in rank order, so the best match gets the first label); the focused one is
`emphasized`. The bar shows the query, the match count and the focused position.

Keys (key down):

| Key | Effect |
|---|---|
| a text key (no ⌘/⌃) | append to the query, recompute matches, focus the first |
| ⇧ + a hint-alphabet letter | type a label instead (`LabelMatcher` over the shown labels); a match clicks it |
| Space | append a space (shown, ignored when matching) |
| Backspace | remove the last label letter if a label is being typed, else the last query character; ⌥Backspace removes the last word, ⌘Backspace clears |
| Tab, ↓, ⌃N / ⇧Tab, ↑, ⌃P | focus the next / previous labeled match (wrapping) |
| Return | left click the focused match |
| ⇧Return / ⌥Return / ⌘Return / ⌃Return | right click / move (hover) / ⌘-click / double click |
| Esc | exit |
| anything else | consumed, ignored |

- `search.autoClickSingleMatch`: when typing leaves exactly one match, left click it.
- Ranking runs on a background queue, never in the event tap callback: a query edit shows in the bar at once, only
  the newest query is ranked (results for older ones are dropped), and keys that need matches (navigation, Return,
  label letters, and every key after them) wait for its result and replay in order, like keys typed during the scan.
  `autoClickSingleMatch` acts on the newest query's result.
- Auto-repeats of a key whose initial key down the mode did not get (the `/` of the hint → search handover, still
  held) are ignored.
- After a click the mode ends (no chain). `general.afterClick` and sounds apply.
- Matching and the attributes read: see "Search text" below.

## Window switcher

One label per visible window (all apps, current Space, all displays); typing it focuses that window.

Activation:
1. `WindowCatalog.visibleWindows` (background). Keys are buffered meanwhile; HUD "Loading…" after 150 ms.
2. Empty → HUD "No windows", finish.
3. Labels from `windows.normalizedAlphabet` via `LabelGenerator`, assigned front to back.
   Anchors from `WindowLabelPlacement.anchors(frames:screens:)`.
4. `OverlayManager.showWindows(WindowOverlayState)`.

Keys: label letters → `LabelMatcher`; a match hides the overlay, ends the mode and calls
`WindowCatalog.focus` (failure → HUD "Could not focus <app>"); then, if `windows.moveCursorToWindow` (or ⇧ was held
on the last letter, which inverts the setting), moves the cursor to the label anchor. Backspace, Esc as in hint
mode (over the Mission Control overview Esc also passes through, see "Mission Control"); anything else consumed.

`WindowCatalog` (SkeyPlatform/Windows):
- Listing: `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements])` (front to back). Candidates:
  layer 0, alpha > 0.01, at least 100 × 50 pt, not skey, owner not hidden. Titles never come from `kCGWindowName`
  (empty without Screen Recording permission, which skey does not ask for).
- AX: per candidate pid (concurrently, messaging timeout 0.25 s, overall deadline 150 ms): `kAXWindows`, map each
  AX window to its CGWindowID with the private `_AXUIElementGetWindow` (resolved with `dlsym`; fallback: same pid
  and frame within 3 pt). Keep role AXWindow with subrole AXStandardWindow, AXDialog or none, not minimized.
  CG candidates without an AX match are dropped (sheets, toolbars of full-screen windows, Finder's desktop).
  A hung app keeps no windows.
- `focus`: AltTab's recipe, every private symbol resolved with `dlsym` and skipped when missing:
  `GetProcessForPID` → `_SLPSSetFrontProcessWithOptions(&psn, windowID, 0x200)` → make-key-window event record via
  `SLPSPostEventRecordTo` (0x100-byte buffer; byte 0x04 = 0xf8, 0x08 = 0x01, 0x3a = 0x10, window ID at 0x3c,
  point (300000, 300000) at 0x20) → `AXRaise` (re-resolve the element by window ID on `kAXErrorInvalidUIElement`).
  A missing `SLPSPostEventRecordTo` skips only the record. Public fallback when the process cannot be fronted
  (`GetProcessForPID` or `_SLPSSetFrontProcessWithOptions` missing or failing): `kAXMainAttribute` = true on the window,
  `kAXFrontmostAttribute` = true on the app, `AXRaise`. 100 ms later, if another app's layer-0 window now covers it,
  `AXRaise` once more.

## Commands: URL scheme and skeyctl

`SkeyCommand` (SkeyCore) is the one command model for both channels.

| URL | skeyctl | Command |
|---|---|---|
| `skey://hints` | `skeyctl hints` | toggle hint mode (also scroll, grid, free, search, windows) |
| `skey://hints/on`, `/off`, `/toggle` | `skeyctl hints on` … | activate / close / toggle that mode |
| `skey://exit` | `skeyctl exit` | close the active mode |
| `skey://toggle`, `skey://toggle-enabled` | `skeyctl toggle` | flip the master switch |
| `skey://enable`, `skey://disable` | `skeyctl enable`, `skeyctl disable` | set the master switch |
| `skey://settings` | `skeyctl settings` | open settings |
| `skey://reload` | `skeyctl reload` | reload the config file |
| — | `skeyctl status` | print enabled state, active mode, Accessibility, version |

Parsing is case-insensitive; unknown commands are rejected (URL: logged and ignored; skeyctl: usage, exit 2).
`on` activates unless that mode is already active (switching from another mode); `off` closes it only if it is the
active mode (`ModeCoordinator.setMode`).

skeyctl:
- "Running" comes from locks, not `NSRunningApplication` (the Hyperkey crash guardian is the same executable and
  must never count): every main skey instance holds a shared `flock` on `~/Library/Application Support/skey/skey.lock`
  from main.swift on, and the command server holds one on `skey-commands.lock` while it listens (`InstanceLock`;
  skeyctl's copy of the probe is `AppLock`). The kernel drops them however skey ends.
- When skey is running: while it is still launching (`skey.lock` held, `skey-commands.lock` not yet), wait up to
  15 s for the command server; then post the distributed notification `SkeyCommand.commandNotification` with
  `userInfo[commandKey] = command.argument` and a `requestID` (deliver immediately) and wait up to 1 s for
  `statusNotification` with the same `requestID`. `status` prints `enabled: yes`, `mode: grid|none`,
  `accessibility: granted|missing`, `version: 0.2.0` (`--json` prints JSON); other commands only use the reply as the
  acknowledgement, which the app sends before running them. No answer → exit 1.
- When skey is not running: `status` prints "skey is not running" and exits 3; any other command opens
  `command.url` with `NSWorkspace` without activating, which launches skey and delivers it through the URL scheme.
- `--help` prints `SkeyCommand.usage`; `--version` prints the version.
- The app's command server listens for `commandNotification`, parses `userInfo[commandKey]` with
  `parse(arguments:)` (split on spaces) and runs it exactly like the URL handler. Any local process can send these,
  like the URL scheme, so commands never change settings beyond the master switch.
- `scripts/build-app.sh` builds `skeyctl` and puts it at `skey.app/Contents/MacOS/skeyctl` (signed with the app).
  README shows how to link it into `PATH` and how to call it from Raycast, Karabiner-Elements and skhd.

## Layout-aware default keys

Default keys are defined by US-ANSI positions (grid `qwert…` is the top-left block). `LayoutTranslation`
(SkeyCore) maps each default character to its ANSI key code (`KeyCode.ansiKeyCode(for:)`) and then to what the
user's ASCII-capable layout types on that key (`KeyTranslator.character(for:)`), so AZERTY gets `azert…`.
Rules:
- Only settings that still equal their built-in default are translated: `hints.alphabet`, the three levels of
  `grid.spec`, `windows.alphabet`, single-character `free.keys` entries. This covers Dvorak and Colemak too:
  positions are what matter.
- A setting whose translation is incomplete (no ANSI key, no character, more than one character, whitespace) or
  has duplicates keeps its default. Label alphabets (`hints.alphabet`, `windows.alphabet`) only accept letters.
- Digits are never translated (AZERTY's digit row types `&é"'…`).
- ABC / U.S. / British map every ANSI letter to itself, so a Russian user whose ASCII-capable layout is ABC gets
  no change.
- Scroll mode's vim keys are characters by design (h j k l mean letters, like in vim) and are not translated.
- The app sets `ConfigStore.makeDefaults` to translated defaults before `load()`: the first launch (no file) and
  "Reset to defaults" get keys for the current layout. The translation is cached per layout (keyed by what the layout
  types on every key code, so an input source change gives a new one); its log line is written only when it is
  computed for a new layout. The General tab shows the layout name and, when
  `LayoutTranslation.wouldChange(config)`, a "Match default keys to <layout>" button.

## Mission Control

Best effort, through an undocumented AX tree (see `MissionControl`); it needs a manual check on each macOS
version. The window switcher labels the Mission Control overview when it is showing:
- `WindowMode.activate` first calls `MissionControl.snapshot()`. Non-nil → Mission Control path:
  `settledSnapshot` (labels appear once the overview stops moving), one label per window thumbnail and desktop
  tile on every display (thumbnails first, front to back as listed, then desktops left to right), drawn with
  `showWindows` (frame = thumbnail, anchor = its center, title = AX title, app name "Desktop" for tiles).
  macOS 27: thumbnails whose "wid" is not an on-screen window are dropped (other Spaces' windows), but only when
  at least one thumbnail's "wid" is on screen; otherwise none are.
- Selecting a label calls `MissionControl.press`; on failure, a left click at the target's center.
- While in this path a 100 ms timer ends the mode when `snapshot()` becomes nil (Mission Control closed), and so do
  `NSWorkspace.activeSpaceDidChangeNotification` and Esc, so labels never stay behind. Esc (also while the overview
  settles) is then passed through, so the Dock closes the overview too (one Esc, as without skey); every other key is
  consumed.
- Hint and search mode, activated while Mission Control is showing, hand over to the window switcher
  (`switchMode(.windows)`): scanning the frontmost app makes no sense there.
- Mission Control opening later over labels drawn for the desktop (trackpad swipe, F3, a hot corner): a
  `MissionControlWatch` (`ModeMissionControlWatch`, 0.25 s poll off the main thread) runs while the window switcher
  lists or shows window labels and while search mode scans or shows its bar. When the overview opens, the window
  switcher restarts (`switchMode(.windows)`, which takes the Mission Control path) and search hands over to the
  window switcher.
- Hint and scroll mode run a `MissionControlWatch` (a 0.25 s `snapshot()` poll off main) for their whole session,
  so their labels and frames never stay drawn over an overview opened later (trackpad swipe, hot corner, Dock):
  hint mode then hands over to the window switcher (`switchMode(.windows)`), and scroll mode ends.
- `windows.autoActivateInMissionControl` (default off; Homerow users complained when it was forced): the app
  observes `MissionControl.observeOpening` and activates the window switcher (`setMode(.windows, active: true)`),
  except while skey is disabled, the tap is not running, Secure Input is on (it would only flash a "Secure input is
  on" HUD) or the switcher is already open.
  The observation re-subscribes after a Dock (or WindowManager) restart, detected with KVO on
  `NSWorkspace.runningApplications` (LSUIElement apps get no NSWorkspace launch / terminate notifications).
- Overlay panels keep `.stationary` collection behavior (required to be drawn above Mission Control) and stay
  alive; they are not re-created while it is open.
- Mouse events skey posts carry a `kCGMouseEventNumber` shared by a press, its drags and its release (macOS 27
  ignores synthetic drags and clicks in Mission Control otherwise).

## Search text

What the scanner reads with `ScanOptions.collectSearchText` (fields in `UIElementTarget.searchText`):
1. Names (weight 1.0): AXTitle and AXDescription, both when they differ (already in the walk batch).
2. No name yet → the text of `AXTitleUIElement` (its AXValue, AXTitle or AXDescription); SwiftUI toggles need it.
3. Still none → AXValue when it is a string and the role is AXPopUpButton, AXMenuButton, AXComboBox, AXTextField,
   AXStaticText, AXCell, AXButton, AXLink, AXRadioButton or AXDockItem. Never AXValue of AXSecureTextField,
   AXTextArea or AXWebArea (secrets, whole documents); numbers are skipped (checkbox state).
4. Still none, and the role is AXRow, AXCell, AXButton, AXLink, AXRadioButton, AXCheckBox, AXGroup, AXImage or a
   pressable AXStaticText → child text: depth-first in AX order, depth ≤ 2, ≤ 8 children per level, ≤ 12 reads per
   target; do not descend into AXMenu, AXMenuBar, AXTable, AXOutline, AXList, AXScrollArea, AXWebArea,
   AXPopUpButton, AXMenuButton, AXComboBox, AXTextArea; an AXStaticText / AXTextField child gives AXValue (else
   AXDescription) and is a leaf; another child with AXTitle or AXDescription gives that and is not descended.
   For AXRow the first non-empty cell is a name and the other cells are secondary (weight 0.5), so Finder rows match
   their file name, not their date. Never for menu bar items, menu items, pop-up / menu buttons, combo boxes.
5. Secondary: AXPlaceholderValue (0.6), AXHelp (0.4).
Read extra attributes in one `AXUIElementCopyMultipleAttributeValues` batch per target. Limits: at most 250 targets
get the extra batch and 200 the child-text fallback, with a soft budget of 60 ms for both; past it the remaining
targets keep only their names. Texts are single-line, at most 120 characters (the scanner's existing clean-up).

`SearchText.normalize` (index and query alike): `folding([.caseInsensitive, .diacriticInsensitive,
.widthInsensitive], locale: nil)`, then ø→o, ł→l, đ→d, œ→oe, æ→ae, then keep only `CharacterSet.alphanumerics`
("Wi‑Fi" → "wifi", "Ёлка" → "елка"). Word starts (for ranking) are the positions after a non-alphanumeric, at
letter↔digit changes and at lower→upper camelCase changes of the original text.

`SearchIndex.rank` tiers per field (compact text):

| Tier | Match |
|---|---|
| 1000 | exact |
| 900 | prefix of the whole text |
| 700 (+50 if it ends at a word end) | starts at a word start |
| 500 | word-initials acronym ("sni" → "Submit New Issue") |
| 300 | inner substring |
| 100 − 10 × gaps | subsequence; only for queries of 3+ characters and only when no target reached 300 |

A raw query with spaces also scores token-AND (every token must hit the same field at a word start or as a
substring; score = mean of the token tiers); the better of the two counts. Score = max over queries × fields of
tier × field weight × query weight. Order: score descending, then shorter compact text, then reading order.

## Hide cursor

A background app cannot hide the cursor with public API (`CGDisplayHideCursor` needs the foreground app; the
private `SetsCursorInBackground` trick is overridden by the Dock), so `.hide` parks it.
`MouseController.parkCursor(near:)` posts a plain mouseMoved (not `CGWarpMouseCursorPosition`, which skips hover
updates and suppresses real input for 0.25 s) to the middle of an edge of the screen containing the point, 1 pt
inside it (the arrow's hotspot is its tip, so the arrow body is mostly off screen). Edge order: right, bottom, left.
An edge is skipped when the Dock is on it (`com.apple.dock` `orientation`, missing = bottom) or another screen
touches it. Never the top edge (menu bar reveal in full screen, the notch), never a corner (hot corners). No edge
left → do not park.

## Settings (v0.2)

Tabs: General, Hotkeys, Hints, Search, Scroll, Grid, Free mode, Windows, Appearance, Ignored Apps, About. Every control binds to
`ConfigStore.shared.config` as in v0.1; each mode tab ends with its in-mode key reference. The layout name, the characters a mode can match and the defaults translated to the layout (`ConfigStore.makeDefaults`, behind the "Use Default…" / "Restore Default…" buttons) come from one `KeyboardLayoutStatus` shared by the tabs; it computes them when the window opens and again only when the layout changes (input source notifications, a tab appearing), never per redraw.
- General: "After a click" (stay / move back / move out of the way); sounds now cover every mode; "Keyboard layout:
  <name>" with the "Match default keys to <layout>" button when `LayoutTranslation.wouldChange`; Hyperkey section
  ("Caps Lock as Hyperkey (⌃⌥⇧⌘)", "Caps Lock alone: nothing / Escape"; while the option is on a "Status: Active / Not
  active" row from `HyperkeyController.isActive`, with a Retry button (`HyperkeyController.refresh()`) when the keyboard
  tap runs but the remap is not in effect or failed; `HyperkeyController.lastError` in full (several lines, selectable);
  and a note that this replaces macOS's "Use Caps Lock to switch input source").
- Hotkeys: a row per `HotkeyAction` (six); the caption says Hyper combos show as "Hyper J". A Hyper combo gets a note while Caps
  Lock does not work as the Hyperkey (`HyperkeyController.isActive`): a hint to turn the option on, or a warning that it
  is on but not active.
- Hints: "Show labels on" (all displays / display with the cursor / display of the focused window); note that `/`
  opens search.
- Search: maximum labeled results, click a single match automatically. A hand-edited value below 1 gets a warning:
  `SearchSession` still labels the best match (`max(1, maxResults)`).
- Grid: action level (1 key / 2 keys / 3 keys), start action, nudges per cell, "Free mode after Move", the
  "Quick select + free mode" preset button; a Displays section listing connected displays (name, size, portrait)
  with "Custom layout" per display (adds or removes a `GridDisplaySpec`, edited with the existing level editor) and a
  "Portrait displays" layout (`portraitSpec`). A `[` or `]` among the keys of a level in use gets a warning that it no longer
  moves the grid to another display (it works as a grid key), and the key reference leaves it out of the display row.
- Free mode: start speed, top speed, acceleration time, fast and slow multipliers, easing, scroll speed, idle
  timeout, exit in text fields, indicator; key bindings as comma-separated key names per action, validated with
  `FreeKeymap.problems` (inline error: not a key name, or also bound to another action and which one gets it) and
  `FreeKeymap.unreachableNames` with `KeyTranslator.character(for:)` (warning: not on the <layout> layout). The key
  reference shows only keys that work: valid, not taken by an earlier binding, typed by the layout.
- Windows: alphabet, font size, titles, move cursor to window, "Start in Mission Control" (with a note that it
  relies on an undocumented macOS interface).
- About: version, the `skeyctl` path inside the app with a "Copy install command" button
  (`ln -sf <path> /usr/local/bin/skeyctl`), and the command list (`SkeyCommand.usage`).

## skey-probe (v0.2)

All read-only (no events posted, no AX actions or attribute writes beyond what scans already do):

| Command | Output |
|---|---|
| `scan --search-text [--bundle id]` | targets with their search fields and the extra time spent |
| `search <query> [--bundle id]` | ranked matches for the query (`SearchIndex`, alternative layouts included) |
| `windows` | `WindowCatalog.listVisibleWindows` with anchors and timing |
| `mc [--delay N]` | waits N seconds (open Mission Control by hand meanwhile), dumps `MissionControl.snapshot()` |
| `focused` | focused element role, text input or not, focused window frame |
| `layouts` | ASCII-capable layout name, translated defaults, enabled layouts |
| `render-windows out.png [--live \| --mc] [--typed s] [--no-titles]` | window switcher overlay, synthetic, from the live window list or a Mission Control layout |
| `render-grid out.png [--typed qya] [--nudge dx,dy]` | grid overlay; a third key renders that subgrid key held (pending held-key nudge) |
| `render-search out.png [--query q] [--pending s] [--bundle id [--no-chromium]]` | search bar plus labels, synthetic or from a live scan |
| `render-free out.png` | the cursor indicator styles |

`render-hints`, `render-grid`, `render-search` and `render-free` take `--preset <name>`, `--appearance <file.json>`
(an `appearance` object) or `--user-config` (the look in config.json); `render-grid --cursor-action <action>` colors
the cursor marker for that action.

## Hyperkey

Opt-in (`hyperkey.capsLockToHyper`, default off): Caps Lock becomes Hyper (⌃⌥⇧⌘ held together), like Homerow 1.2.
Hotkeys such as "Hyper J" then work in skey and in every other app that reads the event's modifier flags.
No sudo, entitlement or Input Monitoring is needed: macOS 14.2+ restricts remapping only alphanumeric and
special-character source keys, and Caps Lock (usage 0x39) is not one of them. Only Accessibility (for the tap).

Remap (`HyperkeyRemapper`, SkeyPlatform/Input; pure list handling in `HIDKeyMapping`, SkeyCore):
- The event-system-level HID "UserKeyMapping" gets one entry: source Caps Lock (usage 0x700000039 = 30064771129) →
  destination F18 (0x70000006D = 30064771181). Writes: `/usr/bin/hidutil property --set <HIDKeyMapping.setArgument>`
  (without `--matching`, i.e. system level; a system-level SetProperty from a SimpleClient is unverified). Reads: one
  `IOHIDEventSystemClientCreateSimpleClient` for the app's life, `IOHIDEventSystemClientCopyProperty(client,
  "UserKeyMapping")` when its value holds skey's entry (no process), otherwise `hidutil property --get UserKeyMapping`
  parsed by `HIDKeyMapping.parse(hidutilOutput:)` (`(null)` → []); hidutil decides every "absent" answer.
  `HyperkeyRemapper` blocks and is thread-safe (calls serialized); the app calls it off the main thread.
- A set replaces the whole list and ignores nil, so every change is read-modify-write: install keeps the current
  entries and adds skey's exact pair once (`HIDKeyMapping.installing(into:)`, an existing copy keeps its place; nil
  when another entry maps Caps Lock → refusal) and writes even when it is already there (pushes it to every
  keyboard); uninstall removes skey's exact pair; an empty list is passed as `[]`, never nil.
  The user's own entries are kept; skey's entry is recognized by its exact source/destination pair and is the only
  one it ever removes. After a set, read back to confirm.
- Preflight, before any write, install refuses with a full sentence (`InstallResult.refused` → `lastError` as is):
  another entry already maps Caps Lock to something else (`HIDKeyMapping.foreignCapsLockEntry`, in the system-level
  list or in a keyboard service's own UserKeyMapping); a keyboard service (`IOHIDEventSystemClientCopyServices`,
  `IOHIDServiceClientConformsTo(1, 6)`) has a System Settings "Modifier Keys" remap of Caps Lock (a pair with source
  0x700000039 and another destination, read-only from the service's `HIDKeyboardModifierMappingPairs` and from the
  `com.apple.keyboard.modifiermapping.<vendor>-<product>-…` preference, global domain, current host; applied before
  UserKeyMapping so ours would never fire). Log only: a Karabiner virtual keyboard service is present; a keyboard's own
  UserKeyMapping differs from the system-level list (a system-level set replaces it).
- Caps Lock state: installing does not reset it, so if it is on (`IOHIDGetModifierLockState(kIOHIDCapsLockState)` on
  the IOHIDSystem connection) it is turned off first (`IOHIDSetModifierLockState(…, false)`), else capitals would stay
  on with no key left to turn them off.
- Lifetime: the mapping is global for all users and lasts until reboot (it survives logout and app exit). Ownership
  record in UserDefaults: the boot session UUID (`sysctl kern.bootsessionuuid`), recorded right before the write and
  dropped when the install is refused or fails (nothing written); uninstall and leftover
  cleanup act only on skey's exact pair (the record tells whether the leftover is from this boot).
- Reconcile (idempotent) runs at launch (with the option off it removes a leftover entry from a crash), on toggle,
  on wake (`NSWorkspace.didWakeNotification`), on `sessionDidBecomeActiveNotification` and when a keyboard is
  connected (IOKit `IOServiceAddMatchingNotification` for `IOHIDEventService` with PrimaryUsagePage 1, PrimaryUsage 6;
  debounced 0.5 s). Wake, a keyboard connection and the General tab's Retry write skey's own entry again even when
  it is listed (a listed entry does not prove every keyboard has it); an entry someone else installed is only read.
  Self-heal: a `flagsChanged` with keycode 0x39 (kVK_CapsLock) seen by the tap while the option is on means the
  mapping is not effective → write it again whoever installed it (at most every 30 s); an entry skey adds this way is
  recorded as its own. A change of only the alone action or the tap threshold updates the interceptor without
  reading the mapping; with the option off and no ownership record nothing is read.
- Every remapper call runs on a private serial queue (never main); `isActive` and `lastError` are published on main.
  A read that fails (`installedState()` nil) changes nothing: no ownership change, no remove/leave decision, the
  interceptor and guardian stay as they are. It is retried, like a failed write, after 2, 5, 15, 30 and 60 s. A write
  that could not be read back (`writtenUnverified`) counts as skey's. A preflight refusal is shown as is and not retried.
- Removed when the option is turned off, at `applicationWillTerminate` (the one place main waits for the queue), on
  SIGTERM/SIGINT/SIGHUP (DispatchSource signal sources on a private queue: when main has not started quitting 3 s
  after the first signal, or on a second signal, skey's entry is removed from that queue and the process `_exit`s),
  on `sessionDidResignActiveNotification` (fast user switching: the mapping is global) and on
  `willPowerOffNotification` (restored when the session becomes active or skey still runs 60 s later: the logout was
  cancelled); re-installed on session become-active. A failed removal keeps the interceptor (Hyper rather than a dead
  F18), the ownership record and the guardian, and is retried.
- Crash guard: while skey's own entry is installed, a guardian child process (the same skey executable started with
  `--hyperkey-guardian <parent pid>`, handled in main.swift before NSApplication starts: Foundation only, no
  LaunchServices check-in, no instance lock) waits for the parent to exit (`DispatchSource.makeProcessSource(.exit)`).
  2 s later, unless another main skey instance holds `skey.lock`, and only when the ownership record says skey
  installed the entry in this boot, it removes skey's entry (up to 3 attempts) and exits. It ignores
  SIGTERM/SIGINT/SIGHUP (a `pkill -x skey` reaches it too) and ends with its app. The app runs at most one, starts a
  killed one again (at once, then at most every 10 s), and dismisses it after a clean uninstall by writing `q` to its stdin pipe; after a failed
  removal at quit it keeps (or starts) one. The guardian starts once the install has finished: a crash during the
  write itself (milliseconds) is covered only by the next launch's reconcile.
- Failure (reading or writing fails → "Could not remap Caps Lock: <cause>"; preflight refusal → its sentence) →
  `HyperkeyController.lastError`, the interceptor's hyperkey stays off. A write whose read-back failed
  (`.writtenUnverified`) counts as skey's entry. A `--set` that hidutil did not finish within 3 s or that a signal
  ended may have applied: skey reads back and treats the entry as its own (installed or written-unverified), so it
  is guarded and removed at quit. Manual recovery (README): reboot, or
  `hidutil property --set '{"UserKeyMapping":[]}'` (clears all mappings).

Event tap (`KeyboardInterceptor.hyperkey`, `HyperkeyState`):
- F18 (`KeyCode.f18` = 0x4F) key down, its auto-repeats (`keyboardEventAutorepeat` = 1, F18 does repeat) and key up
  are swallowed; "held" from its key down to its key up.
- While held, every other keyDown, keyUp and flagsChanged event gets ⌃⌥⇧⌘ in the `KeyEvent` the handler sees
  (`modifiers ∪ .hyper`), and every keyDown and keyUp gets it in the CGEvent passed on: the generic masks
  (maskControl, maskAlternate, maskShift, maskCommand) and the left-side device bits (0x01, 0x20, 0x02, 0x08; OR mask
  0x1E002B). flagsChanged events are passed on with their own flags: F18's key up is swallowed, so nothing would tell
  apps that track modifiers from flagsChanged that ⌃⌥⇧⌘ went up again.
- F18 pressed and released with no other key event and no mouse button press in between (the latest left/right/other
  mouse down from `CGEventSource.secondsSinceLastEventType(.hidSystemState, …)`, read at the key up) and within
  `general.tapThreshold`: with
  `hyperkey.capsLockAlone == .escape`, post Escape (0x35) key down + up from a private-state event source (synthetic,
  marked with `SyntheticEventMarker`).
- Reset (not held) when the tap is re-enabled after `tapDisabledByTimeout`/`tapDisabledByUserInput`, when Secure Event
  Input is seen, when the settings change, and on any key event while held that happened at most 20 ms before it is
  processed (`KeyboardInterceptor.maxKeyStateEventAge`; an older, queued event may come before F18's key up) if
  `CGEventSource.keyState(.hidSystemState, 0x4F)` says F18 is up (a missed key up under Secure Input).

Limits (README): Caps Lock no longer toggles capitals and macOS's "Use Caps Lock to switch to and from ABC" stops
working while the option is on; Karabiner-Elements users should use Karabiner's own Hyper; the injected flags are
per event, so anything that reads global modifier state (NSEvent.modifierFlags, shortcut recorders such as Keyboard
Maestro's, modifier-clicks, pointer clicks) or tracks modifiers from flagsChanged does not see Hyper; install refuses
while Caps Lock is remapped elsewhere (own hidutil entry, Modifier Keys); it does not work in password fields (Secure Input);
an unbound Hyper+letter still reaches the app with ⌃⌥⇧⌘ and may hit a menu shortcut.

## Implementation notes (v0.2)

Details settled while implementing; they refine the sections above.

Modes:
- Activation never does AX, window-server or Mission Control queries inside the event tap callback: hint and search
  mode prepare their scan plan with `HintScanPlan.prepare` on a background queue (the "No active app" HUD and the search
  bar appear one main-queue turn later; keys typed meanwhile are kept), the window switcher checks Mission Control off
  main, defers `WindowCatalog.focus` to the next main-queue turn and runs `MissionControl.press` off main.
- The coordinator refuses a handover nested more than 4 deep (modes handing over to each other from `activate()`);
  the mode ends and an error is logged.
- Hint mode: a chain click on an app that was not frontmost (`.withCursor` picked the topmost window's owner)
  tolerates the app switch the click causes until the relabel. `.withFocusedWindow` uses the screen the focused
  window overlaps most when its center is on no screen; `.withCursor` with the cursor on no screen uses the primary
  screen; with no screens neither filters.
- `AfterClick.restore` does nothing when the cursor is already within 0.5 pt of the click point and skips a restore
  point that is on no screen any more.
- Grid held-key nudges: Space while a key is held runs the pending action once; Backspace while held takes the
  selecting key back without acting; Tab, Return, `[`, `]` and other keys run the pending action first. A 100 ms
  `CGEventSource.keyState(.hidSystemState)` poll runs the pending action if the key up was lost. The no-match sound
  plays only for a key of an active grid level that is not valid at the current stage.
- Search: the bar goes on the display filter's screen when `hints.displays` limits the labels to one display;
  while scanning, keys that only edit the query apply at once and keys that need matches are queued and replayed
  in order; with several modifiers on Return ⌃ wins over ⌘, then ⌥, then ⇧; "Funk" plays for a label letter that
  matches nothing and for Return with nothing focused; a target with empty search text is searched by its title.
- Window switcher: the normal path also ends on `NSWorkspace.activeSpaceDidChangeNotification`; the cursor moves to
  the label anchor only when focusing succeeded; "Funk" plays on letters that match no label.
- Free mode: the idle timeout counts from the last key down or the last moment a key was held or the cursor was
  gliding; Esc with ⌘ or ⌃ held passes through (⌥⌘Esc reaches Force Quit); the cursor re-sync compares the real
  cursor with the last 3 posted points (the reported location lags by a frame or two); clamped motion stays
  0.01 pt inside the far screen edges; the lost-key check also runs in the 20 Hz idle timer.

Platform:
- `KeyEvent.text` of a dead key is its spacing form ("^"); composition happens only in `TypingSession`.
  `KeyboardLayouts` and `TypingSession` call TIS and must run on the main thread.
- A lone Hyperkey tap's Escape goes to the key handler first (so it can end a skey mode like a real Escape) and is
  posted only when the handler passes it. `HyperkeyState`: an F18 auto-repeat while not held (after a reset with Caps
  Lock still down) makes it held again, without a tap.
- The Hyperkey remap is in place only while the option is on, the keyboard tap runs and this login session is
  active (without the tap Caps Lock would be a dead F18). A Caps Lock → F18 entry that was already there (installed by
  someone else) is used as the Hyperkey while the option is on and is never removed.
- `HIDKeyMapping.parse` returns nil for an entry with keys other than Src and Dst, so a list skey would lose data from
  is never rewritten; empty output with exit status 0 counts as "(null)".
- `parkCursor` does nothing while a mouse button is held; on the left edge the point is minX + 1. `mouseDown`
  cancels a drag animation in flight.
- Search text: a title or description without letters or digits ("+", "—") does not count as a name, so the
  fallbacks still run; texts of one non-row child are joined into one cell and the cells into one name, dropping
  repeated adjacent texts; reads inside a target also stop at the 60 ms soft deadline.
- `WindowCatalog`: the timeout parameter only caps the AX deadline (min(timeout, 150 ms)); `hasWindow` and
  `topmostWindowOwner` use the switcher's normal-window rule and need a positive-area overlap; `hasWindow` returns true
  when the window server cannot be asked. An AX window whose ID belongs to no candidate is never used for the frame
  fallback; a candidate matched to an unlistable AX window (floating panel, minimized) is dropped.
- `MissionControl` looks only at the Dock on macOS 13–26 (WindowManager on 27+, the Dock as fallback);
  `observeOpening` calls back once per opening, when the overview's AX tree exists (the Dock notification comes before
  it); the parser also accepts thumbnails one level down inside an AXGroup within `mc.windows`.
  `MissionControl.prewarm()` pays the first AX contact with the Dock (about 50 ms) at launch.

Core:
- Window anchors: the label goes at the center of the largest axis-aligned rectangle inside the visible region
  (equal areas: the one nearest the window center); visible pieces under 1 pt do not count, so a window showing only a
  hairline is `covered`. A covered window is anchored at the center of its largest on-screen part, or at its center
  clamped onto the nearest screen when it is entirely off screen.
- Search ranking: the acronym tier may skip word starts ("gs" matches "Group and sort"); a subsequence placement with
  10 or more gaps does not match.
- `FreeKeymap`: when `KeyEvent.character` is nil (synthetic events, tests) the US-ANSI character of the key code is
  used; character names are compared lowercased.
- `LayoutTranslation` translates `free.keys` all or nothing (translating per list could create duplicates across lists,
  e.g. AZERTY back q→a and slow a→q), and skips it when one entry is untranslatable or the result has a new
  `FreeKeymap` problem.
- `SkeyCommand`: extra aliases "hint", "window", "preferences"; `skey://status` is rejected by `parse(url:)` (the
  table has no URL for it).
- Config decoding: `nudgesPerCell` below 1 falls back to 4; `displaySpecs` entries without a display name are dropped
  one by one.

App:
- skeyctl: when skey is not running, `exit`, `<mode> off` and `reload` do not launch it (they print "skey is not
  running; nothing to do" and exit 0); only mode toggle/on, `settings` and `enable`/`disable`/`toggle` open the
  `skey://` URL, preferring the skey.app that contains the skeyctl (the `/usr/local/bin` link is resolved).
  `status --json` adds `"running": true` and prints `{"running":false}` (exit 3) when skey is not running.
- An unknown `skey://` URL is logged and ignored (no beep). `URLCommand` only keeps the scheme and the reference table.
- SIGTERM, SIGINT and SIGHUP quit through `applicationWillTerminate` (a second signal, or the 3 s watchdog when main
  never starts quitting, removes skey's own Hyperkey entry at once and exits with 128 + signal).
- The bundle's `CFBundleVersion` is 2; skeyctl is signed separately (identifier `dev.skey.app.skeyctl`, hardened
  runtime only with `SKEY_SIGN_IDENTITY`) before the app is signed.

Overlay and settings:
- Panel levels above the content level: search bar +1, HUD +2, cursor indicator +3. When labeled elements lie under
  the search bar's top spot the bar moves to a lower spot (sticky, preferring one that keeps the focused match
  visible). The cursor indicator's offset scales with the Accessibility pointer size (1…4). Panels do not set
  `sharingType`.
- The settings window is 740 × 660 (ten tabs). Key validation uses the current keyboard layout (falling back to the US
  set); Restore/Use Default use `store.makeDefaults()`; a slider shows a note when the file holds a value outside its
  range; the Search "Labeled results" slider runs 5…150 in steps of 5; the About tab lists `SkeyCommand.usage`.

# Extended keymap

Hold keys, grid commands and a few grid options. Everything here is off by default (empty lists, `holdToNudge` true), so a
config without these fields behaves as in v0.2.

## Hold keys (`general.holdKeys`)

- `HoldKeys` lists side-specific modifier key names (`ModifierKeyName`: leftCommand … rightControl, fn) for move,
  drag, rightButton, middleButton, backButton, forwardButton. Unknown names are ignored.
- `KeyEvent.heldModifierKeys`: the side-specific modifier keys held after the event, from the device bits of the
  physical flags (`KeyboardInterceptor.heldModifierKeys(flags:)`; a modifier without device bits counts as both
  sides). Set on key and flagsChanged events.
- `HoldKeys.resolve(action, held:, allowDrag:)`: the first held button list (right, middle, back, forward) replaces
  the button and keeps the click count; drag (if allowed) wins over move; otherwise the kind stays. `consumed` = the
  generic modifiers of the held hold keys; they are removed from the click modifiers.
- Grid mode resolves with the held keys of the acting key's key down (stored in `GridHeldNudge`) or of Space;
  `allowDrag: true`. Hint mode resolves on the last label letter; `allowDrag: false` (a drag key is then not a hold
  key and its modifier stays a click modifier).

## Grid commands (`grid.keys`)

- `GridKeys` maps each `GridCommand` (executeMove, toggleContinuous, cycleActionLevel, previousScreen, nextScreen,
  increaseOpacity, decreaseOpacity) to a list of `KeyCombo`s (decoded combo by combo). Grid mode feeds every event to
  a `KeyComboMatcher<GridCommand>` (the generic form of `HotkeyMatcher`, same press/tap/double-tap rules, tap threshold
  and double-tap interval from `general`) before its built-in keys, so a press combo here wins over the built-in
  meaning of the same key (bound ↑/↓ no longer nudge). Modifier taps fire on the modifier's key up; modifier events
  still pass.
- `Mode.claimsHotkey(combo)` (default false): the coordinator skips a fired global hotkey whose combo the active mode
  claims, and the event goes to the mode. Grid mode claims the combos of `grid.keys` while active, so a left ⌥ tap
  bound to both `hotkeys.free` and `grid.keys.executeMove` moves the cursor inside the grid and toggles free mode
  elsewhere.
- executeMove: moves (forced `.move`, hold keys ignored) to the pending held key's point, else to where Space would
  act; then finishes like a move (free mode after move, continuous). A pending drag drops there instead.
- Other commands first run a pending held action. toggleContinuous = Return. cycleActionLevel: subgrid → level2 →
  level1 → subgrid for this activation; the selection starts over (a pending drag stays); HUD flash
  "Action level: …". previous/nextScreen = [ / ]. Opacity: ± 0.1 within 0.1…1, rounded to 0.01, written to
  `store.config.grid.opacity` (saved) and redrawn; HUD flash "Opacity N%".
- Commands are ignored while a drop animation runs.

## Other fields

- `grid.holdToNudge` false: the selecting key acts on its key down (no held-key nudge); hold keys still apply.
- `grid.monitor` `.lastUsed`: the display whose frame matches the one recorded by the last `setScreen`
  (`GridLastScreen.frame`, process-wide, main thread); the display with the cursor otherwise.
- `free.scrollFastMultiplier` / `free.scrollSlowMultiplier` (nil = the movement multipliers) scale the wheel keys.
- `grid.backdropOpacity` (0…1, default 1, clamped on read) → `GridOverlayState.backdropOpacity`: multiplies the alpha
  of every backdrop region (cell tints, subgrid-stage dim, highlight tint; regions at 0 are dropped) and of the label
  chips. Lines, label text, the cursor marker and outlines keep their strength. Below 0.95 the text of undimmed
  labels (alpha ≥ 0.5) gets a dark stroke under the fill (`GridOverlayView.textOutline`, width 11% of the font size).
- `grid.labelScale` (0.5…2, default 1, clamped on read) → `GridOverlayState.labelScale`: label size =
  clamp(auto, 10, 22) × scale (`GridOverlayView.labelSize`), kept to 70% of the cell height when enlarged and to
  6…44 pt. Both settings are sliders on the Grid tab.
- `skey-probe render-grid --user-config` renders with the layout and look of the user's config.json
  (`--backdrop`, `--label-scale`, `--opacity` override).

# Appearance

`SkeyConfig.appearance: AppearanceConfig` (SkeyCore `Appearance.swift`, presets in `AppearancePresets.swift`) holds
the look of the grid, the hint labels and the free mode dot. The window switcher, scroll overlay, HUD and search bar
keep their fixed look.

## Model and config file

- `AppearanceConfig { basedOn: AppearancePreset, grid: GridAppearance, hints: HintAppearance, freeIndicator:
  FreeIndicatorAppearance }`. Presets: `skeyDark` (the look before Appearance existed, constant for constant),
  `skeyLight`, `pastel`, `highContrast`; `AppearanceConfig.preset(_:)` returns the full set. `isModified` =
  differs from `.preset(basedOn)`; `reset()` goes back to it.
- Decoding reads `basedOn` first, then each part with `init(from:base:)` (`BasedCodable`): a missing or invalid
  field takes the preset's value, numbers are clamped. Encoding writes only the fields that differ from the preset,
  so an untouched look is `{"basedOn": "skeyDark"}`.
- No `appearance` key: `AppearanceConfig.legacy(hintTheme: hints.theme)` = skey dark with the hint colors of the old
  theme. `hints.theme` stays in the file for older builds; the app sets it to `HintAppearance.nearestTheme` whenever
  the hint colors change. An older build drops `appearance` the next time it saves the config.
- `RGBA` is written `"#RRGGBBAA"`; reading also takes `#RGB`, `#RGBA`, `#RRGGBB`, no `#`, and `[r, g, b(, a)]`
  arrays of 0…1. Equality compares the 8-bit values.
- `FontSpec { family ("system-monospaced" (default), "system" or a family name), weight 100…900 (rounded to
  hundreds), italic, yOffset −0.5…0.5 of the font size, positive = down }`.

## Rendering

- The look travels in the Equatable overlay states: `GridOverlayState.style` and `.cursorAction`,
  `HintOverlayState.style` (nil = `.theme(theme)`), `CursorIndicatorState.appearance`. Modes read it from the config
  snapshot when they activate, so the overlay shows a change the next time a mode opens.
- `GridOverlayView` resolves the style into `GridPalette` (CGColors, nil = not drawn) when the style changes and
  then clears its chip sprites. Cell tints: `checkerboard` = `colors[(row + col) % n]`, `cycle` =
  `colors[(index / block) % n]` in reading order (block 0 = the cells split evenly); clear colors make no region.
  Line styles: lines as before; `dots` = one dot per unique vertex; `crosses` = two short bars per vertex; `none`;
  width 0 turns a level off. Label shadow: one transparency layer per frame, only when visible. Outline `auto`:
  dark text gets a light outline when the backdrop is faded.
- Cursor marker: radius from `cursor.radius` (ring, ticks and dot scale by radius / 8); the color follows
  `GridCursorAction` = `.drag` while a drag origin is set, else `HoldKeys.resolve(current action, held modifiers,
  allowDrag: true)` (left click → primary, right click → rightButton, move, drag, anything else → other). The grid
  redraws when a modifier change or Tab changes it.
- Fonts (`GlyphFont`, `OverlayDrawing.swift`): the system names map to `monospacedSystemFont` / `systemFont`; other
  families go through `NSFontManager.font(withFamily:traits:weight:size:)`; italic takes the italic face or a
  slanted copy; a family that is not installed falls back to the system monospaced font (`isFallback`; the Appearance tab
  warns). Proportional fonts: the layout pitch is
  the widest label character, so every plate of one label length has one size, and the text is drawn at its real
  advances centered on the plate. Monospaced fonts keep the uniform fast path. `GlyphFontCache` keys by spec and
  half-point size.
- Hint labels (`HintStyle(appearance:fontSize:)`): optional border and shadow, a vertical gradient when
  `backgroundBottom` is set, corner radius = max(2.5, size × roundness) (0 = square). The search mode's emphasized
  label keeps its fixed look.
- Free mode dot (`CursorIndicatorLayout`): `size` is the dot diameter; the button-down and scrolling shapes scale
  with it; the offset scales with the system pointer size; the indicator panel is resized when the size changes.

## Appearance tab (`AppearanceSettingsView`)

- Preset picker (a confirmation before replacing a modified look), "Modified" marker, Reset to Preset. Sections:
  cells, lines, letters, plates, selection, cursor, grid font, hint labels, free mode dot, and the grid Opacity /
  Backdrop opacity / Label size sliders (the same bindings as the Grid tab).
- `ColorRow`: a hex field plus `ColorPicker` with opacity; picked colors are converted to sRGB (P3 is clamped).
  `FontRows`: installed families (`NSFontManager.availableFontFamilies`, monospaced-only filter), a warning when the
  configured family is not installed, weight, italic, vertical offset.
- Preview (`AppearancePreviewModel`, `AppearancePreview` in SkeyOverlay): renders offscreen through the
  `OverlaySnapshot` host views, at most every 60 ms, only the pictures whose inputs changed: a 330×230 piece of the
  grid at real size for the user's `grid.spec` on a 1512×982 screen (stage Start / Cell / Subgrid, cursor action,
  light or dark sample content), four hint labels (two with a typed prefix) and the free mode dot in its three
  states.
- The Hints tab's theme picker sets only the hint colors (`HintAppearance.withColors(of:)`, the font stays) and shows
  "Custom" when no theme matches.
