import AppKit
import SwiftUI
import CollideCore

/// A layout being created or edited in the editor sheet.
struct LayoutDraft: Identifiable {
    var id: String { preset.id }
    var preset: LayoutPreset
    /// Not saved yet: "Save" adds it rather than replacing.
    var isNew: Bool
}

/// The layout editor: name it, then shape it by splitting slots, removing
/// them, and dragging the lines between them. Start from any existing
/// layout or from the windows on screen.
struct LayoutEditorView: View {
    var draft: LayoutDraft
    var templates: [LayoutPreset]
    var captureCurrent: (() -> [UnitRect]?)?
    var save: (LayoutPreset) -> Void
    var delete: (() -> Void)?
    var cancel: () -> Void

    @State private var name: String
    @State private var cells: [UnitRect]
    @State private var selected: Int? = 0
    @State private var undo: [[UnitRect]] = []
    @State private var captureFailed = false
    // Edge being dragged, with the cells as they were when the drag began.
    @State private var drag: (edge: LayoutEdge, start: [UnitRect])?
    /// Where the dragged edge is now.
    @State private var dragPosition: Double = 0

    private let canvas = CGSize(width: 560, height: 350)
    private let pad: CGFloat = 8
    private let gap: CGFloat = 8

    init(draft: LayoutDraft, templates: [LayoutPreset], captureCurrent: (() -> [UnitRect]?)?,
         save: @escaping (LayoutPreset) -> Void, delete: (() -> Void)?, cancel: @escaping () -> Void) {
        self.draft = draft; self.templates = templates; self.captureCurrent = captureCurrent
        self.save = save; self.delete = delete; self.cancel = cancel
        _name = State(initialValue: draft.preset.name)
        _cells = State(initialValue: draft.preset.cells)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(draft.isNew ? "New layout" : "Edit layout").font(Grove.heading(22))
                Spacer()
                Text("\(cells.count) window\(cells.count == 1 ? "" : "s")")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Grove.muted)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.system(size: 13, weight: .semibold))
                TextField("Layout name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(hex: 0xD0DBD3)))
                    .accessibilityLabel("Layout name")
            }

            templatesRow

            board
            toolbar

            HStack(spacing: 10) {
                if let delete {
                    Button("Delete Layout", role: .destructive, action: delete)
                        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xA3402F))
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Grove.ink)
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(hex: 0xD0DBD3)))
                Button {
                    var p = draft.preset
                    p.name = trimmedName
                    p.cells = cells
                    p.isCustom = true
                    save(p)
                } label: {
                    Text("Save Layout").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 9).fill(trimmedName.isEmpty ? Grove.muted : Grove.accentDeep))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(24)
        .frame(width: canvas.width + 48)
        .background(Grove.card)
        .foregroundStyle(Grove.ink)
        .alert("No windows to capture", isPresented: $captureFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Arrange some windows on your display first, then try again.")
        }
    }

    // MARK: Start from

    private var templatesRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("START FROM").font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(Grove.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let captureCurrent {
                        TemplateChip(title: "On screen", cells: nil) {
                            if let c = captureCurrent(), !c.isEmpty { change(c) } else { captureFailed = true }
                        }
                    }
                    ForEach(templates) { t in
                        TemplateChip(title: t.name, cells: t.cells) { change(t.cells) }
                    }
                }
            }
        }
    }

    // MARK: Board

    private var inner: CGRect { CGRect(origin: .zero, size: canvas).insetBy(dx: pad, dy: pad) }

    private var board: some View {
        let frames = LayoutMath.frames(for: cells, in: Rect(x: 0, y: 0, width: canvas.width, height: canvas.height),
                                       gap: gap, edge: pad)
        // While dragging, list edges from the cells as they were, so the
        // handle being dragged keeps its identity; only its position moves.
        let edges = LayoutEditing.edges(drag?.start ?? cells)
        return ZStack(alignment: .topLeading) {
            // Tap empty space to deselect.
            Color.clear.contentShape(Rectangle()).onTapGesture { selected = nil }
            ForEach(frames.indices, id: \.self) { i in
                let f = frames[i]
                let isOn = selected == i
                Button { selected = i } label: {
                    VStack(spacing: 2) {
                        Text("\(i + 1)").font(.system(size: 20, weight: .bold, design: .rounded))
                        if i == 0 { Text("MAIN").font(.system(size: 10, weight: .semibold)).kerning(0.6) }
                    }
                    .foregroundStyle(Grove.inkSoft.opacity(0.75))
                    .frame(width: f.width, height: f.height)
                    .background(RoundedRectangle(cornerRadius: 8).fill(i == 0 ? Grove.mainCell : Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Grove.accentDeep, lineWidth: isOn ? 2.5 : 0))
                    .shadow(color: Color(hex: 0x1F3A2E, opacity: 0.16), radius: 1.5, y: 1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: f.minX, y: f.minY)
                .accessibilityLabel("Slot \(i + 1)\(i == 0 ? ", main" : "")")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            ForEach(Array(edges.enumerated()), id: \.offset) { _, e in
                let isDragged = drag?.edge == e
                EdgeHandle(edge: e, position: isDragged ? dragPosition : e.position, inner: inner, active: isDragged)
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { v in
                                if drag == nil { drag = (e, cells); undo.append(cells) }
                                guard let d = drag else { return }
                                let delta = d.edge.axis == .vertical ? v.translation.width / inner.width
                                                                     : v.translation.height / inner.height
                                cells = LayoutEditing.move(d.start, edge: d.edge, to: d.edge.position + delta)
                                dragPosition = LayoutEditing.position(of: d.edge, before: d.start, after: cells)
                            }
                            .onEnded { _ in drag = nil }
                    )
            }
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Grove.previewBG))
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            if let i = selected, cells.indices.contains(i) {
                Text("Slot \(i + 1)").font(.system(size: 13, weight: .semibold)).frame(width: 52, alignment: .leading)
                // Split this slot in two.
                ToolButton(title: "Side by side", symbol: "rectangle.split.2x1",
                           enabled: LayoutEditing.split(cells, at: i, axis: .vertical) != cells) {
                    change(LayoutEditing.split(cells, at: i, axis: .vertical))
                }
                ToolButton(title: "Stacked", symbol: "rectangle.split.1x2",
                           enabled: LayoutEditing.split(cells, at: i, axis: .horizontal) != cells) {
                    change(LayoutEditing.split(cells, at: i, axis: .horizontal))
                }
                ToolButton(title: "Make main", symbol: "star", enabled: i != 0) {
                    change(LayoutEditing.makeMain(cells, at: i)); selected = 0
                }
                ToolButton(title: "Remove", symbol: "trash", enabled: cells.count > 1) {
                    change(LayoutEditing.remove(cells, at: i)); selected = nil
                }
            } else {
                Text("Click a slot to split, remove or make it the main one. Drag the lines between slots to resize.")
                    .font(.system(size: 12)).foregroundStyle(Grove.muted)
            }
            Spacer(minLength: 0)
            ToolButton(title: "Undo", symbol: "arrow.uturn.backward", enabled: !undo.isEmpty) {
                if let last = undo.popLast() { cells = last; selected = nil }
            }
            .keyboardShortcut("z", modifiers: .command)
        }
        .frame(height: 32)
    }

    private func change(_ new: [UnitRect]) {
        guard new != cells else { return }
        undo.append(cells)
        withAnimation(.easeOut(duration: 0.15)) { cells = new }
        if let s = selected, !new.indices.contains(s) { selected = nil }
    }
}

