// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Darwin

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3,
      let bundle = Bundle(url: URL(fileURLWithPath: arguments[1])),
      bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else {
    fail("Unable to export the application icon; expected an App bundle and output iconset path.")
}

// Raw AppIcon.icns layers do not include the mask and effects applied to an App by macOS.
let icon = NSWorkspace.shared.icon(forFile: bundle.bundleURL.path)
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in 1...2 {
            let pixels = points * scale
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
                fail("Unable to render the application icon at \(pixels) pixels.")
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                fail("Unable to encode the application icon.")
            }
            let suffix = scale == 1 ? "" : "@2x"
            try png.write(to: output.appending(path: "icon_\(points)x\(points)\(suffix).png"))
        }
    }
} catch {
    fail("Unable to export the application icon: \(error)")
}
