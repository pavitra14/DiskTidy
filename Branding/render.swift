// Branding asset renderer. Usage:
//   swift render.swift svg    <in.svg>  <out.png> <size>
//   swift render.swift social <icon.png> <out.png>
import AppKit

func bitmap(_ w: Int, _ h: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
}

func render(_ rep: NSBitmapImageRep, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    body()
    NSGraphicsContext.restoreGraphicsState()
}

func save(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let a = CommandLine.arguments
guard a.count >= 4 else { print("usage: see header"); exit(1) }

switch a[1] {
case "svg":
    let size = Int(a[4])!
    guard let img = NSImage(contentsOf: URL(fileURLWithPath: a[2])) else { print("cannot load SVG"); exit(1) }
    let rep = bitmap(size, size)
    render(rep) { img.draw(in: NSRect(x: 0, y: 0, width: size, height: size)) }
    save(rep, a[3])

case "social":
    // GitHub social preview: 1280x640.
    let w = 1280, h = 640
    guard let icon = NSImage(contentsOf: URL(fileURLWithPath: a[2])) else { print("cannot load icon"); exit(1) }
    let rep = bitmap(w, h)
    render(rep) {
        let bg = NSGradient(colors: [NSColor(srgbRed: 0.078, green: 0.722, blue: 0.651, alpha: 1),
                                     NSColor(srgbRed: 0.263, green: 0.220, blue: 0.792, alpha: 1)])!
        bg.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -20)

        // Icon on the left. The tile has built-in padding, so draw it larger than it looks.
        icon.draw(in: NSRect(x: 70, y: 90, width: 460, height: 460))

        func text(_ s: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat, at p: NSPoint) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: NSColor.white.withAlphaComponent(alpha),
            ]
            NSAttributedString(string: s, attributes: attrs).draw(at: p)
        }
        text("DiskTidy", size: 132, weight: .heavy, alpha: 1, at: NSPoint(x: 540, y: 340))
        text("Weekly disk cleanup suggestions", size: 40, weight: .medium, alpha: 0.95, at: NSPoint(x: 548, y: 270))
        text("for your Mac's menu bar", size: 40, weight: .medium, alpha: 0.95, at: NSPoint(x: 548, y: 220))
        text("Local only  ·  Open source  ·  MIT", size: 28, weight: .regular, alpha: 0.75, at: NSPoint(x: 548, y: 130))
    }
    save(rep, a[3])

default:
    print("unknown mode"); exit(1)
}
