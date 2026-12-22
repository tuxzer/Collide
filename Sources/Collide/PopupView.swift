import AppKit
import SwiftUI
import Combine
import CollideCore

/// Snapshot of what the popup shows, taken when it opens.
struct PopupModel {
    var windowCount: Int
    var screenName: String
    /// Windows on the display, most recently focused first.
    var windows: [PopupWindow]
    /// Best first. Empty when there's nothing to arrange.
    var layouts: [LayoutPreset]
    /// The layout the windows already sit in, if any.
    var currentLayoutID: String?
    /// For layouts the windows already sit in: window indices in slot order.
    var slotOrders: [String: [Int]]
    var isSuggestion: Bool
    var accessibilityGranted: Bool
    /// For layouts the windows already sit in: the slots resized to match the
    /// windows, so sizes you set by dragging show up (and stay) here.
    var cells: [String: [UnitRect]] = [:]

    /// Default slot order for a layout: what's on screen now, else focus order.
    func initialOrder(for layout: LayoutPreset) -> [Int] {
        slotOrders[layout.id] ?? Array(windows.indices)
    }
}

/// Keys the popup's panel catches before SwiftUI sees them.
final class PopupKeys: ObservableObject {
    /// +1 for Tab, -1 for Shift-Tab.
    let cycle = PassthroughSubject<Int, Never>()
    /// ⌃⌥Return while the popup is open: apply what it shows.
    let apply = PassthroughSubject<Void, Never>()
}

struct PopupWindow: Equatable {
    var id: WindowID
    var app: String
    var title: String
}

/// The menu bar popup, "suggestion first" variant: a headline suggestion with
/// a big preview, one Apply button, alternatives, then a short menu.
struct PopupView: View {
    var model: PopupModel
    var keys = PopupKeys()
    /// Layout plus window ids in slot order. True when at least one window moved.
    var apply: (LayoutPreset, [WindowID]) -> Bool
    var openLayouts: () -> Void
    var openSettings: () -> Void
    var grantAccess: () -> Void
    var quit: () -> Void
    /// Set when a newer release is ready to install.
    var updateVersion: String?
    var installUpdate: () -> Void = {}

    @State private var pickID: String?
    @State private var applied = false
    /// Window indices in slot order (then the ones not placed). nil = the
    /// layout's initial order; set once you move something.
    @State private var order: [Int]?
    /// Slot sizes you changed by dragging the gaps in the preview, per layout.
    @State private var sizes: [String: [UnitRect]] = [:]

    private var selected: LayoutPreset? {
        model.layouts.first { $0.id == pickID } ?? model.layouts.first
    }

    /// The layout with the sizes shown in the preview.
    private func sized(_ l: LayoutPreset) -> LayoutPreset {
        var out = l
        out.cells = sizes[l.id] ?? model.cells[l.id] ?? l.cells
        return out
    }

    /// Tab / Shift-Tab: next or previous layout.
    private func cycle(_ step: Int) {
        guard model.layouts.count > 1, let sel = selected,
              let i = model.layouts.firstIndex(where: { $0.id == sel.id }) else { return }
        let n = model.layouts.count
        pick(model.layouts[((i + step) % n + n) % n].id)
    }

    /// Switch layouts. Whatever you changed on the one you leave (window
    /// order, sizes) is dropped, so coming back starts fresh.
    private func pick(_ id: String) {
        guard let sel = selected, id != sel.id else { return }
        sizes[sel.id] = nil
        order = nil
        applied = false
        pickID = id
    }

