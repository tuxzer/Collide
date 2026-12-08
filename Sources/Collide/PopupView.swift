import AppKit
import SwiftUI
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

    /// Default slot order for a layout: what's on screen now, else focus order.
    func initialOrder(for layout: LayoutPreset) -> [Int] {
        slotOrders[layout.id] ?? Array(windows.indices)
    }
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
    /// Layout plus window ids in slot order.
    var apply: (LayoutPreset, [WindowID]) -> Void
    var openLayouts: () -> Void
    var openSettings: () -> Void
    var grantAccess: () -> Void
    var quit: () -> Void

    @State private var pickID: String?
    @State private var applied = false
    /// Window indices in slot order (then the ones not placed). nil = the
    /// layout's initial order; set once you move something.
    @State private var order: [Int]?

    private var selected: LayoutPreset? {
        model.layouts.first { $0.id == pickID } ?? model.layouts.first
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
            Rectangle().fill(Grove.paperDivider).frame(height: 1).padding(.top, 12).padding(.bottom, 6)
            MenuRow(title: "All layouts…", shortcut: "⌃⌥ Space", action: openLayouts)
            MenuRow(title: "Settings…", shortcut: "⌘ ,", action: openSettings)
            MenuRow(title: "Quit Collide", shortcut: "⌘ Q", action: quit)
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
        ArrangeBoard(layout: sel, windows: model.windows,
                     order: Binding(get: { order ?? model.initialOrder(for: sel) },
                                    set: { newOrder in
                                        order = newOrder
                                        // Once applied, swaps move the real windows right away.
                                        if applied { apply(sel, ids(newOrder)) }
                                    }))
            .animation(.easeOut(duration: 0.18), value: sel.id)
        Button {
            apply(sel, ids(order ?? model.initialOrder(for: sel)))
            applied = true
        } label: {
            HStack(spacing: 10) {
                Text(applied ? "Applied. Swaps now move windows live" : model.currentLayoutID == sel.id && order != nil ? "Rearrange windows" : "Apply \(sel.name)")
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 3) { KeyCap(text: "⌃", dark: true); KeyCap(text: "⌥", dark: true); KeyCap(text: "↩", dark: true) }
            }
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
            Text("ALSO FITS \(n) WINDOW\(n == 1 ? "" : "S")")
                .font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(Grove.paperMuted)
                .padding(.top, 16).padding(.bottom, 6).padding(.horizontal, 2)
            HStack(spacing: 6) {
                ForEach(model.layouts.prefix(3)) { l in
                    AltTile(layout: l, isOn: l.id == sel.id) {
                        // Keep a rearranged order when switching layouts, unless it was just the default.
                        pickID = l.id; applied = false
                    }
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

    @State private var selected: Int?      // position in `order`
    @State private var dragging: Int?      // slot index
    @State private var dragOffset: CGSize = .zero

    private let size = CGSize(width: 348, height: 210)
    private var slotCount: Int { min(layout.windowCount, order.count) }

    private var slotFrames: [CGRect] {
        LayoutMath.frames(for: layout.cells, in: Rect(x: 0, y: 0, width: size.width, height: size.height), gap: 8, edge: 8)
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
            if order.count > 1 {
                Text(selected == nil ? "Drag a window onto another to swap them, or click two windows."
                                     : "Now click where it should go.")
                    .font(.system(size: 11)).foregroundStyle(Grove.paperMuted)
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
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                LayoutPreview(cells: layout.cells, gap: 3, mainColor: isOn ? Grove.mainCellOn : Grove.mainCellOff, cellRadius: 3)
                    .frame(width: 94, height: 58)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Grove.paperTile))
                Text(layout.name).font(.system(size: 11, weight: .medium)).foregroundStyle(Color(hex: 0x33403A))
                    .lineLimit(1)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 10).fill(isOn ? Color.white : .clear))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(isOn ? Grove.accentDeep : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(layout.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct MenuRow: View {
    var title: String
    var shortcut: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(hex: 0x26322B))
                Spacer()
                Text(shortcut).font(.system(size: 13)).foregroundStyle(Grove.paperMuted)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Grove.paperHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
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
