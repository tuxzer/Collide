/// Focus zoom: one window grows and its neighbours shrink around it.
public enum FocusZoom {
    /// Share of the screen's width and height the window gets, best first.
    /// The smaller ones are for screens too full for the first.
    static let shares = [0.7, 0.6, 0.5]

    /// `r` grown to at least `share` of `area` both ways. It grows from where
    /// it is: edges touching the side of the area stay there, and a window in
    /// the middle grows both ways.
    static func grown(_ r: Rect, in area: Rect, share: Double) -> Rect {
        func grow(_ lo: Double, _ length: Double, _ areaLo: Double, _ areaLength: Double) -> (Double, Double) {
            let new = min(areaLength, max(length, areaLength * share))
            let room = areaLength - length
            let before = room > 0 ? min(1, max(0, (lo - areaLo) / room)) : 0
            return (areaLo + (areaLength - new) * before, new)
        }
        let (x, w) = grow(r.minX, r.width, area.minX, area.width)
        let (y, h) = grow(r.minY, r.height, area.minY, area.height)
        return Rect(x: x, y: y, width: w, height: h)
    }

    /// Where every window goes when the session's active one is zoomed, or
    /// nil if it can't get any bigger. On its own, it fills the screen.
    public static func zoom(_ session: DragSession, config: EngineConfig) -> Resolution? {
        // Zooming is all about neighbours shrinking, whatever drags do.
        var config = config
        config.mode = .shrink
        let area = session.area.insetBy(config.edgePadding)
        for share in session.others.isEmpty ? [1] : shares {
            let big = grown(session.start, in: area, share: share)
            guard let interaction = Interaction.detect(start: session.start, current: big),
                  case .resize = interaction else { continue }
            var memory = DragMemory()
            let res = CollisionEngine.resolve(session, proposed: big, interaction: interaction, config: config,
                                              memory: &memory, final: true)
            if res.isClear, res.active.area > session.start.area * 1.05 { return res }
        }
        return nil
    }
}