    private func applySelected() {
        guard model.accessibilityGranted, let sel = selected else { return }
        applied = apply(sized(sel), ids(order ?? model.initialOrder(for: sel)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.accessibilityGranted {
                needsAccess
            } else if let sel = selected {
                suggestion(sel)
            } else {
                empty
            }
            Rectangle().fill(Grove.paperDivider).frame(height: 1).padding(.top, 14).padding(.bottom, 8)
            HStack(spacing: 4) {
                if let updateVersion {
                    Button("Update to \(updateVersion)", action: installUpdate)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Grove.accentDeep)
                        .help("Installs the new version and reopens Collide")
                }
                Spacer()
                IconButton(symbol: "square.grid.2x2", help: "All layouts", action: openLayouts)
                IconButton(symbol: "gearshape", help: "Settings (⌘,)", action: openSettings)
                IconButton(symbol: "power", help: "Quit Collide (⌘Q)", action: quit)
            }
        }
        .padding(16)
        .frame(width: 380)
        .foregroundStyle(Grove.paperInk)
        .background(
            Grainy(color: Grove.paper)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: Color(hex: 0x3C321E, opacity: 0.25), radius: 25, y: 20)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(hex: 0x3C321E, opacity: 0.1)))
        )
        .padding(EdgeInsets(top: 4, leading: 30, bottom: 50, trailing: 30)) // room for the shadow
        .onReceive(keys.cycle) { cycle($0) }
        .onReceive(keys.apply) { applySelected() }
    }

    private func ids(_ order: [Int]) -> [WindowID] {
        order.compactMap { model.windows.indices.contains($0) ? model.windows[$0].id : nil }
    }

    private var countLine: String {
        "\(model.windowCount) window\(model.windowCount == 1 ? "" : "s") on \(model.screenName)"
    }

    @ViewBuilder private func suggestion(_ sel: LayoutPreset) -> some View {
        Text(countLine).font(.system(size: 12)).foregroundStyle(Grove.paperMuted)
        Text(model.currentLayoutID == sel.id ? "Arranged as \(sel.name)" : model.isSuggestion ? "Try \(sel.name)" : sel.name)
            .font(Grove.heading(20))
            .padding(.top, 2).padding(.bottom, 12)
        ArrangeBoard(layout: sized(sel), windows: model.windows,
                     order: Binding(get: { order ?? model.initialOrder(for: sel) },
                                    set: { newOrder in
                                        order = newOrder
                                        // Once applied, swaps move the real windows right away.
                                        if applied { applied = apply(sized(sel), ids(newOrder)) }
                                    }),
                     resized: { cells in
                         // Resizing in the preview resizes the real windows.
                         sizes[sel.id] = cells
                         var l = sel
                         l.cells = cells
                         applied = apply(l, ids(order ?? model.initialOrder(for: sel)))
                     })
            .id(sel.id)
            .animation(.easeOut(duration: 0.18), value: sel.id)
        Button(action: applySelected) {
            // "Applied" only once the windows really moved into this layout.
            Text(applied ? "Applied" : "Apply")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 12).fill(Grove.accentDeep))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .padding(.top, 12)

        if model.layouts.count > 1 {
            let n = min(model.windowCount, sel.windowCount)
            HStack {
                Text("ALSO FITS \(n) WINDOW\(n == 1 ? "" : "S")")
                    .font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(Grove.paperMuted)
                Spacer()
                HStack(spacing: 4) {
                    KeyCap(text: "⇥")
                    Text("next layout").font(.system(size: 11)).foregroundStyle(Grove.paperMuted)
                }
            }
            .padding(.top, 16).padding(.bottom, 6).padding(.horizontal, 2)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.layouts) { l in
                            AltTile(layout: l, isOn: l.id == sel.id) { pick(l.id) }
                                .id(l.id)
                        }
                    }
                    // Room for the selection ring, so the scroll view never clips it.
                    .padding(4)
                }
                .padding(.horizontal, -4)
                .onChange(of: sel.id) { id in
                    withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        Text(countLine).font(.system(size: 12)).foregroundStyle(Grove.paperMuted)
        Text("Nothing to arrange yet").font(Grove.heading(20)).padding(.top, 2).padding(.bottom, 6)
        Text("Open a window on this display and Collide will suggest a layout.")
            .font(.system(size: 13)).foregroundStyle(Grove.paperMuted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var needsAccess: some View {
        Text("Collide needs Accessibility access").font(Grove.heading(20)).padding(.bottom, 6)
        Text("Turn Collide on in System Settings › Privacy & Security › Accessibility. It starts working right away.")
            .font(.system(size: 13)).foregroundStyle(Grove.paperMuted).fixedSize(horizontal: false, vertical: true)
        Button(action: grantAccess) {
            Text("Grant Accessibility Access").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 12).fill(Grove.accentDeep))
        }
        .buttonStyle(.plain).padding(.top, 12)
    }
}

