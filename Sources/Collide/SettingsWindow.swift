import AppKit
import SwiftUI
import CollideCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, layouts, permissions, windows, shortcuts
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .layouts: "Layouts"
        case .permissions: "Permissions"
        case .windows: "Windows & exclusions"
        case .shortcuts: "Shortcuts"
        }
    }
}

/// Shared state between the settings window and the rest of the app.
@MainActor
final class SettingsUIState: ObservableObject {
    @Published var tab: SettingsTab = .general
}

/// What the settings views need from the running app.
@MainActor
struct AppActions {
    var applyLayout: (LayoutPreset) -> Void
    var captureCurrentLayout: () -> [UnitRect]?
    var runningApps: () -> [(bundleID: String, name: String)]
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let store: SettingsStore
    private let updater: Updater
    private let ui = SettingsUIState()
    private let actions: AppActions

    var isVisible: Bool { window?.isVisible == true }

    init(store: SettingsStore, updater: Updater, actions: AppActions) {
        self.store = store
        self.updater = updater
        self.actions = actions
    }

    func show(tab: SettingsTab? = nil) {
        if let tab { ui.tab = tab }
        if window == nil {
            let root = SettingsView(actions: actions)
                .environmentObject(store)
                .environmentObject(ui)
                .environmentObject(updater)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 692),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Collide Settings"
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.backgroundColor = NSColor(Grove.sidebar)
            w.contentView = NSHostingView(rootView: root)
            w.setContentSize(NSSize(width: 1040, height: 692))
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Root

struct SettingsView: View {
    var actions: AppActions
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var ui: SettingsUIState

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 236)
            ZStack {
                Grove.card
                ScrollView {
                    Group {
                        switch ui.tab {
                        case .general: GeneralTab()
                        case .layouts: LayoutsTab(actions: actions)
                        case .permissions: PermissionsTab()
                        case .windows: WindowsTab(actions: actions)
                        case .shortcuts: ShortcutsTab()
                        }
                    }
                    .padding(.horizontal, 32).padding(.vertical, 28)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollIndicators(.automatic)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 8))
        }
        .background(Grainy(color: Grove.sidebar))
        .foregroundStyle(Grove.ink)
        .frame(minWidth: 1040, minHeight: 692)
        .ignoresSafeArea()
    }
}

struct Sidebar: View {
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var ui: SettingsUIState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Room for the traffic lights.
            Spacer().frame(height: 40)
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 38, height: 38)
                    .accessibilityLabel("Collide logo")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Collide").font(Grove.heading(18))
                    Text("Smart tiling, floating windows").font(.system(size: 12)).foregroundStyle(Grove.mutedSide)
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 18)

            ForEach(SettingsTab.allCases) { tab in
                NavButton(tab: tab, isOn: ui.tab == tab) { ui.tab = tab }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Collisions").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    GroveToggle(isOn: $store.settings.collisionsEnabled, label: "Collisions on or off")
                }
                Text(store.settings.collisionsEnabled
                     ? "Windows make room for each other. Hold \(store.settings.dragModifier.symbol) and drop on a window to swap."
                     : "Paused. Windows float and may overlap.")
                    .font(.system(size: 12)).foregroundStyle(Grove.mutedSide)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.55)))
        }
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 16, trailing: 12))
    }
}

