import AppKit
import SwiftUI
import CollideCore

/// Snapshot of what the popup shows, taken when it opens.
struct PopupModel {
    var windowCount: Int
    var screenName: String
    var appNames: [String]
    /// Best first. Empty when there's nothing to arrange.
    var layouts: [LayoutPreset]
    var isSuggestion: Bool
    var accessibilityGranted: Bool
}

/// The menu bar popup, "suggestion first" variant: a headline suggestion with
/// a big preview, one Apply button, alternatives, then a short menu.
struct PopupView: View {
    var model: PopupModel
    var apply: (LayoutPreset) -> Void
    var openLayouts: () -> Void
    var openSettings: () -> Void
    var grantAccess: () -> Void
    var quit: () -> Void

    @State private var pickID: String?
    @State private var applied = false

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

    private var countLine: String {
        "\(model.windowCount) window\(model.windowCount == 1 ? "" : "s") on \(model.screenName)"
    }

    @ViewBuilder private func suggestion(_ sel: LayoutPreset) -> some View {
        Text(countLine).font(.system(size: 12)).foregroundStyle(Grove.paperMuted)
        Text(model.isSuggestion ? "Try \(sel.name)" : sel.name).font(Grove.heading(20))
            .padding(.top, 2).padding(.bottom, 12)
        LayoutPreview(cells: sel.cells, gap: 8, mainColor: Grove.popupMainCell, cellRadius: 7,
                      labels: Array(model.appNames.prefix(sel.windowCount)))
            .frame(width: 348, height: 210)
            .background(RoundedRectangle(cornerRadius: 12).fill(Grove.paperPreview))
            .animation(.easeOut(duration: 0.18), value: sel.id)
        Button {
            apply(sel)
            applied = true
        } label: {
            HStack(spacing: 10) {
                Text(applied ? "Applied. Drag any window to adjust" : "Apply \(sel.name)")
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
            Text("ALSO FITS \(min(model.windowCount, sel.windowCount)) WINDOWS")
                .font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(Grove.paperMuted)
                .padding(.top, 16).padding(.bottom, 6).padding(.horizontal, 2)
            HStack(spacing: 6) {
                ForEach(model.layouts.prefix(3)) { l in
                    AltTile(layout: l, isOn: l.id == sel.id) { pickID = l.id; applied = false }
                }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        Text(countLine).font(.system(size: 12)).foregroundStyle(Grove.paperMuted)
        Text("Nothing to arrange yet").font(Grove.heading(20)).padding(.top, 2).padding(.bottom, 6)
        Text("Open two or more windows on this display and Collide will suggest a layout.")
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
