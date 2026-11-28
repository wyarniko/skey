# skey — roadmap

Platform: macOS 13+, Swift, AppKit + SwiftUI for Settings. Core: `CGEventTap` for intercepting keys,
`AXUIElement` for the element tree, `CGEvent` for synthesizing mouse and wheel events, non-activating
`NSPanel`s for the overlay on every display.

### MVP (v0.1) — four modes and basic settings

1. **Menu bar app**: icon, a menu with modes, Settings and Quit; an Accessibility permission request
   with instructions; launch at login (`SMAppService`).
2. **Hotkeys**: recording a shortcut in Settings, global registration, modifier-only shortcuts and
   `tap` (press and release); while a mode is active, the event tap swallows the keyboard and gives it
   back on `Esc`.
3. **Hint mode**:
   - walking the AX tree of the frontmost app with a timeout, filtering clickable roles; menu bar and
     status bar; turning on `AXManualAccessibility` for Chromium/Electron;
   - an overlay with labels, a prefix-free alphabet (as in Vimium), filtering while typing,
     highlighting the typed part;
   - actions: left, double and right click, ⌘-click, click with held modifiers, hover without
     clicking; picking the action before typing a label;
   - chain clicks (the mode stays open), turning itself off in text fields;
   - ignored apps.
4. **Scroll mode**: finding scroll areas, a frame around the active area, `h/j/k/l`, `Shift` for a
   dash, `d/u`, `gg/G`, `Tab` and digits to switch areas, horizontal scrolling, speed and reverse
   settings.
5. **Grid mode**: two levels + a subgrid, configurable key sets and sizes, `Space` for the cell
   center, `Backspace`, all 5 buttons, double/triple click, move, drag and drop, click with modifiers,
   continuous mode, moving to another display.
6. **Settings** (SwiftUI): hotkeys, label alphabet, label size and theme, grid parameters, scroll
   speeds, ignored apps, launch at login. Stored as JSON in
   `~/Library/Application Support/skey/config.json` so it can be edited by hand.

### v0.2

- **Free mode** with easing and speed multipliers, an indicator dot at the cursor, auto-off.
- **Search mode** (Spotlight-like search for elements by text).
- **Nudges** in the subgrid and a "quick select + free mode" preset.
- **Mission Control**: labels on windows; a window switcher with a single letter per window.
- **URL scheme** `skey://hints`, `skey://grid`, `skey://scroll`, `skey://free`, `skey://toggle`
  and a CLI for Raycast, Karabiner, skhd.
- Multiple displays: labels on the display with the cursor or on all of them, a grid config per
  display.
- Sounds, returning the cursor after a click, hiding the cursor after a click.
- Hyperkey and `CapsLock → Hyperkey` through a built-in remap.
- Translating the default keys to the user's keyboard layout.

### v0.3 — maturity

- Full customization of the overlay style: colors, opacity, fonts, letter backgrounds, presets.
  **Done:** the Appearance tab with a live preview and the `appearance` key in `config.json`. Four
  presets and a custom style on top of the chosen preset. Grid cells, lines, letters, plates, font,
  cursor per action, hint labels and the free mode dot are all configurable. Details in the README
  ("Appearance") and in `ARCHITECTURE.md` ("Appearance").
- Custom actions: a hotkey changes any setting, with a toast.
- Per-app overrides: own hotkeys, alphabet and scroll areas for a specific app.
- Click history, repeating the last action, deterministic labels ranked by frequency.
- Copying an element's text to the clipboard.
- Before/after action hooks and JSON IPC for automation and agents.
- Auto-update (Sparkle), a Homebrew cask, diagnostics (`--doctor`, a Secure Input check).

### Implementation notes

- Permissions: `AXIsProcessTrustedWithOptions` for AX and the event tap; without it the event tap
  cannot be created.
- Secure Input (password fields) blocks the event tap: show a warning instead of silently not
  working.
- Chromium/Electron web content appears in the AX tree only after setting the
  `AXManualAccessibility` (or `AXEnhancedUserInterface`) attribute on the application element; unset
  it on exit, otherwise the browser slows down — exactly what Homerow 1.5.3 fixed.
- Walk the AX tree in the background with time and depth limits, otherwise it hangs on thousands of
  elements (Homerow #189). Cache per window, update incrementally for chain clicks.
- Click: a down/up pair of `CGEvent(mouseEventSource:mouseType:mouseCursorPosition:mouseButton:)`,
  `setIntegerValueField(.mouseEventClickState)` for double/triple, `flags` for modifiers;
  `AXUIElementPerformAction(kAXPressAction)` as a fallback for elements that ignore a synthetic
  click.
- Scrolling: `CGEvent(scrollWheelEvent2Source:units:.pixel…)`, taking "natural scrolling" and
  third-party utilities like Mos into account.
- Overlay: an `NSPanel` with `.nonactivatingPanel`, `ignoresMouseEvents = true`, a level above
  `.statusBar`, `collectionBehavior` `.canJoinAllSpaces` + `.fullScreenAuxiliary`, one window per
  `NSScreen`.
- Label alphabet: generate it as a prefix-free code and place the shorter, more frequently used
  labels closer to the screen center or the focus.
- Open source references: Neru (Go, MIT, hints + recursive grid + bisect + scroll), Scoot (Swift,
  hints + grid + freestyle), Vimac (Swift, archived, by the author of Homerow), Shortcat, keymouse
  (Rust), Mousio.