/// The big preview with real windows in its slots. Drag a window onto another
/// slot to swap them, or click one window and then another. Windows that
/// don't fit the layout sit in a row below and can be swapped in the same way.
struct ArrangeBoard: View {
    var layout: LayoutPreset
    var windows: [PopupWindow]
    @Binding var order: [Int]
    /// Called with the new slot sizes when you let go of a gap you dragged.
    var resized: ([UnitRect]) -> Void = { _ in }

    @State private var selected: Int?      // position in `order`
    @State private var dragging: Int?      // slot index
    @State private var dragOffset: CGSize = .zero
    /// Cells while a gap is being dragged (nil otherwise), and the drag itself.
    @State private var liveCells: [UnitRect]?
    @State private var resize: (edge: LayoutEdge, start: [UnitRect])?
    @State private var resizePosition: Double = 0

    private var cells: [UnitRect] { liveCells ?? layout.cells }
    private var inner: CGRect { CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8) }

    private let size = CGSize(width: 348, height: 210)
    private var slotCount: Int { min(layout.windowCount, order.count) }

    private var slotFrames: [CGRect] {
        LayoutMath.frames(for: cells, in: Rect(x: 0, y: 0, width: size.width, height: size.height), gap: 8, edge: 8)
            .map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    }

    private func slot(at p: CGPoint) -> Int? {
        slotFrames.prefix(slotCount).firstIndex { $0.contains(p) }
    }

    private func tap(_ position: Int) {
        if let s = selected {
            selected = nil
            if s != position { withAnimation(.easeOut(duration: 0.18)) { order = SlotMatching.swapped(order, s, position) } }
        } else {
            selected = position
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            board
            let extras = Array(order.indices.dropFirst(slotCount))
            if !extras.isEmpty {
                HStack(spacing: 6) {
                    Text("Not placed").font(.system(size: 11, weight: .semibold)).foregroundStyle(Grove.paperMuted)
                    ForEach(extras, id: \.self) { pos in
                        Button { tap(pos) } label: {
                            Text(windows[order[pos]].app).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                .foregroundStyle(Grove.inkSoft)
                                .padding(.horizontal, 8).frame(height: 24)
                                .background(Capsule().fill(Color.white))
                                .overlay(Capsule().stroke(selected == pos ? Grove.accentDeep : Grove.paperDivider,
                                                          lineWidth: selected == pos ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .help(windows[order[pos]].title)
                    }
                }
            }
        }
    }

    private var board: some View {
        let frames = slotFrames
        let target = dragging.flatMap { d -> Int? in
            let c = CGPoint(x: frames[d].midX + dragOffset.width, y: frames[d].midY + dragOffset.height)
            return slot(at: c).flatMap { $0 == d ? nil : $0 }
        }
        return ZStack(alignment: .topLeading) {
            ForEach(0..<slotCount, id: \.self) { i in
                let f = frames[i]
                let w = windows[order[i]]
                let isDragged = dragging == i
                WindowTile(app: w.app, title: w.title, isMain: i == 0,
                           highlight: target == i || selected == i, lifted: isDragged)
                    .frame(width: f.width, height: f.height)
                    .offset(x: f.minX + (isDragged ? dragOffset.width : 0), y: f.minY + (isDragged ? dragOffset.height : 0))
                    .zIndex(isDragged ? 1 : 0)
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { v in dragging = i; dragOffset = v.translation; selected = nil }
                            .onEnded { v in
                                let c = CGPoint(x: f.midX + v.translation.width, y: f.midY + v.translation.height)
                                let to = slot(at: c)
                                withAnimation(.easeOut(duration: 0.18)) {
                                    if let to, to != i { order = SlotMatching.swapped(order, i, to) }
                                    dragging = nil; dragOffset = .zero
                                }
                            }
                    )
                    .simultaneousGesture(TapGesture().onEnded { tap(i) })
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(w.app), \(w.title), slot \(i + 1)")
                    .accessibilityAddTraits(.isButton)
            }
            // Gaps between slots: drag to resize the windows on both sides.
            let edges = LayoutEditing.edges(resize?.start ?? cells)
            ForEach(Array(edges.enumerated()), id: \.offset) { _, e in
                let isDragged = resize?.edge == e
                GapHandle(edge: e, position: isDragged ? resizePosition : e.position, inner: inner, active: isDragged)
                    .zIndex(2)
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { v in
                                if resize == nil { resize = (e, cells) }
                                guard let r = resize else { return }
                                let delta = r.edge.axis == .vertical ? v.translation.width / inner.width
                                                                     : v.translation.height / inner.height
                                let moved = LayoutEditing.move(r.start, edge: r.edge, to: r.edge.position + delta)
                                liveCells = moved
                                resizePosition = LayoutEditing.position(of: r.edge, before: r.start, after: moved)
                            }
                            .onEnded { _ in
                                let done = liveCells
                                resize = nil
                                if let done, done != layout.cells { resized(done) }
                                liveCells = nil
                            }
                    )
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Grove.paperPreview))
    }
}