struct NavButton: View {
    var tab: SettingsTab
    var isOn: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                NavIcon(tab: tab).frame(width: 18, height: 18)
                Text(tab.title).font(.system(size: 14, weight: .medium))
                    .lineLimit(1).fixedSize()
                Spacer(minLength: 0)
            }
            .foregroundStyle(isOn ? Grove.ink : Grove.inkSoft)
            .padding(.horizontal, 12).frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isOn ? Color(hex: 0xFBFCFA) : (hover ? Color.white.opacity(0.35) : .clear))
                    .shadow(color: Grove.ink.opacity(isOn ? 0.12 : 0), radius: 1, y: 1)
                    .shadow(color: Grove.ink.opacity(isOn ? 0.08 : 0), radius: 6, y: 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Line icons from the mockup, drawn as paths.
struct NavIcon: View {
    var tab: SettingsTab
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 24
            func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ rad: Double = 2) -> Path {
                Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: rad * s)
            }
            var p = Path()
            switch tab {
            case .general:
                p.move(to: CGPoint(x: 4 * s, y: 7 * s)); p.addLine(to: CGPoint(x: 14 * s, y: 7 * s))
                p.move(to: CGPoint(x: 18 * s, y: 7 * s)); p.addLine(to: CGPoint(x: 20 * s, y: 7 * s))
                p.move(to: CGPoint(x: 4 * s, y: 17 * s)); p.addLine(to: CGPoint(x: 8 * s, y: 17 * s))
                p.move(to: CGPoint(x: 12 * s, y: 17 * s)); p.addLine(to: CGPoint(x: 20 * s, y: 17 * s))
                p.addEllipse(in: CGRect(x: 14 * s, y: 5 * s, width: 4 * s, height: 4 * s))
                p.addEllipse(in: CGRect(x: 8 * s, y: 15 * s, width: 4 * s, height: 4 * s))
            case .layouts:
                p.addPath(r(3, 4, 8, 16)); p.addPath(r(13, 4, 8, 7)); p.addPath(r(13, 13, 8, 7))
            case .permissions:
                p.move(to: CGPoint(x: 12 * s, y: 3 * s))
                p.addLine(to: CGPoint(x: 19 * s, y: 6 * s)); p.addLine(to: CGPoint(x: 19 * s, y: 11 * s))
                p.addQuadCurve(to: CGPoint(x: 12 * s, y: 21 * s), control: CGPoint(x: 19 * s, y: 18 * s))
                p.addQuadCurve(to: CGPoint(x: 5 * s, y: 11 * s), control: CGPoint(x: 5 * s, y: 18 * s))
                p.addLine(to: CGPoint(x: 5 * s, y: 6 * s)); p.closeSubpath()
                p.move(to: CGPoint(x: 9 * s, y: 12 * s)); p.addLine(to: CGPoint(x: 11 * s, y: 14 * s))
                p.addLine(to: CGPoint(x: 15 * s, y: 10 * s))
            case .windows:
                p.addPath(r(3, 7, 14, 12))
                p.move(to: CGPoint(x: 7 * s, y: 7 * s)); p.addLine(to: CGPoint(x: 7 * s, y: 5 * s))
                p.addLine(to: CGPoint(x: 21 * s, y: 5 * s)); p.addLine(to: CGPoint(x: 21 * s, y: 17 * s))
                p.addLine(to: CGPoint(x: 17 * s, y: 17 * s))
            case .shortcuts:
                p.addPath(r(2, 6, 20, 12))
                for x in [6.0, 10, 14, 18] {
                    p.move(to: CGPoint(x: x * s, y: 10 * s)); p.addLine(to: CGPoint(x: (x + 1) * s, y: 10 * s))
                }
                p.move(to: CGPoint(x: 7 * s, y: 14 * s)); p.addLine(to: CGPoint(x: 17 * s, y: 14 * s))
            }
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Shared bits

struct TabHeader: View {
    var title: String
    var subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Grove.heading(26))
            Text(subtitle).font(.system(size: 14)).foregroundStyle(Grove.muted)
        }
    }
}

struct SliderRow: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 1
    var valueText: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer()
                ValuePill(text: valueText)
            }
            // No `step:` on purpose: on macOS it draws a tick mark per step.
            Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: range).tint(Grove.accent).controlSize(.regular)
                .accessibilityLabel(title)
        }
    }
}

struct ToggleRow: View {
    var title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var showDivider = true
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: subtitle == nil ? .regular : .semibold))
                    if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(Grove.muted) }
                }
                Spacer()
                GroveToggle(isOn: $isOn, label: title)
            }
            .frame(minHeight: 48)
            if showDivider { Rectangle().fill(Grove.divider).frame(height: 1) }
        }
    }
}

// MARK: - General

struct GeneralTab: View {
    @EnvironmentObject var store: SettingsStore

    private var neighbourDetail: String {
        switch store.settings.neighbourMode {
        case .shrink: "They get smaller to make room, and only move once they can't shrink any more."
        case .push: "They keep their size and slide out of the way, as long as there's space."
        case .stop: "They never change. The window you drop goes to the nearest free spot."
        }
    }

