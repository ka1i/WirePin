import AppKit

enum WorkspaceWindowMetrics {
    static let minimumFrameWidth: CGFloat = 1_024
    static let minimumFrameHeight: CGFloat = 600

    static func restoredFrame(_ saved: NSRect?, visibleFrames: [NSRect]) -> NSRect {
        let minimum = NSSize(
            width: WorkspaceWindowMetrics.minimumFrameWidth,
            height: WorkspaceWindowMetrics.minimumFrameHeight
        )
        let saved = saved.flatMap { isValid($0) ? $0 : nil }
        let screens = visibleFrames.filter(isValid)
        guard var screen = screens.first else {
            return NSRect(origin: saved?.origin ?? .zero, size: NSSize(
                width: max(minimum.width, saved?.width ?? 0),
                height: max(minimum.height, saved?.height ?? 0)
            ))
        }
        if let saved {
            screen = screens.max { lhs, rhs in
                let left = lhs.intersection(saved)
                let right = rhs.intersection(saved)
                let leftArea = left.isNull ? 0 : left.width * left.height
                let rightArea = right.isNull ? 0 : right.width * right.height
                if leftArea != rightArea { return leftArea < rightArea }
                return hypot(lhs.midX - saved.midX, lhs.midY - saved.midY)
                    > hypot(rhs.midX - saved.midX, rhs.midY - saved.midY)
            } ?? screen
        }
        let size = NSSize(
            width: min(max(minimum.width, saved?.width ?? 0), max(minimum.width, screen.width)),
            height: min(max(minimum.height, saved?.height ?? 0), max(minimum.height, screen.height))
        )
        let origin = saved?.origin ?? NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
        return NSRect(x: min(max(origin.x, screen.minX), max(screen.minX, screen.maxX - size.width)),
                      y: size.height > screen.height ? screen.maxY - size.height
                        : min(max(origin.y, screen.minY), screen.maxY - size.height),
                      width: size.width, height: size.height)
    }

    private static func isValid(_ rect: NSRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite
            && rect.size.width > 0 && rect.size.height > 0
    }
}
