// Draws the app's icon, a ruled ledger page with one marked line, and writes it as an .icns file.
// Run it on a Mac: swift Scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

func colour(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}
let ink = colour(0x17211E), page = colour(0xFDFEFD), rule = colour(0xBCC7C2), marker = colour(0xFFD84A)
let sheetTop = colour(0xFFFFFF), sheetBottom = colour(0xE8ECEA), groundTop = colour(0x2C3A35), groundBottom = colour(0x141B19)

/// Everything is placed on a 1024 point grid. Apple's shape leaves a margin of 100 on each side.
func draw(_ pixels: Int) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let scale = CGFloat(pixels) / 1024
    // Counted from the top, as on a page.
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)

    func fill(_ path: CGPath, _ top: CGColor, _ bottom: CGColor, from: CGFloat, to: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]) else { return }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
        context.restoreGState()
    }
    func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ colour: CGColor, radius: CGFloat = 0) {
        context.setFillColor(colour)
        context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
    }

    let ground = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale, color: CGColor(gray: 0, alpha: 0.32))
    context.addPath(ground)
    context.setFillColor(groundBottom)
    context.fillPath()
    context.restoreGState()
    fill(ground, groundTop, groundBottom, from: 100, to: 924)

    let sheet = CGPath(roundedRect: CGRect(x: 262, y: 220, width: 500, height: 584), cornerWidth: 26, cornerHeight: 26, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 30 * scale, color: CGColor(gray: 0, alpha: 0.45))
    context.addPath(sheet)
    context.setFillColor(page)
    context.fillPath()
    context.restoreGState()
    fill(sheet, sheetTop, sheetBottom, from: 220, to: 804)

    bar(318, 288, 300, 40, ink, radius: 6)
    // At the smallest sizes the thin rules only make the page look grey.
    if pixels > 32 { for line in [394, 612, 688] as [CGFloat] { bar(318, line, 388, 9, rule, radius: 4) } }
    // The marked line runs past the edge of the page, the way a real marker does.
    bar(228, 446, 568, 106, marker, radius: 14)
    bar(318, 480, 330, 38, ink, radius: 6)
    if pixels <= 32 { bar(318, 640, 260, 40, ink) }
    bar(318, 724, 210, 9, pixels > 32 ? rule : ink, radius: 4)
    return context.makeImage()
}

guard CommandLine.arguments.count == 2 else {
    print("usage: swift Scripts/make-icon.swift <file.icns>")
    exit(2)
}
let result = URL(fileURLWithPath: CommandLine.arguments[1])
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
defer { try? FileManager.default.removeItem(at: folder) }
do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for times in [1, 2] {
            guard let image = draw(points * times),
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                print("The icon couldn't be drawn.")
                exit(1)
            }
            try data.write(to: folder.appendingPathComponent("icon_\(points)x\(points)\(times == 2 ? "@2x" : "").png"))
        }
    }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["--convert", "icns", "--output", result.path, folder.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { exit(1) }
    print("Wrote \(result.path)")
} catch {
    print("The icon couldn't be written: \(error.localizedDescription)")
    exit(1)
}
