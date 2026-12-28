import AppKit
import SwiftUI
import Foundation
import RecAbletonCore

@MainActor
final class MenuBarAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hostingController: NSHostingController<RecorderPopoverView>!
    private let viewModel = RecorderViewModel()
    private var ipcServer: IPCServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateDuplicateInstances()
        NSApp.setActivationPolicy(.accessory)
        try? RuntimePaths.ensureDirectories()

        setupPopover()
        setupStatusItem()
        startIPCServer()
    }

    private func terminateDuplicateInstances() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let bundleIDs = ["cl.simon.ableton-recorder", "cl.simon.rec-ableton"]
        for bid in bundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) where app.processIdentifier != myPID {
                app.terminate()
                if !app.isTerminated {
                    app.forceTerminate()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ipcServer?.stop()
    }

    private func setupPopover() {
        let hosting = NSHostingController(rootView: RecorderPopoverView(vm: viewModel))
        hosting.sizingOptions = .preferredContentSize
        self.hostingController = hosting

        let pop = NSPopover()
        pop.contentViewController = hosting
        pop.behavior = .transient
        pop.animates = true
        self.popover = pop
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        viewModel.onStatusBarUpdate = { [weak self] phase, elapsed, target in
            self?.updateStatusBarButton(phase: phase, elapsed: elapsed, target: target)
        }
        updateStatusBarButton(phase: .idle, elapsed: 0, target: nil)
    }

    private func startIPCServer() {
        let vm = self.viewModel
        let server = IPCServer { request in
            await vm.handleIPC(request)
        }
        do {
            try server.start()
            self.ipcServer = server
        } catch {
            viewModel.statusMessage = "ipc error: \(error.localizedDescription.lowercased())"
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            hostingController.view.layoutSubtreeIfNeeded()
            let fitting = hostingController.view.fittingSize
            popover.contentSize = NSSize(
                width: max(316, fitting.width),
                height: max(496, fitting.height)
            )
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func updateStatusBarButton(phase: RecorderPhase, elapsed: Double, target: Double?) {
        guard let button = statusItem.button else { return }
        switch phase {
        case .idle, .failed:
            button.title = " rec"
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "ableton recorder")
            button.contentTintColor = nil
        case .starting:
            button.title = " ..."
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "starting")
            button.contentTintColor = .controlAccentColor
        case .recording:
            let el = formatClock(elapsed)
            if let t = target {
                button.title = " \(el)/\(formatClock(t))"
            } else {
                button.title = " \(el)"
            }
            button.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "recording")
            button.contentTintColor = .systemRed
        case .exporting:
            button.title = " mp4..."
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "exporting")
            button.contentTintColor = .controlAccentColor
        }
    }

    private func formatClock(_ secs: Double) -> String {
        let total = max(0, Int(secs.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = MenuBarAppDelegate()
    app.delegate = delegate
    app.run()
}
