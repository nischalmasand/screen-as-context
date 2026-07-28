import SwiftUI
import AppKit

struct FloatingPanelView: View {
    @ObservedObject var state: AppState
    @State private var transientError: String? = nil
    @State private var transitionLabel: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            errorBanner    // shows up only when there's a daemon failure to surface
            Divider().opacity(0.4)
            projectSection
            captureSection
            intervalSection
            controlsSection
            Divider().opacity(0.4)
            previewSection
            footer
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(width: 460)
        .background(.regularMaterial)
        .tint(.accentColor)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            if state.isWatching { statusDot }
            Text("Screen as Context")
                .font(.system(size: 13.5, weight: .semibold))
                .tracking(0.2)
            Spacer()
            if state.isWatching, let t = state.lastTickAt {
                Text(t, style: .relative)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Live "now watching" indicator. Only shown when isWatching is true — the
    /// header reads cleanly without an idle gray dot when nothing's happening.
    private var statusDot: some View {
        ZStack {
            Circle()
                .fill(Color.green)
                .frame(width: 9, height: 9)
            Circle()
                .stroke(Color.green.opacity(0.45), lineWidth: 6)
                .frame(width: 9, height: 9)
                .blur(radius: 2)
        }
    }

    // MARK: - Sections

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
    }

    private var projectSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionLabel("Project")
            HStack(spacing: 6) {
                TextField("/path/to/project", text: $state.projectPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .help(state.projectPath)
                    .onChange(of: state.projectPath) { _, _ in state.persistDefaults() }
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        state.projectPath = url.path
                        state.persistDefaults()
                    }
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if !state.discoveredClaudeProjects.isEmpty {
                HStack(spacing: 4) {
                    Text("Detected Claude:")
                        .font(.caption2).foregroundStyle(.secondary)
                    ForEach(state.discoveredClaudeProjects.prefix(3), id: \.self) { dir in
                        Button((dir as NSString).lastPathComponent) {
                            state.projectPath = dir
                            state.persistDefaults()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                        .help(dir)
                    }
                }
            }
        }
        .disabled(state.isWatching || transitionLabel != nil)
    }

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionLabel("Capture target")
            Picker("", selection: $state.captureMode) {
                ForEach(CaptureMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(state.isWatching || transitionLabel != nil)
            .onChange(of: state.captureMode) { _, _ in state.persistDefaults() }

            Group {
                switch state.captureMode {
                case .activeWindow:
                    EmptyView()
                case .pinApp:
                    appPicker
                case .region:
                    regionRow
                }
            }
            .padding(.top, 10)
        }
    }

