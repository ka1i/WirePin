import SwiftUI
import WirePinCore

struct MenuBarStatusLabel: View {
    let state: TunnelState
    let tone: StatusTone

    var body: some View {
        HStack(spacing: 4) {
            icon
            Text(state.title)
        }
        .accessibilityLabel("WirePin，\(state.title)")
        .accessibilityIdentifier("menu.status")
    }

    private var icon: Image {
        let source = NSImage.wirePinMenuBarIcon
        guard tone != .neutral else { return Image(nsImage: source).renderingMode(.template) }
        let tint = NSColor(tone.color)
        let image = NSImage(size: source.size, flipped: false) { bounds in
            source.draw(in: bounds)
            tint.setFill()
            bounds.fill(using: .sourceAtop)
            return true
        }
        // MenuBarExtra recolors template images. Preserve the tinted pixels while retaining the original alpha mask.
        image.isTemplate = false
        image.cacheMode = .never
        return Image(nsImage: image).renderingMode(.original)
    }
}
