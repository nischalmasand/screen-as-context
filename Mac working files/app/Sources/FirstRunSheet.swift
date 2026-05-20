import SwiftUI
import AppKit

/// Modal first-run setup sheet. Runs three steps in order:
///   1. Python runtime  (creates ~/.screen-as-context/venv + pyobjc)
///   2. Claude hook     (writes ~/.claude/hooks/screen-as-context.sh + settings.json merge)
///   3. Screen Recording permission (opens System Settings; user grants manually)
struct FirstRunSheet: View {
    @ObservedObject var state: AppState
    var onClose: () -> Void

    @State private var phase: Phase = .welcome
    @State private var venvStatus: SetupManager.StepStatus = .pending
    @State private var hookStatus: SetupManager.StepStatus = .pending
    @State private var permStatus: SetupManager.StepStatus = .pending
    @State private var logLines: [String] = []
    @State private var permissionPolled: Bool = false

    enum Phase { case welcome, running, done }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch phase {
            case .welcome: welcomeView
            case .running: runningView
            case .done:    doneView
            }
        }
        .frame(width: 520, height: 480)
        .background(.regularMaterial)
    }

    // MARK: Welcome

    private var welcomeView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "eye.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Screen as Context")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Quick setup, about 30 seconds.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("A few things to get ready before your screen can flow into Claude Code:")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                stepRow(num: 1, title: "Set up screen reading",
                        detail: "Installs the tools this app uses to capture your screen and read text from it.")
                stepRow(num: 2, title: "Connect to Claude Code",
                        detail: "Adds a small connector so your prompts automatically include what's on your screen.")
                stepRow(num: 3, title: "Allow screen access",
                        detail: "macOS will ask for permission to record your screen. You'll only do this once.")
            }
            Spacer()
            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.link)
                Spacer()
                Button("Run setup") {
                    phase = .running
                    startSetup()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return)
            }
        }
        .padding(24)
    }

    private func stepRow(num: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(num)")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18, height: 18)
                .background(.tint.opacity(0.18), in: Circle())
                .overlay(Circle().strokeBorder(.tint.opacity(0.4), lineWidth: 0.5))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Running

    private var runningView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Setting things up…")
                .font(.system(size: 16, weight: .semibold))
            statusRow(num: 1, label: "Screen reading",  status: venvStatus)
            statusRow(num: 2, label: "Claude Code connector",     status: hookStatus)
            statusRow(num: 3, label: "Screen access permission", status: permStatus)
            if !logLines.isEmpty {
                logView
            }
            Spacer()
            footerControls
        }
        .padding(24)
    }

    private func statusRow(num: Int, label: String, status: SetupManager.StepStatus) -> some View {
        HStack(spacing: 10) {
            statusIcon(status)
            Text(label).font(.system(size: 13, weight: .medium))
            Spacer()
            statusBadge(status)
        }
    }

    @ViewBuilder
    private func statusIcon(_ status: SetupManager.StepStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle.dashed").foregroundStyle(.tertiary).frame(width: 18, height: 18)
        case .running:
            ProgressView().controlSize(.small).frame(width: 18, height: 18)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).frame(width: 18, height: 18)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).frame(width: 18, height: 18)
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: SetupManager.StepStatus) -> some View {
        switch status {
        case .pending: Text("Waiting").font(.caption2).foregroundStyle(.secondary)
        case .running: Text("Running…").font(.caption2).foregroundStyle(.secondary)
        case .done:    Text("Done").font(.caption2).foregroundStyle(.green)
        case .failed(let why):
            Text(why).font(.caption2).foregroundStyle(.red).lineLimit(1).help(why)
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(logLines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding(8)
            }
            .frame(height: 140)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5))
            .onChange(of: logLines.count) { _, n in
                proxy.scrollTo(n - 1, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private var footerControls: some View {
        HStack {
            Spacer()
            if case .running = permStatus {
                Button("I granted it — continue") { pollPermissionAndAdvance() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return)
            }
        }
    }

    // MARK: Done

    private var doneView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.green)
                Text("You're all set")
                    .font(.system(size: 17, weight: .semibold))
            }
            Text("Pick a project, choose what to capture, and click Start watching. From now on, whatever's on your screen flows into Claude — no screenshots needed.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Spacer()
            HStack {
                Spacer()
                Button("Get started") {
                    SetupManager.hasCompletedFirstRun = true
                    state.refreshHookStatus()
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return)
            }
        }
        .padding(24)
    }

    // MARK: Orchestration

    private func startSetup() {
        // Step 1: venv
        venvStatus = .running
        SetupManager.bootstrapVenv(onLine: { line in
            Task { @MainActor in
                logLines.append(line)
                if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
            }
        }, completion: { errOrNil in
            Task { @MainActor in
                if let err = errOrNil {
                    venvStatus = .failed(err)
                    return
                }
                venvStatus = .done
                installHookStep()
            }
        })
    }

    private func installHookStep() {
        hookStatus = .running
        do {
            try SetupManager.installHook()
            hookStatus = .done
            checkPermissionStep()
        } catch {
            hookStatus = .failed(error.localizedDescription)
        }
    }

    private func checkPermissionStep() {
        if SetupManager.isScreenRecordingPermissionLikelyGranted() {
            permStatus = .done
            phase = .done
            return
        }
        // Open settings and wait for the user.
        permStatus = .running
        SetupManager.openScreenRecordingSettings()
    }

    private func pollPermissionAndAdvance() {
        if SetupManager.isScreenRecordingPermissionLikelyGranted() {
            permStatus = .done
            phase = .done
        } else {
            permStatus = .failed("Still not granted — try toggling ScreenAsContext in Settings then click here again")
            // re-arm running state so user can retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                permStatus = .running
            }
        }
    }
}
