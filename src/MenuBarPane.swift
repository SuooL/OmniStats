import SwiftUI
import AppKit

// Settings for hiding menu-bar icons behind ‹ (see MenuBarManager).
struct MenuBarPane: View {
    @ObservedObject var store: ConfigStore
    @ObservedObject var manager: MenuBarManager
    @State private var recording = false
    @State private var keyMonitor: Any?
    @State private var invalidShortcut = false
    @State private var scope: AppScope = .active
    @State private var query = ""

    private enum AppScope: Hashable { case active, all }

    private var cfg: OmniStatsConfig { store.config }
    private var hiddenCount: Int { cfg.menuBarHiddenApps.count + cfg.menuBarAlwaysHiddenApps.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            PageHeader(title: L.t("mb.title"), subtitle: L.t("mb.subtitle"))
            if !manager.isSupported {
                Callout(.warning, message: L.t("mb.unsupported"))
            } else {
                Card {
                    ToggleRow(L.t("mb.enable"), isOn: bind(\.menuBarHiding))
                    if manager.backend == .divider {
                        dividerDiagram
                        Note(L.t("mb.howto"))
                        if cfg.menuBarHiding && manager.misordered {
                            Callout(.warning, message: L.t("mb.misordered"))
                        }
                    } else {
                        allowlistDiagram
                        Note(L.t("mb.howto27"))
                        if cfg.menuBarHiding && manager.needsApplicationsFolder {
                            Callout(.warning, message: L.t("mb.needsApplications"))
                        }
                        if cfg.menuBarHiding && manager.activationFailed {
                            Callout(.warning, message: L.t("mb.activationFailed"))
                        }
                    }
                }
                if cfg.menuBarHiding {
                    if manager.backend == .allowlist { appsCard }
                    optionsCard
                }
            }
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 {
                Callout(.info, message: L.t("mb.systemNote")) {
                    Button(L.t("mb.openSettings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .secondaryButton()
                }
            }
        }
        .onAppear {
            if manager.backend == .allowlist { manager.reloadApps(rescanDisk: true) }
        }
        .onDisappear { stopRecording() }
    }

    // MARK: - macOS 27+ zero-permission app selection

    private var filteredApps: [MenuBarCandidateApp] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return manager.candidateApps.filter { app in
            if scope == .active && !app.isRunning && cfg.menuBarPlacement(for: app.bundleID) == .shown {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            return app.name.localizedCaseInsensitiveContains(trimmed)
                || app.bundleID.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var appsCard: some View {
        Card(L.t("mb.appsTitle"), icon: "menubar.dock.rectangle") {
            HStack(spacing: Theme.Space.s) {
                if hiddenCount > 0 {
                    Badge(text: L.f("mb.hiddenCount", hiddenCount))
                }
                if hiddenCount > 0 && !manager.needsApplicationsFolder {
                    Button(L.t(manager.expanded ? "mb.hideNow" : "mb.showNow")) {
                        manager.toggleExpanded(all: false)
                    }
                    .secondaryButton()
                }
            }
        } content: {
            HStack(spacing: Theme.Space.s) {
                Picker("", selection: $scope) {
                    Text(L.t("mb.scope.active")).tag(AppScope.active)
                    Text(L.t("mb.scope.all")).tag(AppScope.all)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().tint(Theme.accent)

                TextField(L.t("un.search"), text: $query)
                    .textFieldStyle(.roundedBorder)

                Button { manager.reloadApps(rescanDisk: true) } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .secondaryButton()
                .help(L.t("mb.refreshApps"))
                .accessibilityLabel(L.t("mb.refreshApps"))
            }

            if filteredApps.isEmpty {
                Note(L.t("mb.noApps"))
                    .padding(.vertical, Theme.Space.s)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(filteredApps.enumerated()), id: \.element.id) { index, app in
                            appRow(app)
                            if index + 1 < filteredApps.count { RowDivider() }
                        }
                    }
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.vertical, Theme.Space.xs)
                }
                .frame(maxHeight: 340)
                .background(Theme.well.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .stroke(Theme.line, lineWidth: 1))
            }

            Note(L.t("mb.note27"))
        }
    }

    private func appRow(_ app: MenuBarCandidateApp) -> some View {
        let current = cfg.menuBarPlacement(for: app.bundleID)
        return HStack(spacing: Theme.Space.m) {
            appIcon(for: app)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if app.isMenuBarUtility && app.isRunning {
                        Badge(text: L.t("mb.menuBarApp"), tint: Theme.ink3, compact: true)
                    } else if scope == .all && app.isRunning {
                        Badge(text: L.t("un.running"), tint: Theme.success, compact: true)
                    }
                }
                if app.url == nil {
                    Text(app.bundleID).font(Theme.Typo.micro).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
            Spacer(minLength: Theme.Space.s)
            Picker("", selection: placementBinding(for: app.bundleID)) {
                ForEach(MenuBarAppPlacement.allCases) { placement in
                    Text(placement.title).tag(placement)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .tint(current == .shown ? nil : Theme.accent)
        }
        .padding(.vertical, 7)
    }

    @ViewBuilder private func appIcon(for app: MenuBarCandidateApp) -> some View {
        if let url = app.url {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 16))
                .foregroundStyle(Theme.ink3)
                .frame(width: 22, height: 22)
        }
    }

