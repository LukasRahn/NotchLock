// Renders the README images from the real SwiftUI views (no screen recording needed).
// Usage: tools/render.sh
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

private let canvas = CGSize(width: 620, height: 470)

/// Fake desktop: wallpaper + menu bar, with the notch view on top.
private struct Desktop: View {
    let locker: Locker
    let ui: UIModel
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.19, blue: 0.36), Color(red: 0.42, green: 0.27, blue: 0.48)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 16) {
                Text("Finder").bold()
                Text("Ablage")
                Text("Bearbeiten")
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("Di. 10:42")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: ui.barH)
            .background(.black.opacity(0.18))
            NotchView(locker: locker, ui: ui) { _ in }
        }
        .frame(width: canvas.width, height: canvas.height)
    }
}

/// Fresh hosting view per frame: state is set before the first render, so no transitions are mid-flight.
private func snapshot(_ configure: (Locker, UIModel) -> Void) -> CGImage {
    let locker = Locker(), ui = UIModel()
    ui.notchW = 185; ui.barH = 32; ui.hasNotch = true
    locker.trusted = true
    configure(locker, ui)
    let host = NSHostingView(rootView: Desktop(locker: locker, ui: ui))
    host.frame = CGRect(origin: .zero, size: canvas)
    let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    win.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.cgImage!
}

private func write(_ frames: [(CGImage, Double)], to path: String) {
    let url = URL(fileURLWithPath: path)
    let type = path.hasSuffix(".gif") ? UTType.gif : UTType.png
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames.count, nil)!
    if type == .gif {
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    }
    for (img, delay) in frames {
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
    }
    precondition(CGImageDestinationFinalize(dest), "could not write \(path)")
    print("wrote \(path)")
}

func renderAssets() {
    _ = NSApplication.shared
    let out = CommandLine.arguments.last!
    let idle = snapshot { _, _ in }
    let blink = snapshot { _, ui in ui.blink = true }
    let open = snapshot { _, ui in ui.expanded = true }
    let counts = (1...3).reversed().map { n in snapshot { l, ui in ui.expanded = true; l.countdown = n } }
    let locked = snapshot { l, _ in l.locked = true; l.until = Date().addingTimeInterval(30 * 60) }
    write([(idle, 1.2), (blink, 0.15), (idle, 0.6), (open, 2.4)] + counts.map { ($0, 0.7) } + [(locked, 2.6)],
          to: out + "/demo.gif")
    write([(open, 0)], to: out + "/settings.png")
}