    var body: some View {
        let s = $store.settings
        VStack(alignment: .leading, spacing: 20) {
            TabHeader(title: "General", subtitle: "How windows meet, move and make room for each other.")
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 16) {
                    GroveCard {
                        VStack(alignment: .leading, spacing: 18) {
                            SliderRow(title: "Window gap", value: s.gap, range: 0...40,
                                      valueText: "\(Int(store.settings.gap)) px")
                            SliderRow(title: "Screen edge padding", value: s.edgePadding, range: 0...40,
                                      valueText: "\(Int(store.settings.edgePadding)) px")
                            VStack(alignment: .leading, spacing: 4) {
                                SliderRow(title: "Layout snapping", value: s.snapStrength, range: 0...100,
                                          valueText: store.settings.snapLabel)
                                HStack {
                                    Text("Loose, mostly free"); Spacer(); Text("Firm, near tiling")
                                }
                                .font(.system(size: 12)).foregroundStyle(Grove.muted)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text("When you drag a window into others, they").font(.system(size: 14, weight: .semibold))
                                GroveSegmented(selection: s.neighbourMode, options: [
                                    (.shrink, "Shrink"), (.push, "Move aside"), (.stop, "Stay put"),
                                ])
                                Text(neighbourDetail).font(.system(size: 13)).foregroundStyle(Grove.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    UpdateCard()
                }
                .frame(maxWidth: .infinity)
                .layoutPriority(1.15)

                VStack(spacing: 16) {
                    GroveCard(padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("LIVE PREVIEW").font(.system(size: 12, weight: .semibold)).kerning(0.6)
                                .foregroundStyle(Grove.muted)
                            LayoutPreview(cells: store.selectedLayout.cells,
                                          gap: max(2, store.settings.gap * 0.6), mainColor: Grove.mainCell)
                                .frame(width: 300, height: 188)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Grove.previewBG))
                                .frame(maxWidth: .infinity)
                                .animation(.easeOut(duration: 0.15), value: store.settings.gap)
                        }
                    }
                    GroveCard(padding: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)) {
                        VStack(spacing: 0) {
                            ToggleRow(title: "Make room for new windows", isOn: s.makeRoomForNewWindows)
                            ToggleRow(title: "Launch at login", isOn: s.launchAtLogin)
                            ToggleRow(title: "Suggest layouts in the menu bar", isOn: s.suggestLayouts)
                            ToggleRow(title: "Smooth animations", isOn: s.smoothAnimations, showDivider: false)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct UpdateCard: View {
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var updater: Updater

    private var detail: String {
        switch updater.status {
        case .checking: "Checking for updates…"
        case .installing: "Installing, Collide will reopen in a moment…"
        case .failed(let message): message
        case .upToDate: "You have the latest version."
        case .idle: updater.available.map { "Version \($0.version) is available." } ?? "Updates come from GitHub."
        }
    }

    var body: some View {
        GroveCard(padding: EdgeInsets(top: 6, leading: 18, bottom: 12, trailing: 18)) {
            VStack(spacing: 10) {
                ToggleRow(title: "Update automatically", isOn: $store.settings.updateAutomatically)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Collide \(updater.currentVersion)").font(.system(size: 14, weight: .semibold))
                        Text(detail).font(.system(size: 13)).foregroundStyle(Grove.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    SmallButton(title: updater.available == nil ? "Check now" : "Update") {
                        Task {
                            if updater.available == nil { await updater.check() } else { await updater.install() }
                        }
                    }
                    .disabled(updater.status == .checking || updater.status == .installing)
                }
            }
        }
    }
}

// MARK: - Layouts

struct LayoutsTab: View {
    var actions: AppActions
    @EnvironmentObject var store: SettingsStore
    @State private var captureFailed = false
    @State private var editing: LayoutDraft?
    @State private var renaming: LayoutPreset?
    @State private var newName = ""

    private func edit(_ l: LayoutPreset) {
        editing = l.isCustom ? LayoutDraft(preset: l, isNew: false)
                             : store.newDraft(cells: l.cells, name: "\(l.name) copy")
    }

    private func startRename(_ l: LayoutPreset) {
        newName = l.name
        renaming = l
    }

    var body: some View {
        let layouts = store.settings.allLayouts
        let sel = store.selectedLayout
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                TabHeader(title: "Layouts", subtitle: "Shapes windows gently settle into. Drag freely, Collide nudges.")
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        if let cells = actions.captureCurrentLayout(), !cells.isEmpty { editing = store.newDraft(cells: cells) }
                        else { captureFailed = true }
                    } label: {
                        Text("From current windows").font(.system(size: 13, weight: .semibold)).foregroundStyle(Grove.ink)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 10).fill(.white))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: 0xD0DBD3)))
                    }
                    .buttonStyle(.plain)
                    .help("Opens the editor with how windows are arranged on this display right now.")
                    Button { editing = store.newDraft() } label: {
                        Text("New layout").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Grove.accentDeep))
                    }
                    .buttonStyle(.plain)
                }
                .alert("No windows to capture", isPresented: $captureFailed) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Arrange some windows on your display first, then try again.")
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(Array(layouts.enumerated()), id: \.element.id) { i, l in
                    LayoutCard(layout: l, index: i, isOn: l.id == sel.id, gap: max(2, store.settings.gap * 0.35)) {
                        store.settings.selectedLayoutID = l.id
                    }
                    .contextMenu {
                        Button("Apply Now") { actions.applyLayout(l) }
                        if l.isCustom {
                            Button("Edit…") { edit(l) }
                            Button("Rename…") { startRename(l) }
                            Button("Duplicate") { editing = store.newDraft(cells: l.cells, name: "\(l.name) copy") }
                            Divider()
                            Button("Delete Layout", role: .destructive) { store.deleteCustomLayout(id: l.id) }
                        } else {
                            Button("Duplicate and Edit…") { edit(l) }
                        }
                    }
                }
            }

            GroveCard(padding: EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18)) {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(sel.name) selected").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text("Suggested when \(sel.windowCount) window\(sel.windowCount == 1 ? " is" : "s share") on a display.")
                            .font(.system(size: 13)).foregroundStyle(Grove.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Text("Offer in menu bar suggestions").font(.system(size: 14)).fixedSize()
                        Spacer(minLength: 8)
                        GroveToggle(isOn: Binding(
                            get: { !store.settings.hiddenFromSuggestions.contains(sel.id) },
                            set: { on in
                                if on { store.settings.hiddenFromSuggestions.remove(sel.id) }
                                else { store.settings.hiddenFromSuggestions.insert(sel.id) }
                            }), label: "Offer in suggestions")
                        SmallButton(title: sel.isCustom ? "Edit" : "Duplicate") { edit(sel) }
                            .padding(.leading, 8)
                        SmallButton(title: "Apply now") { actions.applyLayout(sel) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Text("Right-click a layout to apply, edit, rename or duplicate it. Built-in layouts can be duplicated and changed.")
                .font(.system(size: 12)).foregroundStyle(Grove.muted)
        }
        .sheet(item: $editing) { d in
            LayoutEditorView(
                draft: d,
                templates: layouts,
                captureCurrent: actions.captureCurrentLayout,
                save: { p in store.saveCustomLayout(p); editing = nil },
                delete: d.isNew ? nil : { store.deleteCustomLayout(id: d.preset.id); editing = nil },
                cancel: { editing = nil })
        }
        .alert("Rename layout", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let r = renaming { store.renameCustomLayout(id: r.id, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}

struct SmallButton: View {
    var title: String
    var action: () -> Void
    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain).fixedSize()
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Grove.ink)
            .padding(.horizontal, 12).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 9).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(hex: 0xD0DBD3)))
    }
}

