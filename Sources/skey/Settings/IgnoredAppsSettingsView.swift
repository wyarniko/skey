import AppKit
import SkeyCore
import SwiftUI
import UniformTypeIdentifiers

struct IgnoredAppsSettingsView: View {
    @ObservedObject var store: ConfigStore
    @State private var selection = Set<String>()
    @State private var runningApps: [AppInfo] = []

    private var ignored: [String] { store.config.general.ignoredApps }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hotkeys pass through to these apps unchanged, for example games, virtual machines or remote desktops. Modes can still be opened from the menu bar.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(ignored, id: \.self) { bundleID in
                        AppRow(info: AppInfo.lookup(bundleID))
                            .tag(bundleID)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .onDeleteCommand(perform: removeSelected)
                .overlay {
                    if ignored.isEmpty {
                        Text("No ignored apps")
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 0) {
                    Menu {
                        Button("Choose Application…", action: chooseApplications)
                        if !addableRunningApps.isEmpty {
                            Divider()
                            Section("Running apps") {
                                ForEach(addableRunningApps, id: \.bundleID) { app in
                                    Button {
                                        add([app.bundleID])
                                    } label: {
                                        Label { Text(app.name) } icon: { Image(nsImage: app.smallIcon) }
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 22, height: 18)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Add an app")

                    Divider().frame(height: 16)

                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(width: 22, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .disabled(selection.isEmpty)
                    .help("Remove the selected apps")

                    Spacer()
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(alignment: .top) { Divider() }
            }
            .overlay(RoundedRectangle(cornerRadius: 0).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
        .padding(20)
        .onAppear(perform: refreshRunningApps)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshRunningApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshRunningApps()
        }
    }

    private var addableRunningApps: [AppInfo] {
        runningApps.filter { !ignored.contains($0.bundleID) }
    }

    private func refreshRunningApps() {
        let ownID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppInfo? in
                guard let id = app.bundleIdentifier, id != ownID, seen.insert(id).inserted else { return nil }
                return AppInfo.lookup(id, running: app)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func add(_ bundleIDs: [String]) {
        var list = store.config.general.ignoredApps
        for id in bundleIDs where !list.contains(id) {
            list.append(id)
        }
        if list != store.config.general.ignoredApps {
            store.config.general.ignoredApps = list
        }
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        store.config.general.ignoredApps.removeAll { selection.contains($0) }
        selection.removeAll()
    }

    private func chooseApplications() {
        let panel = NSOpenPanel()
        panel.title = "Choose Apps to Ignore"
        panel.prompt = "Ignore"
        panel.message = "Hotkeys will pass through to the selected apps."
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        // Non-modal: a modal session would keep the main run loop busy in a private mode.
        panel.begin { response in
            guard response == .OK else { return }
            let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            add(ids)
        }
    }
}

private struct AppRow: View {
    let info: AppInfo

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: info.icon)
                .resizable()
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name)
                Text(info.bundleID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !info.isInstalled {
                Text("Not installed")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Name and icon of an app, resolved through Launch Services and cached per bundle id.
struct AppInfo {
    let bundleID: String
    let name: String
    let icon: NSImage
    let isInstalled: Bool

    /// 16 × 16 copy for menus (SwiftUI menu items draw images at their natural size).
    var smallIcon: NSImage {
        let copy = (icon.copy() as? NSImage) ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    @MainActor private static var cache: [String: AppInfo] = [:]

    @MainActor
    static func lookup(_ bundleID: String, running: NSRunningApplication? = nil) -> AppInfo {
        if let cached = cache[bundleID] { return cached }
        let info: AppInfo
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) ?? running?.bundleURL {
            let bundle = Bundle(url: url)
            let name = running?.localizedName
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            info = AppInfo(bundleID: bundleID, name: name, icon: NSWorkspace.shared.icon(forFile: url.path), isInstalled: true)
        } else {
            info = AppInfo(bundleID: bundleID, name: bundleID, icon: NSWorkspace.shared.icon(for: .applicationBundle), isInstalled: false)
        }
        cache[bundleID] = info
        return info
    }
}
