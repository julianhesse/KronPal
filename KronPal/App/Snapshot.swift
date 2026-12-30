import SwiftUI

#if os(macOS) && DEBUG
  @MainActor func renderSnapshot(_ store: Store) async {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
    defer { NSApp.terminate(nil) }
    try? await Task.sleep(for: .milliseconds(300))
    let w: NSWindow
    if let main = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 900 }) {
      w = main
    } else {
      w = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.contentView = NSHostingView(
        rootView: ContentView().environment(store).preferredColorScheme(.dark))
    }
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    w.setContentSize(NSSize(width: 1440, height: 900))
    try? await Task.sleep(for: .milliseconds(500))
    guard let root = w.contentView?.superview else { return }
    root.layoutSubtreeIfNeeded()
    guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return }
    root.cacheDisplay(in: root.bounds, to: rep)
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(
      (args[i + 1] as NSString).lastPathComponent)
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 900, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    rep.draw(in: NSRect(x: 0, y: 0, width: 1440, height: 900))
    NSGraphicsContext.restoreGraphicsState()
    do {
      try bitmap.representation(using: .png, properties: [:])?.write(to: path)
      print(path.path)
      fflush(stdout)
    } catch { print(error) }
  }
#endif
