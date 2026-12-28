import AppKit
import SwiftUI

// Build with Tools/preview.sh. Uses sample data and never starts Bluetooth monitoring.
@main
struct PanelPreview {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let manager = BudsManager(useMockDevice: true)
        manager.mockBuds.isConnected = true
        manager.mockBuds.isControlChannelOpen = true
        manager.mockBuds.mode = .noiseCancellation
        manager.mockBuds.ancLevel = .adaptive
        manager.syncWithActiveDevice()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 620),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "BudsBar UI Review — Simulation"
        let host = NSHostingView(rootView: PanelView(buds: manager).id(UUID()))
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--snapshots") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                    .appendingPathComponent(".build/ui-review")
                try! FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let states: [(String, NoiseMode?, ANCLevel?)] = [
                    ("", .noiseCancellation, .adaptive),
                    ("anc-light-", .noiseCancellation, .light),
                    ("anc-medium-", .noiseCancellation, .medium),
                    ("anc-strong-", .noiseCancellation, .strong),
                    ("off-", .off, nil),
                    ("transparency-", .transparency, nil),
                    ("unknown-", nil, nil),
                ]
                for (state, mode, level) in states {
                    manager.mockBuds.mode = mode
                    manager.mockBuds.ancLevel = level
                    manager.syncWithActiveDevice()
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        window.appearance = NSAppearance(named: appearance)
                        // Recreate the view so AppKit captures fresh text/symbol layers
                        // after changing appearance instead of reusing a cached drawing.
                        host.rootView = PanelView(buds: manager).id(UUID())
                        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                        host.layoutSubtreeIfNeeded()
                        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try! rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("panel-\(state)\(name).png"))
                        }
                    }
                }
                manager.mockBuds.isConnected = false
                manager.mockBuds.isControlChannelOpen = false
                manager.syncWithActiveDevice()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try! rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("panel-disconnected.png"))
                }
                print("UI snapshots saved to \(output.path)")
                app.terminate(nil)
            }
        }
        app.run()
    }
}