struct LayoutCard: View {
    var layout: LayoutPreset
    var index: Int
    var isOn: Bool
    var gap: Double
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                LayoutPreview(cells: layout.cells, gap: gap, mainColor: isOn ? Grove.mainCellOn : Grove.mainCellOff)
                    .frame(height: 92)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Grove.tileBG))
                HStack {
                    Text(layout.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                    if index < 9 { KeyCap(text: "\(index + 1)") }
                }
                .padding(.top, 8)
                Text(layout.kindLabel).font(.system(size: 12)).foregroundStyle(Grove.muted).padding(.top, 2)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(isOn ? Grove.accent : Grove.border, lineWidth: 1.5))
            .background(RoundedRectangle(cornerRadius: 14).stroke(isOn ? Grove.selRing : .clear, lineWidth: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(layout.name), \(layout.kindLabel)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Permissions

struct PermissionsTab: View {
    @State private var ax = AccessibilityPermission.isGranted
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TabHeader(title: "Permissions", subtitle: "Collide needs one macOS permission to move windows for you.")
            VStack(spacing: 12) {
                PermissionCard(title: "Accessibility",
                               detail: "Required. Lets Collide read, move and resize windows.",
                               granted: ax, buttonTitle: "Open System Settings") {
                    AccessibilityPermission.request(); PrivacyPane.accessibility.open()
                }
            }
            .frame(maxWidth: 640)
            Text("Collide never records your screen or keystrokes. Accessibility is only used to see where windows are and to move them.")
                .font(.system(size: 13)).foregroundStyle(Grove.muted).frame(maxWidth: 640, alignment: .leading)
        }
        .onReceive(poll) { _ in
            ax = AccessibilityPermission.isGranted
        }
    }
}

struct PermissionCard: View {
    var title: String
    var detail: String
    var granted: Bool
    var buttonTitle: String
    var action: () -> Void