    /// Shared row chrome used by the per-mode sub-controls so they read as one
    /// visual rhythm with the segmented picker above.
    private func rowChrome<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }

    private var appPicker: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 7)
                .fill(.quaternary.opacity(0.35))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
            if state.runningAppEntries.isEmpty {
                Text("No running apps detected yet…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(state.runningAppEntries) { entry in
                            appRow(entry)
                        }
                    }
                    .padding(6)
                }
            }
            // Brief overlay while the daemon is hot-swapping to a new pin.
            if state.isSwappingPin {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(.thinMaterial)
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Switching…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(height: 140)
        .allowsHitTesting(transitionLabel == nil)
    }

    private func appRow(_ entry: AppEntry) -> some View {
        let selected = state.pinAppName == entry.name
        return Button {
            selectApp(entry)
        } label: {
            HStack(spacing: 8) {
                if let icon = entry.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "macwindow")
                        .frame(width: 16, height: 16)
                        .foregroundStyle(.secondary)
                }
                Text(entry.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected
                    ? Color.accentColor.opacity(0.18)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectApp(_ entry: AppEntry) {
        guard transitionLabel == nil else { return }
        guard entry.name != state.pinAppName else { return }   // same app, ignore
        state.pinAppName = entry.name
        state.persistDefaults()
        if state.isWatching {
            hotSwapPin()
        }
    }

    private func hotSwapPin() {
        state.isSwappingPin = true
        transitionLabel = "Switching…"
        // Clear the old preview so we don't render the previous app's last frame
        // while the new watcher is spinning up.
        state.latestPNGURL = nil
        state.lastTickAt = nil
        state.latestText = ""
        Task { @MainActor in
            do {
                // start() owns the stop-and-wait transition. Keeping that
                // lifecycle in one place prevents duplicate watchers when the
                // capture interval is long.
                try await WatcherController.shared.start(
                    project: state.projectPath,
                    intervalSeconds: state.interval,
                    pinApp: state.pinAppName.isEmpty ? nil : state.pinAppName,
                    region: nil
                )
                state.beginWatching()
                state.lastErrorMessage = nil
            } catch {
                state.lastErrorMessage = error.localizedDescription
                state.endWatching()
            }
            state.isSwappingPin = false
            transitionLabel = nil
        }
    }

    private var regionRow: some View {
        rowChrome {
            HStack(spacing: 8) {
                Image(systemName: "selection.pin.in.out")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Group {
                    if let r = state.selectedRegion {
                        Text("\(Int(r.width)) × \(Int(r.height)) @ (\(Int(r.origin.x)), \(Int(r.origin.y)))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                    } else {
                        Text("No region selected")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(state.selectedRegion == nil ? "Pick…" : "Re-pick") {
                    pickRegion()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isWatching || transitionLabel != nil)
            }
        }
    }

    private var intervalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionLabel("Interval")
                Spacer()
                Text("\(state.interval, specifier: "%.1f")s")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.tertiary.opacity(0.6), in: Capsule())
            }
            HStack(spacing: 8) {
                Text("1s").font(.caption2).foregroundStyle(.secondary)
                Slider(value: $state.interval, in: 1...30, step: 0.5)
                    .disabled(state.isWatching || transitionLabel != nil)
                    .onChange(of: state.interval) { _, _ in state.persistDefaults() }
                Text("30s").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !state.isWatching, let hint = missingRequirement {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
            }
            startStopButton
        }
    }

    @ViewBuilder
    private var startStopButton: some View {
        if let transitionLabel {
            Button(action: {}) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(transitionLabel).fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(true)
        } else if state.isWatching {
            Button(action: stop) {
                Label("Stop", systemImage: "stop.fill")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.return)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.red)
        } else {
            Button(action: start) {
                Label("Start watching", systemImage: "play.fill")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.return)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canStart)
        }
    }

    private var canStart: Bool { missingRequirement == nil }

    /// nil when ready; a human-readable message naming the missing piece otherwise.
    private var missingRequirement: String? {
        if state.projectPath.isEmpty { return "Pick a project folder to start" }
        switch state.captureMode {
        case .activeWindow: return nil
        case .pinApp:       return state.pinAppName.isEmpty ? "Pick an app to pin to" : nil
        case .region:       return state.selectedRegion == nil ? "Pick a region first" : nil
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionLabel("Live preview")
                Spacer()
                if state.isWatching, let url = state.latestPNGURL {
                    Button("Open PNG") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.link).font(.caption2)
                }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary.opacity(0.5))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 0.5))
                if let url = state.latestPNGURL,
                   let data = try? Data(contentsOf: url),
                   let img = NSImage(data: data) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .id(state.lastTickAt)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Text(state.isWatching ? "Waiting for first capture…" : "Not watching")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 140)

            if !state.latestText.isEmpty && state.isWatching {
                ScrollView {
                    Text(state.latestText)
                        .font(.system(size: 10, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(height: 80)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5))
            }
        }
    }

    /// Prominent red banner shown above all sections when the watcher failed.
    /// Includes a Dismiss to clear once the user has read it.
    @ViewBuilder
    private var errorBanner: some View {
        if let err = (transientError ?? state.lastErrorMessage), !err.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Watcher problem").font(.caption.weight(.semibold)).foregroundStyle(.red)
                    Text(err)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.85))
                        .textSelection(.enabled)
                        .lineLimit(6)
                    if !SetupManager.isScreenRecordingPermissionLikelyGranted() {
                        Button("Open Screen Recording Settings") {
                            SetupManager.openScreenRecordingSettings()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                }
                Spacer()
                Button("Dismiss") {
                    transientError = nil
                    state.lastErrorMessage = nil
                }
                .buttonStyle(.link)
                .font(.caption2)
            }
            .padding(10)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.35), lineWidth: 0.5))
        }
    }

    private var footer: some View {
        HStack {
            if state.hookInstalled {
                Label("Claude hook installed", systemImage: "checkmark.seal.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else {
                Button {
                    do { try HookInstaller.install(); state.refreshHookStatus() }
                    catch { transientError = error.localizedDescription }
                } label: {
                    Label("Install Claude hook", systemImage: "plus.app")
                        .font(.caption)
                }
                .buttonStyle(.link)
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.link)
                .font(.caption2)
        }
    }

    // MARK: - actions

    private func pickRegion() {
        RegionPicker.pick { rect in
            if let r = rect {
                Task { @MainActor in
                    state.selectedRegion = r
                    state.persistDefaults()
                }
            }
        }
    }

    private func start() {
        // Reset preview state so we never carry a stale frame across runs.
        state.latestPNGURL = nil
        state.lastTickAt = nil
        state.latestText = ""
        state.lastErrorMessage = nil
        transientError = nil

        transitionLabel = "Starting…"
        Task { @MainActor in
          do {
            let pin = state.captureMode == .pinApp ? state.pinAppName : nil
            let region = state.captureMode == .region ? state.selectedRegion : nil
            try await WatcherController.shared.start(
                project: state.projectPath,
                intervalSeconds: state.interval,
                pinApp: pin,
                region: region
            )
            state.beginWatching()
          } catch {
            // start() throws if the post-spawn healthcheck failed. The message
            // includes the daemon.log tail with the actual cause.
            state.endWatching()
            transientError = error.localizedDescription
            state.lastErrorMessage = error.localizedDescription
          }
          transitionLabel = nil
        }
    }

    private func stop() {
        transitionLabel = "Stopping…"
        Task { @MainActor in
          do {
            try await WatcherController.shared.stop()
            state.endWatching()
          } catch {
            state.lastErrorMessage = error.localizedDescription
            transientError = error.localizedDescription
          }
            transitionLabel = nil
        }
    }
}
