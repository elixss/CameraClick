// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

enum ClickAction: Int, CaseIterable, Identifiable {
    case none, actionButton, flashlight, silentMode, camera

    var id: Int { rawValue }
    var native: CCAction { CCAction(rawValue: rawValue)! }

    var title: LocalizedStringKey {
        switch self {
        case .none: return "Nothing"
        case .actionButton: return "Action Button"
        case .flashlight: return "Flashlight"
        case .silentMode: return "Silent Mode"
        case .camera: return "Camera Control"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "minus.circle"
        case .actionButton: return "button.horizontal.top.press"
        case .flashlight: return "flashlight.on.fill"
        case .silentMode: return "bell.slash.fill"
        case .camera: return "camera"
        }
    }
}

struct ContentView: View {
    @AppStorage("click.1") private var one = ClickAction.actionButton
    @AppStorage("click.2") private var two = ClickAction.none
    @AppStorage("click.3") private var three = ClickAction.none
    @AppStorage("click.active") private var activeChoice = ""
    @State private var busy = false
    @State private var active = cc_active()
    @State private var needsRestart = cc_needs_restart()
    @State private var buttonPresent = cc_button_present()
    @State private var buttonScreen = cc_button_changed() ? ButtonChange(on: true, saved: true)
        : cc_demo() && ProcessInfo.processInfo.arguments.contains("demo-open") ? ButtonChange(on: true) : nil
    @State private var message: String?

    private let supported = cc_supported()
    private var choice: String { "\(one.rawValue)\(two.rawValue)\(three.rawValue)" }
    private var changed: Bool { active && choice != activeChoice }
    private var wantsButton: Bool { [one, two, three].contains(.actionButton) }
    /// iPhone Duo without the setting: SpringBoard has no Action Button to press.
    private var buttonMissing: Bool { wantsButton && cc_button_optional() && !buttonPresent }
    private var empty: Bool { one == .none && two == .none && three == .none }

    var body: some View {
        NavigationStack {
            Form {
                if cc_demo() {
                    Section { Label("Preview: nothing on this iPhone is changed.", systemImage: "eye") }
                }
                Section {
                    picker("One click", $one)
                    picker("Two clicks", $two)
                    picker("Three clicks", $three)
                } header: {
                    Text("Camera Control")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if wantsButton {
                            Text("Action Button runs what you chose in Settings under Action Button, for example a shortcut.")
                        }
                        if [one, two, three].contains(.camera) {
                            Text("Camera Control opens the app you chose in Settings under Camera, Camera Control. The number of clicks set there does not matter.")
                        }
                        Text("While CameraClick is active, iOS opens nothing by itself when you click.")
                        if two != .none || three != .none {
                            Text("With more than one click assigned, a single click acts after a short wait.")
                        }
                    }
                }
                .disabled(busy)

                if cc_button_optional() { buttonSection }

                Section {
                    Button(action: activate) {
                        HStack {
                            Text(buttonTitle).fontWeight(.semibold)
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(busy || !supported || needsRestart || empty || (active && !changed))
                    if active {
                        Button("Turn off", role: .destructive, action: deactivate).disabled(busy)
                    }
                } footer: {
                    Text(status)
                }

                Section {
                    NavigationLink("Log") { LogView() }
                }
            }
            .navigationTitle("CameraClick")
            .fullScreenCover(item: $buttonScreen) { ButtonChangeView(change: $0) }
            .alert("CameraClick", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private var buttonSection: some View {
        Section {
            LabeledContent("Setting", value: buttonPresent ? String(localized: "On") : String(localized: "Off"))
            Button(buttonPresent ? "Turn Action Button off" : "Turn Action Button on") { buttonScreen = .init(on: !buttonPresent) }
                .disabled(busy || !supported || needsRestart)
        } header: {
            Text("Action Button on iPhone Duo")
        } footer: {
            Text("iPhone Duo has no Action Button, but iOS includes everything for it. CameraClick needs this setting for the Action Button choice.")
        }
    }

    private func picker(_ title: LocalizedStringKey, _ value: Binding<ClickAction>) -> some View {
        Picker(title, selection: value) {
            ForEach(ClickAction.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
        }
    }

    private var buttonTitle: LocalizedStringKey {
        if busy { return "Working…" }
        if needsRestart { return "Restart required" }
        if changed { return "Apply changes" }
        return active ? "Active until restart" : "Activate"
    }

    private var status: LocalizedStringKey {
        if !supported { return "Only iPhone 17 Pro Max with iOS 27.2.1 (24B156) and iPhone Duo with iOS 27.2.1 (24B91034) are supported." }
        if needsRestart { return "The last attempt failed. Restart the iPhone before you try again." }
        if buttonMissing { return "The Action Button has to be turned on first. CameraClick explains the step before anything happens." }
        if busy && !cc_connected() { return "Keep CameraClick open. In the first three minutes after a restart it waits before it starts." }
        if active { return "Works until you restart the iPhone, also with CameraClick closed." }
        return "Activating runs Terminus, a kernel exploit. The iPhone may freeze and restart. First close every other app that uses a kernel exploit or changes SpringBoard."
    }

    private func activate() {
        if buttonMissing { buttonScreen = .init(on: true); return }
        let (a, b, c, wanted) = (one.native, two.native, three.native, choice)
        run { cc_activate(a, b, c) } done: { activeChoice = wanted }
    }

    private func deactivate() { run { cc_deactivate() } done: { activeChoice = "" } }

    private func run(_ work: @escaping @Sendable () -> String?, done: @escaping @MainActor () -> Void) {
        guard !busy else { return }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        Task.detached(priority: .userInitiated) {
            let failure = work()
            await MainActor.run {
                UIApplication.shared.isIdleTimerDisabled = false
                busy = false
                active = cc_active()
                needsRestart = cc_needs_restart()
                if let failure { message = NSLocalizedString(failure, comment: "") } else { done() }
            }
        }
    }
}

struct LogView: View {
    @State private var text = app_log_text()
    var body: some View {
        ScrollView {
            Text(text).font(.caption2.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Log")
        .toolbar { ShareLink(item: app_log_file()) }
        .task { while !Task.isCancelled { text = app_log_text(); try? await Task.sleep(for: .seconds(1)) } }
    }
}