struct WindowTile: View {
    var app: String
    var title: String
    var isMain: Bool
    var highlight: Bool
    var lifted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(app).font(.system(size: 11, weight: .semibold)).foregroundStyle(Grove.inkSoft)
            if !title.isEmpty && title != app {
                Text(title).font(.system(size: 10)).foregroundStyle(Grove.paperMuted)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 7).fill(isMain ? Grove.popupMainCell : Color.white))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Grove.accentDeep, lineWidth: highlight ? 2 : 0))
        .shadow(color: Color(hex: 0x283228, opacity: lifted ? 0.3 : 0.16), radius: lifted ? 8 : 1.5, y: lifted ? 4 : 1)
        .scaleEffect(lifted ? 1.03 : 1)
        .contentShape(Rectangle())
    }
}

struct AltTile: View {
    var layout: LayoutPreset
    var isOn: Bool
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                LayoutPreview(cells: layout.cells, gap: 3, mainColor: isOn ? Grove.mainCellOn : Grove.mainCellOff, cellRadius: 3)
                    .frame(width: 92, height: 58)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Grove.paperTile))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(isOn ? Grove.accentDeep : hover ? Grove.mainCellOff : .clear, lineWidth: isOn ? 2 : 1))
                Text(layout.name).font(.system(size: 11, weight: isOn ? .semibold : .medium))
                    .foregroundStyle(isOn ? Grove.accentDeep : Grove.paperMuted)
                    .lineLimit(1)
            }
            .frame(width: 92)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(layout.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A small icon in the popup's bottom row.
struct IconButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(hover ? Grove.paperInk : Grove.paperMuted)
                .frame(width: 32, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(hover ? Grove.paperHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Panel

/// Borderless panel that can take key focus without activating Collide, so
/// the app you were using stays focused (and keeps its "main" slot).
final class PopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

/// An invisible grab area over a gap in the popup preview: the cursor changes
/// on hover, and a thin line shows only while you drag.
struct GapHandle: View {
    var edge: LayoutEdge
    var position: Double
    var inner: CGRect
    var active: Bool
    @State private var hover = false

    var body: some View {
        let thick: CGFloat = 10
        let vertical = edge.axis == .vertical
        let pos = vertical ? inner.minX + position * inner.width : inner.minY + position * inner.height
        let s = vertical ? inner.minY + edge.spanStart * inner.height : inner.minX + edge.spanStart * inner.width
        let e = vertical ? inner.minY + edge.spanEnd * inner.height : inner.minX + edge.spanEnd * inner.width
        let len = max(0, e - s)
        ZStack {
            Color.clear
            Capsule().fill(Grove.accentDeep.opacity(active ? 0.55 : 0))
                .frame(width: vertical ? 2 : len * 0.5, height: vertical ? len * 0.5 : 2)
        }
        .frame(width: vertical ? thick : len, height: vertical ? len : thick)
        .contentShape(Rectangle())
        .offset(x: vertical ? pos - thick / 2 : s, y: vertical ? s : pos - thick / 2)
        .onHover { inside in
            hover = inside
            if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
        }
        .accessibilityLabel(vertical ? "Resize side by side windows" : "Resize stacked windows")
    }
}
