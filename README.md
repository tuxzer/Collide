<p align="center"><img src="Design/logo-1024.png" width="160" alt="Collide logo"></p>

# Collide

Smart tiling for floating windows on macOS. Windows stay free-floating, but
they collide instead of overlapping: drag or resize one and its neighbours make
room, keeping a consistent gap and loosely snapping to useful layouts.

> Status: **collisions are in.** Drag or resize a window and its neighbours
> shrink, grow or move live so nothing overlaps; drops snap softly to layout
> slots and edges. Next up: AeroSpace-style workspaces.

## Roadmap

1. **Foundation** (this): menu bar app, Accessibility permission, live window
   tracking (open, close, move, resize, minimise, focus), ghost classification.
2. **Collision and layout engine** (pure Swift, unit tested): configurable gap,
   neighbours shrink/expand with no overlap, soft snapping to halves, half +
   stack, quarters, half + three-stack. Option+drag onto a window
   swaps them.
3. **Live drag feel + rich menu bar**: preset and custom layouts, suggestions.
4. **AeroSpace-style workspaces.**

## Architecture

```
Sources/
  CollideCore/        Platform-free. Builds and tests anywhere.
    Geometry.swift      Point / Size / Rect in AX coordinates (top-left origin)
    Window.swift        WindowID, WindowSnapshot, WindowKind (managed | ghost)
    GhostClassifier     Decides which windows never collide
    Collision.swift     The collision engine (drag start + current frame -> neighbour frames), swap
    Separation.swift    The solver under it: closest arrangement with no overlaps
    MoveHistory.swift   Where windows were before each step, for undo
    FocusZoom.swift     Grows one window and shrinks the rest around it
    Visibility.swift    Which windows are buried and stay out of a drag
    Snapping.swift      Soft snapping to layout slots, screen edges and neighbours
    WindowStore         Event-sourced window list: WindowEvent in, WindowChange out
  Collide/            The macOS app (AppKit + Accessibility).
    AX.swift            Typed AXUIElement wrappers, window id, setFrame
    AppObserver         One AXObserver per app, forwards notifications
    WindowTracker       AX + NSWorkspace -> WindowEvents -> WindowStore
    MenuBarController   Status item: suggestions popup (left click), diagnostics (right click)
    PopupView           The "suggestion first" popup in a non-activating panel
    SettingsWindow      Grove settings: General, Layouts, Permissions, Windows, Shortcuts
    SettingsStore       Persists CollideSettings (UserDefaults JSON), launch at login
    LayoutApplier       Moves windows into a layout
    DragController      Drags from press to settled result, new windows, snap preview, animation
    WindowMover         Moves windows, one queue per app, and checks they arrived
    HotKeys             Global ⌃⌥ shortcuts (Carbon, no permission needed)
    Theme               Grove colours, grain, controls, layout previews, menu bar icon
  CollideE2E/         End-to-end test: test windows and a simulated mouse
```

`CollideCore` also holds `Layouts.swift` (presets, layout maths, suggestions)
and `Settings.swift` (the Codable settings model).

## Settings and menu bar

- **Left click** the menu bar icon: suggestion popup, centred under the notch
  (or the middle of the menu bar). It counts the windows on
  the focused display and leads with a layout ("4 windows, try Half + three"),
  with a big preview, an Apply button and alternatives.
- **Rearrange windows in the popup**: the preview shows your real windows in
  the layout's slots. Drag one onto another (or click two) to swap them, for
  example the two halves, or swap in a window from the "Not placed" row. If
  the windows are already in a layout, the popup opens on that layout
  ("Arranged as Halves") and a swap moves only those two windows. After
  Apply, further swaps move the windows live.
- **Right click**: the diagnostics menu (window lists, event logging).
- **Settings** (popup › Settings…, or open Collide again from Finder): General
  (gap, edge padding, snapping, neighbour mode), Layouts (presets and custom
  layouts saved from your current windows), Permissions, Windows & exclusions
  (per-app Collide / Float / Ignore, float size), Shortcuts (drag modifier).