/// A thin grabbable bar over an edge of a slot.
private struct EdgeHandle: View {
    var edge: LayoutEdge
    var position: Double
    var inner: CGRect
    var active: Bool
    @State private var hover = false

    var body: some View {
        let thick: CGFloat = 12
        let vertical = edge.axis == .vertical
        let pos = vertical ? inner.minX + position * inner.width : inner.minY + position * inner.height
        let s = vertical ? inner.minY + edge.spanStart * inner.height : inner.minX + edge.spanStart * inner.width
        let e = vertical ? inner.minY + edge.spanEnd * inner.height : inner.minX + edge.spanEnd * inner.width
        let len = max(0, e - s - 16)
        let w = vertical ? thick : len
        let h = vertical ? len : thick
        ZStack {
            Color.clear
            Capsule().fill(Grove.accentDeep.opacity(active ? 0.9 : hover ? 0.6 : 0.0))
                .frame(width: vertical ? 4 : max(0, len * 0.4), height: vertical ? max(0, len * 0.4) : 4)
            Capsule().fill(Color.white).overlay(Capsule().stroke(Grove.accent, lineWidth: 1))
                .frame(width: vertical ? 6 : 28, height: vertical ? 28 : 6)
        }
        .frame(width: w, height: h)
        .contentShape(Rectangle())
        .offset(x: vertical ? pos - thick / 2 : s + 8, y: vertical ? s + 8 : pos - thick / 2)
        .onHover { inside in
            hover = inside
            if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
        }
        .accessibilityLabel(vertical ? "Vertical divider" : "Horizontal divider")
    }
}

private struct ToolButton: View {
    var title: String
    var symbol: String
    var enabled: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(enabled ? Grove.ink : Grove.muted.opacity(0.5))
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(.white))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: 0xD0DBD3)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct TemplateChip: View {
    var title: String
    var cells: [UnitRect]?
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if let cells {
                        LayoutPreview(cells: cells, gap: 2, mainColor: Grove.mainCellOff, cellRadius: 2)
                    } else {
                        Image(systemName: "macwindow.on.rectangle").font(.system(size: 18)).foregroundStyle(Grove.accent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 64, height: 40)
                .background(RoundedRectangle(cornerRadius: 5).fill(Grove.tileBG))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).frame(width: 72)
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 9).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Grove.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start from \(title)")
    }
}
