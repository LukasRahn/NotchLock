// Renders the README images from the real SwiftUI views (no screen recording needed).
// Offscreen windows don't run SwiftUI animations, so transitions are tweened here with the
// same springs the app uses: the growing notch shape reveals the real end-state snapshot.
// Usage: tools/render.sh
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

private let canvas = CGSize(width: 460, height: 450)
private let fps = 30.0

/// Fake desktop: flat wallpaper (compresses well in GIF) + menu bar, with the notch view on top.
private struct Desktop: View {
    let locker: Locker
    let ui: UIModel
    let notch: Bool
    let onSize: (CGSize) -> Void
    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.23, green: 0.25, blue: 0.42)
            HStack(spacing: 14) {
                Text("Finder").bold()
                Text("File")
                Spacer()
                Image(systemName: "wifi")
                Text("Tue 10:42")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: ui.barH)
            .background(.black.opacity(0.2))
            if notch { NotchView(locker: locker, ui: ui, onSize: onSize) }
        }
        .frame(width: canvas.width, height: canvas.height)
    }
}

private struct Snap {
    let image: CGImage
    let size: CGSize   // notch shape size in points
    let open: Bool
    var ear: CGFloat { open ? 12 : 6 }
    var bottom: CGFloat { open ? 26 : 10 }
}

/// Fresh hosting view per frame: state is set before the first render, so no transitions are mid-flight.
private func snapshot(notch: Bool = true, _ configure: (Locker, UIModel) -> Void = { _, _ in }) -> Snap {
    let locker = Locker(), ui = UIModel()
    ui.notchW = 185; ui.barH = 32; ui.hasNotch = true
    locker.trusted = true
    configure(locker, ui)
    var size = CGSize.zero
    let host = NSHostingView(rootView: Desktop(locker: locker, ui: ui, notch: notch) { size = $0 })
    host.frame = CGRect(origin: .zero, size: canvas)
    let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    win.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    return Snap(image: rep.cgImage!, size: size, open: ui.expanded)
}

/// Damped spring step response, like SwiftUI's .spring(response:dampingFraction:).
private func spring(_ t: Double, response: Double, damping: Double) -> Double {
    let w = 2 * .pi / response
    if damping >= 1 { return 1 - exp(-w * t) * (1 + w * t) }
    let wd = w * sqrt(1 - damping * damping)
    return 1 - exp(-damping * w * t) * (cos(wd * t) + damping * w / wd * sin(wd * t))
}

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

/// Notch shape path in pixel space (CG origin bottom-left), centered at the top.
private func shapePath(_ size: CGSize, ear: CGFloat, bottom: CGFloat, scale: CGFloat, pixelH: CGFloat) -> CGPath {
    let rect = CGRect(x: (canvas.width - size.width) / 2, y: 0, width: size.width, height: size.height)
    var flip = CGAffineTransform(translationX: 0, y: pixelH).scaledBy(x: scale, y: -scale)
    let p = NotchShape(top: ear, bottom: bottom).path(in: CGRect(origin: .zero, size: rect.size))
        .offsetBy(dx: rect.minX, dy: rect.minY).cgPath
    return p.copy(using: &flip)!
}

/// Tween from one state to another: interpolated black shape, both snapshots' content cross-faded inside it.
private func tween(_ a: Snap, _ b: Snap, wallpaper: CGImage, seconds: Double,
                   response: Double, damping: Double) -> [(CGImage, Double)] {
    let W = wallpaper.width, H = wallpaper.height, scale = CGFloat(W) / canvas.width
    let n = Int(seconds * fps)
    return (1...n).map { i in
        let t = Double(i) / Double(n) * seconds
        let s = CGFloat(spring(t, response: response, damping: damping))
        func ramp(_ from: CGFloat, _ to: CGFloat) -> CGFloat { min(1, max(0, (s - from) / (to - from))) }
        let out = 1 - ramp(0, 0.25), fade = ramp(0.3, 0.8) // old content leaves first, new arrives once the shape has grown
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let full = CGRect(x: 0, y: 0, width: W, height: H)
        ctx.draw(wallpaper, in: full)
        let size = CGSize(width: lerp(a.size.width, b.size.width, s), height: lerp(a.size.height, b.size.height, s))
        let shape = shapePath(size, ear: lerp(a.ear, b.ear, s), bottom: lerp(a.bottom, b.bottom, s), scale: scale, pixelH: CGFloat(H))
        ctx.saveGState()
        let shadow = (a.open ? 1 - s : 0) + (b.open ? s : 0)
        ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 16 * scale, color: CGColor(gray: 0, alpha: 0.35 * shadow))
        ctx.addPath(shape); ctx.setFillColor(.black); ctx.fillPath()
        ctx.restoreGState()
        for (snap, alpha) in [(a, out), (b, fade)] where alpha > 0 {
            ctx.saveGState()
            ctx.addPath(shape); ctx.clip()
            ctx.addPath(shapePath(snap.size, ear: snap.ear, bottom: snap.bottom, scale: scale, pixelH: CGFloat(H))); ctx.clip()
            ctx.setAlpha(alpha)
            ctx.draw(snap.image, in: full)
            ctx.restoreGState()
        }
        return (ctx.makeImage()!, 1 / fps)
    }
}

private func write(_ frames: [(CGImage, Double)], to path: String) {
    let url = URL(fileURLWithPath: path)
    let gif = path.hasSuffix(".gif")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, (gif ? UTType.gif : UTType.png).identifier as CFString, frames.count, nil)!
    if gif { CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary) }
    for (img, delay) in frames {
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
    }
    precondition(CGImageDestinationFinalize(dest), "could not write \(path)")
    print("wrote \(path) (\(frames.count) frames)")
}

func renderAssets() {
    _ = NSApplication.shared
    let out = CommandLine.arguments.last!
    let wall = snapshot(notch: false).image
    let idle = snapshot()
    let blink = snapshot { _, ui in ui.blink = true }
    let open = snapshot { _, ui in ui.expanded = true }
    let counts = (1...3).reversed().map { n in snapshot { l, ui in ui.expanded = true; l.countdown = n } }
    let locked = snapshot { l, _ in l.locked = true; l.until = Date().addingTimeInterval(30 * 60 + 0.5) }

    var f: [(CGImage, Double)] = [(idle.image, 1.0), (blink.image, 0.15), (idle.image, 0.5)]
    f += tween(idle, open, wallpaper: wall, seconds: 0.55, response: 0.34, damping: 0.78)  // hover: open
    f += [(open.image, 1.4)] + counts.map { ($0.image, 0.75) }
    f += tween(counts[2], locked, wallpaper: wall, seconds: 0.4, response: 0.28, damping: 1) // locks: collapse
    f += [(locked.image, 2.2)]
    f += tween(locked, idle, wallpaper: wall, seconds: 0.45, response: 0.32, damping: 0.8)  // ⌃⌥⌘L: unlocked
    write(f, to: out + "/demo.gif")
    write([(open.image, 0)], to: out + "/settings.png")
}