    var body: some View {
        GroveCard(padding: EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18)) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(granted ? Color(hex: 0xDCEFE0) : Color(hex: 0xFBEBD3))
                    Image(systemName: granted ? "checkmark" : "exclamationmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(granted ? Grove.accentDeep : Color(hex: 0x8A5A12))
                }
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(detail).font(.system(size: 13)).foregroundStyle(Grove.muted)
                }
                Spacer()
                if granted {
                    Text("Granted").font(.system(size: 12, weight: .semibold)).foregroundStyle(Grove.accentDeep)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color(hex: 0xDCEFE0)))
                } else {
                    Button(action: action) {
                        Text(buttonTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(Grove.ink)
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 9).fill(.white))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(hex: 0xD0DBD3)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Windows & exclusions

struct WindowsTab: View {
    var actions: AppActions
    @EnvironmentObject var store: SettingsStore
    @State private var running: [(bundleID: String, name: String)] = []

    private var rows: [AppRuleEntry] {
        var list = store.settings.appRules
        for app in running where !list.contains(where: { $0.bundleID == app.bundleID }) {
            list.append(AppRuleEntry(bundleID: app.bundleID, name: app.name, rule: .collide))
        }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TabHeader(title: "Windows & exclusions",
                      subtitle: "Decide which windows collide, which float above, and which Collide leaves alone.")
                .padding(.bottom, 2)
            HStack(alignment: .top, spacing: 16) {
                GroveCard(padding: EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18)) {
                    ToggleRow(title: "Let popups and dialogs float", subtitle: "Settings panes, sheets, pickers",
                              isOn: $store.settings.floatPopups, showDivider: false)
                }
                GroveCard(padding: EdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)) {
                    SliderRow(title: "Float windows smaller than", value: $store.settings.floatBelowSize,
                              range: 200...900, step: 20, valueText: "\(Int(store.settings.floatBelowSize)) px")
                }
            }
            VStack(spacing: 0) {
                HStack {
                    Text("APP").frame(maxWidth: .infinity, alignment: .leading)
                    Text("RULE").frame(width: 290, alignment: .leading)
                }
                .font(.system(size: 12, weight: .semibold)).kerning(0.5).foregroundStyle(Grove.muted)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Color(hex: 0xF2F6F2))
                ForEach(rows) { entry in
                    VStack(spacing: 0) {
                        Rectangle().fill(Grove.divider).frame(height: 1)
                        HStack(spacing: 12) {
                            AppIcon(bundleID: entry.bundleID).frame(width: 28, height: 28)
                            Text(entry.name).font(.system(size: 14, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            GroveSegmented(selection: Binding(
                                get: { store.settings.rule(for: entry.bundleID) ?? .collide },
                                set: { store.settings.setRule($0, bundleID: entry.bundleID, name: entry.name) }),
                                options: [(AppRule.collide, "Collide"), (.float, "Float"), (.ignore, "Ignore")])
                                .frame(width: 290, alignment: .leading)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 8)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(.white))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Grove.border))
        }
        .onAppear { running = actions.runningApps() }
    }
}

struct AppIcon: View {
    var bundleID: String
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            RoundedRectangle(cornerRadius: 8).fill(Grove.pill)
        }
    }
}

// MARK: - Shortcuts

struct ShortcutsTab: View {
    @EnvironmentObject var store: SettingsStore

    var body: some View {
        let m = store.settings.dragModifier.symbol
        let rows: [(String, [String])] = [
            ("Open Collide menu", ["⌃", "⌥", "Space"]),
            ("Apply suggested layout", ["⌃", "⌥", "Return"]),
            ("Apply layout 1 to 9", ["⌃", "⌥", "1–9"]),
            ("Undo the last move or layout", ["⌃", "⌥", "Z"]),
            ("Zoom the current window, or put it back", ["⌃", "⌥", "F"]),
            ("Toggle collisions", ["⌃", "⌥", "C"]),
            ("Swap two windows", [m, "drag"]),
        ]
        VStack(alignment: .leading, spacing: 18) {
            TabHeader(title: "Shortcuts", subtitle: "Drag modifiers and global keys. Keyboard shortcuts work from any app.")
            GroveCard(padding: EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18)) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Drag modifier").font(.system(size: 14, weight: .semibold))
                        Text("Hold while dragging and drop on a window to swap the two.")
                            .font(.system(size: 13)).foregroundStyle(Grove.muted)
                    }
                    Spacer()
                    GroveSegmented(selection: $store.settings.dragModifier, options: DragModifier.allCases.map {
                        ($0, "\($0.symbol) \($0.name)")
                    })
                }
            }
            GroveCard(padding: EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18)) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        HStack {
                            Text(row.0).font(.system(size: 14))
                            Spacer()
                            HStack(spacing: 4) { ForEach(row.1, id: \.self) { KeyCap(text: $0) } }
                        }
                        .frame(minHeight: 46)
                        if i < rows.count - 1 { Rectangle().fill(Grove.divider).frame(height: 1) }
                    }
                }
            }
        }
    }
}