    private func placementBinding(for bundleID: String) -> Binding<MenuBarAppPlacement> {
        Binding(
            get: { store.config.menuBarPlacement(for: bundleID) },
            set: { store.config.setMenuBarPlacement($0, for: bundleID) }
        )
    }

    // MARK: - Shared options

    private var optionsCard: some View {
        Card(L.t("mb.options"), icon: "slider.horizontal.3") {
            if manager.backend == .divider {
                ToggleRow(L.t("mb.alwaysHidden"), detail: L.t("mb.alwaysHiddenHelp"), isOn: bind(\.menuBarAlwaysHidden))
                RowDivider()
            }
            SettingRow(L.t("mb.autoHide")) {
                Picker("", selection: bind(\.menuBarAutoHide)) {
                    ForEach(OmniStatsConfig.menuBarAutoHideChoices, id: \.self) { seconds in
                        Text(seconds == 0 ? L.t("mb.never") : seconds == 60 ? L.t("mb.minute") : L.f("mb.seconds", seconds)).tag(seconds)
                    }
                }
                .labelsHidden().fixedSize()
            }
            RowDivider()
            SettingRow(L.t("mb.shortcut")) {
                HStack(spacing: Theme.Space.s) {
                    if cfg.menuBarHotKey != nil && !recording {
                        Button(L.t("mb.clear")) { store.config.menuBarHotKey = nil }
                            .buttonStyle(.borderless).controlSize(.small)
                    }
                    Button(recording ? L.t("mb.recording") : cfg.menuBarHotKey?.display ?? L.t("mb.record")) {
                        recording ? stopRecording() : startRecording()
                    }
                    .buttonStyle(.bordered).controlSize(.small).tint(recording ? Theme.accent : nil)
                }
            }
            if invalidShortcut { Note(L.t("mb.shortcutHint")) }
            if manager.hotKeyFailed { Callout(.warning, message: L.t("mb.shortcutTaken")) }
        }
    }

    // macOS 13–26 illustration: [ hidden ] | [ shown ] ‹ [ OmniStats ]
    private var dividerDiagram: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Badge(text: L.t("mb.example"), tint: Theme.ink3)
            HStack(alignment: .top, spacing: Theme.Space.s) {
                group(["speaker.wave.2.fill", "wifi", "moon.fill"], caption: L.t("mb.hiddenLabel")).opacity(0.4)
                Rectangle().fill(Theme.ink2).frame(width: 1.5, height: 16)
                group(["battery.75percent", "magnifyingglass"], caption: L.t("mb.shownLabel"))
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                    .frame(height: 16)
                Image(systemName: "thermometer.medium").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    .frame(height: 16)
            }
            .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.t("mb.howto"))
    }

    // macOS 27+ illustration: [ hidden apps ] ‹ [ shown · OmniStats ] (no | spacer needed)
    private var allowlistDiagram: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Badge(text: L.t("mb.example"), tint: Theme.ink3)
            HStack(alignment: .top, spacing: Theme.Space.m) {
                group(["bubble.left.and.bubble.right.fill", "paperplane.fill"], caption: L.t("mb.hiddenLabel")).opacity(0.38)
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                    .frame(height: 16)
                group(["thermometer.medium", "wifi", "battery.75percent"], caption: L.t("mb.shownLabel"))
            }
            .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.t("mb.howto27"))
    }

    private func group(_ symbols: [String], caption: String) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 7) {
                ForEach(symbols, id: \.self) { Image(systemName: $0).font(.system(size: 12)).foregroundStyle(Theme.ink) }
            }
            .frame(height: 16)
            Text(caption).font(Theme.Typo.micro).foregroundStyle(Theme.ink3)
        }
    }

    // Records the next key combination typed while Settings is focused; needs
    // no permission because it only sees this window's events.
    private func startRecording() {
        stopRecording()
        recording = true; invalidShortcut = false
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stopRecording(); return nil }   // Escape cancels
            if let hotKey = MenuBarHotKey(keyCode: event.keyCode, flags: event.modifierFlags,
                                          characters: event.charactersIgnoringModifiers) {
                store.config.menuBarHotKey = hotKey
                stopRecording()
            } else {
                invalidShortcut = true
            }
            return nil
        }
    }
    private func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil; recording = false
    }

    private func bind<T>(_ keyPath: WritableKeyPath<OmniStatsConfig, T>) -> Binding<T> {
        Binding(get: { store.config[keyPath: keyPath] }, set: { store.config[keyPath: keyPath] = $0 })
    }
}