Shortcuts: ⌃⌥Space popup, ⌃⌥Return apply the suggestion, ⌃⌥1–9 apply a
layout, ⌃⌥Z undo, ⌃⌥F focus zoom, ⌃⌥C toggle collisions. None of them need
Input Monitoring: macOS only tells Collide about these exact combinations.

Every setting is live: gap and edge padding, snapping strength, neighbour
mode (shrink / push / stop at edge), collisions on/off (⌃⌥C), smooth
animations, drag modifier, per-app rules and float size.

### How collisions work

`DragController` runs a drag in steps:

1. **Press.** Note where every visible window is.
2. **Identify.** The window near the pointer whose frame starts changing is
   the one being dragged. (Hit-testing isn't enough: macOS lets you grab an
   edge from a few points outside the window.)
3. **Collide.** Up to 90 times a second, read its live frame from the window
   server and ask `CollisionEngine.resolve` where everything else should be.
4. **Drop.** Snap, resolve once more, animate into place.
5. **Settle.** Read back where windows really are. If an app refused a size or
   macOS moved something, resolve again from the real frames.

**The engine** is a function of *(frames at drag start, current dragged
frame)*, so dragging back restores neighbours and nothing drifts. It decides
what each window would like, then `Separator` finds the closest arrangement
where nothing overlaps: every pair of windows gets a relation (left of, above,
...), each axis is solved exactly for those relations, and pairs are flipped
while that disturbs the windows less.

- **Resize:** the dragged edge is a divider. Windows across it follow, and so
  do windows lined up with it on your side (the other half of a stack).
- **Move:** windows in the way shrink to their minimum, then get pushed, and
  pushes pass along. Cover enough of a window (or a whole stack) and it takes
  the spot you came from. Push mode moves before shrinking; stop mode only
  moves the dropped window.
- **Squeezed windows grow back** when the window that squeezed them moves away or closes.
- **New windows** share the space with whatever they open on top of
  (Settings › General › Make room for new windows).
- **Left alone:** windows buried behind others, on other Spaces, or parked by AeroSpace.
- **Snapping:** `Snapper` settles a drop into a nearby layout slot (green
  preview) or onto nearby edges, scaled by the snapping slider.
- **⌥ drag** onto a window swaps the two. The modifier is configurable and can be pressed mid-drag.

**`WindowMover`** talks to each app on its own queue and only sends the newest
target, so a slow app can't hold up the drag. It checks that windows arrived,
retries, and reports sizes apps refuse.

### Undo and focus zoom

- **⌃⌥Z** puts windows back where they were before the last drag, layout or new
  window, up to 30 steps (`MoveHistory`). Steps on another workspace wait until
  you're back there.
- **⌃⌥F** grows the current window to 70% of the screen and shrinks the others
  around it (`FocusZoom`). Press it again, or ⌃⌥Z, to put everything back. With
  another window focused, the zoom moves to that one.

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
scripts/e2e.sh             # drags real windows (after bundle.sh; takes over the mouse)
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

## Updates and releases

Collide checks its [latest GitHub release](https://github.com/tuxzer/Collide/releases/latest)
every six hours. With "Update automatically" on (Settings › General) it
installs a new version after five idle minutes and reopens. You can also click
"Update to …" in the popup. The repository has to be public for this to work.

An update is only installed if it's signed with the same certificate as the
running app. That also keeps the Accessibility permission across updates.

- **Once, before the first release:** run `scripts/setup-signing.sh` on your Mac.
  It makes the certificate and saves it as the `COLLIDE_SIGNING_P12` secret.
  Keep a backup of `~/.collide-signing`.
- **Each release:** add `docs/releases/vX.Y.Z.md`, then run Actions › Release
  with the tag.
- `scripts/test-update.sh` runs a full update in CI, including the permission.

## Logo

`Design/logo-1024.png`: two rounded windows merging, on a pastel forest-green
squircle. It becomes the app icon at build time. The menu bar uses a
monochrome template version drawn in code (`MenuBarIcon` in `Theme.swift`).
