import AppKit
import SwiftUI

/// Accessibility onboarding window. Closed by the app delegate once Accessibility is trusted.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let accessibility: AccessibilityController
    private var window: NSWindow?
    /// Called when the window closes (focus hand-back).
    var onClose: ((NSWindow) -> Void)?

    init(accessibility: AccessibilityController) {
        self.accessibility = accessibility
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        let window = self.window ?? makeWindow()
        accessibility.refresh()
        if !window.isVisible { window.center() }
        activateApp()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let view = OnboardingView(accessibility: accessibility, onClose: { [weak self] in self?.close() })
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.title = "Welcome to skey"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onClose?(window) }
    }
}

struct OnboardingView: View {
    @ObservedObject var accessibility: AccessibilityController
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "keyboard")
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("skey needs Accessibility access")
                        .font(.title2.weight(.semibold))
                    Text("Control the mouse from the keyboard: hint labels, vim-style scrolling and a grid.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("macOS asks for this permission because skey has to:")
                Bullet(symbol: "rectangle.and.text.magnifyingglass",
                       text: "read the buttons, links and other controls of the active app to place hint labels on them;")
                Bullet(symbol: "command",
                       text: "listen for your hotkeys and for the keys you type while a mode is open;")
                Bullet(symbol: "cursorarrow.click.2",
                       text: "move the pointer, click and scroll for you.")
                Text("Nothing leaves your Mac. skey does not record or send what you type.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Click Open System Settings.")
                Text("2. In Privacy & Security → Accessibility, turn on skey.")
                Text("3. This window closes by itself as soon as access is granted.")
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(accessibility.isTrusted ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(accessibility.isTrusted ? "Access granted" : "Waiting for access…")
                    .font(.callout.weight(.medium))
            }

            GroupBox {
                Text("Rebuilt skey yourself? Ad-hoc signed builds get a new identity on every build. macOS keeps the old entry switched on but no longer trusts the new app. Select skey in the list, remove it with −, then add it again (+ or the button below).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
            } label: {
                Label("Ad-hoc signed builds", systemImage: "info.circle")
                    .font(.callout.weight(.medium))
            }

            HStack {
                Button("Later", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open System Settings") {
                    accessibility.openSystemSettings()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(accessibility.isTrusted)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { accessibility.refresh() }
    }

    private struct Bullet: View {
        let symbol: String
        let text: String
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
