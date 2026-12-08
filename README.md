<p align="center"><img src="Design/logo-1024.png" width="160" alt="Collide logo"></p>

# Collide

Smart tiling for floating windows on macOS. Windows stay free-floating, but
they collide instead of overlapping: drag or resize one and its neighbours make
room, keeping a consistent gap and loosely snapping to useful layouts.

> Status: **step 1, foundation, plus settings and menu bar UI.** Collide runs in
> the menu bar, tracks every window live and can apply layouts on demand.
> Collisions (step 2) aren't built yet.

## Roadmap

1. **Foundation** (this): menu bar app, Accessibility permission, live window
   tracking (open, close, move, resize, minimise, focus), ghost classification.
2. **Collision and layout engine** (pure Swift, unit tested): configurable gap,
   neighbours shrink/expand with no overlap, soft snapping to halves, half +
   stack, quarters, half + three-stack. Option+drag places freely,
   Option+Shift+drag onto a window swaps them.
3. **Live drag feel + rich menu bar**: preset and custom layouts, suggestions.
4. **AeroSpace-style workspaces.**

## Architecture

```
Sources/
  CollideCore/        Platform-free. Builds and tests anywhere.
    Geometry.swift      Point / Size / Rect in AX coordinates (top-left origin)
    Window.swift        WindowID, WindowSnapshot, WindowKind (managed | ghost)
    GhostClassifier     Decides which windows never collide
    WindowStore         Event-sourced window list: WindowEvent in, WindowChange out
  Collide/            The macOS app (AppKit + Accessibility).
    AX.swift            Typed AXUIElement wrappers, window id, setFrame
    AppObserver         One AXObserver per app, forwards notifications
    WindowTracker       AX + NSWorkspace -> WindowEvents -> WindowStore
    MenuBarController   Status item: suggestions popup (left click), diagnostics (right click)
    PopupView           The "suggestion first" popup in a non-activating panel
    SettingsWindow      Grove settings: General, Layouts, Permissions, Windows, Shortcuts
    SettingsStore       Persists CollideSettings (UserDefaults JSON), launch at login
    LayoutApplier       Moves windows into a layout (minimal, before the engine)
    HotKeys             Global ⌃⌥ shortcuts (Carbon, no permission needed)
    Theme               Grove colours, grain, controls, layout previews, menu bar icon
```

`CollideCore` also holds `Layouts.swift` (presets, layout maths, suggestions)
and `Settings.swift` (the Codable settings model).

## Settings and menu bar

- **Left click** the menu bar icon: suggestion popup. It counts the windows on
  the focused display and leads with a layout ("4 windows, try Half + three"),
  with a big preview, an Apply button and alternatives.
- **Right click**: the diagnostics menu (window lists, event logging).
- **Settings** (popup › Settings…, or open Collide again from Finder): General
  (gap, edge padding, snapping, neighbour mode), Layouts (presets and custom
  layouts saved from your current windows), Permissions, Windows & exclusions
  (per-app Collide / Float / Ignore, float size), Shortcuts (drag modifier).

Shortcuts: ⌃⌥Space popup, ⌃⌥Return apply the suggestion, ⌃⌥1–9 apply a
layout, ⌃⌥C toggle collisions.

Wired now: layouts, suggestions, gap and edge padding when applying, per-app
rules and float size (window classification), launch at login, shortcuts.
Stored for the collision engine (step 2): snapping strength, neighbour mode,
collisions on/off, smooth animations, drag modifier, popups float.

The collision engine (step 2) goes in `CollideCore`, takes `WindowChange`s from
`WindowTracker.onChange` and returns target frames, which the app applies with
`AXUIElement.setFrame`. Keeping it free of macOS APIs means it can be tested
exhaustively without a Mac in the loop.

### Ghost windows

A window is a ghost (floats above, never collides, never moved) when any of these holds:

- its role isn't `AXWindow`, or its subrole isn't `AXStandardWindow` (dialogs,
  sheets, floating panels, system dialogs)
- it's modal
- it can't be resized (About boxes, most settings windows) or has neither
  fullscreen nor minimise buttons
- it's smaller than 360×220 in both dimensions
- its app is on the always-ghost list (System Settings, Calculator, ...)

Per-app overrides live in `GhostRules` and will be exposed in settings.

## Build and run (macOS 13+)

```sh
swift test                 # CollideCore unit tests
scripts/bundle.sh          # builds build/Collide.app
open build/Collide.app
```

On first launch macOS asks for Accessibility access. Turn Collide on in
System Settings › Privacy & Security › Accessibility; tracking starts
immediately, no relaunch needed.

Rebuilding changes the ad-hoc signature, so macOS may silently revoke the
grant. If tracking stops after a rebuild, remove Collide from the
Accessibility list and add it again, or run
`tccutil reset Accessibility com.tuxzer.collide`. Setting
`COLLIDE_SIGN_IDENTITY` to an Apple Development identity avoids this.

To watch window events live:

```sh
COLLIDE_VERBOSE=1 build/Collide.app/Contents/MacOS/Collide
```

or turn on "Log Window Events to Console" in the menu and read them in Console.app
(subsystem `com.tuxzer.collide`).

### Known limits

- Windows on other Spaces aren't listed by Accessibility until you visit that Space.
- Hidden apps' windows are treated like minimised ones (out of the layout).
- Only regular (Dock) apps are tracked; menu bar utilities' popovers are ignored.

## Logo

`Design/logo-1024.png`: two rounded windows merging, on a pastel forest-green
squircle. It becomes the app icon at build time. The menu bar uses a
monochrome template version drawn in code (`MenuBarIcon` in `Theme.swift`).
