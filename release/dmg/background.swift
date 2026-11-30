import AppKit
let W: CGFloat = 660, H: CGFloat = 320
func render(scale: CGFloat, to path: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W*scale), pixelsHigh: Int(H*scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // light background, soft vertical gradient
    NSGradient(starting: NSColor(srgbRed: 0.985, green: 0.985, blue: 0.99, alpha: 1),
               ending: NSColor(srgbRed: 0.94, green: 0.94, blue: 0.96, alpha: 1))!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -90)
    // arrow between the two icons (icon centres at y=135 from the top)
    let cy = H - 135
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 275, y: cy)); arrow.line(to: NSPoint(x: 375, y: cy))
    arrow.move(to: NSPoint(x: 360, y: cy + 13)); arrow.line(to: NSPoint(x: 377, y: cy)); arrow.line(to: NSPoint(x: 360, y: cy - 13))
    arrow.lineWidth = 5; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    NSColor(srgbRed: 0.55, green: 0.55, blue: 0.6, alpha: 1).setStroke(); arrow.stroke()
    // caption
    let p = NSMutableParagraphStyle(); p.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(srgbRed: 0.42, green: 0.42, blue: 0.47, alpha: 1), .paragraphStyle: p]
    ("Drag mVoice to Applications to install" as NSString).draw(in: NSRect(x: 0, y: 34, width: W, height: 24), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
let d = CommandLine.arguments[1]
render(scale: 1, to: d + "/bg.png"); render(scale: 2, to: d + "/bg@2x.png")
