// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct ButtonChange: Identifiable {
    let on: Bool
    /// Written during this boot, before this app was opened again: only the restart is missing.
    var saved = false
    var id: Bool { on }
}

/// Explains the change of the MobileGestalt cache, makes it and restarts the iPhone. Once the change is saved there is
/// no way out of this screen but the restart.
struct ButtonChangeView: View {
    enum Step { case explain, working, restarting, byHand }

    let change: ButtonChange
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step
    @State private var failure: String?

    init(change: ButtonChange) {
        self.change = change
        _step = State(initialValue: change.saved ? .byHand : .explain)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    if step == .explain { explanation }
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 12)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            buttons.padding(.horizontal, 28).padding(.vertical, 10).frame(maxWidth: 560)
        }
        .background(Color(.systemBackground))
        .interactiveDismissDisabled()
        .alert("CameraClick", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Group {
                switch step {
                case .explain: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .working, .restarting: ProgressView().controlSize(.extraLarge)
                case .byHand: Image(systemName: "power.circle.fill").foregroundStyle(.red)
                }
            }
            .font(.system(size: 46))
            .frame(height: 56)
            Text(title).font(.title.bold()).multilineTextAlignment(.center)
            Text(lead).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private var title: LocalizedStringKey {
        switch step {
        case .explain: return change.on ? "Turn on the Action Button" : "Turn off the Action Button"
        case .working: return "Making the change…"
        case .restarting: return "Restarting…"
        case .byHand: return "Restart the iPhone now"
        }
    }

    private var lead: LocalizedStringKey {
        switch step {
        case .explain:
            return change.on
                ? "iPhone Duo has no Action Button, but iOS includes everything for it. Camera Control can use it once it is turned on."
                : "CameraClick takes its entry out again. iOS then treats this iPhone as one without an Action Button."
        case .working:
            return "Keep CameraClick open and don’t lock the iPhone. In the first three minutes after a restart CameraClick waits before it starts."
        case .restarting:
            return "The change is saved. The iPhone restarts by itself in a moment."
        case .byHand:
            return "The change is saved, but the iPhone did not restart by itself. Turn it off and on again now. Until then the system may run into problems, and CameraClick stays locked."
        }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 16) {
            point("doc.badge.gearshape", "What is changed",
                  change.on
                  ? "One entry in the system file MobileGestalt: “This iPhone has an Action Button”. It stays after restarts, and you can remove it here."
                  : "One entry in the system file MobileGestalt is removed. The Action Button disappears from Settings.")
            point("arrow.clockwise", "The iPhone restarts right away",
                  "CameraClick makes the change and restarts the iPhone directly afterwards. Save open work first.")
            point("exclamationmark.octagon", "The restart is part of it",
                  "Without the change and the restart there can be complications, because parts of iOS then work with different values. Whether a respring is enough has not been tested.")
            point("bolt.trianglebadge.exclamationmark", "Uses a kernel exploit",
                  "Terminus runs for this. If the iPhone freezes, wait until it restarts by itself.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func point(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if step == .explain {
            VStack(spacing: 4) {
                Button(action: start) { Text("Change and restart").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { dismiss() } label: { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderless)
            }
            .controlSize(.large)
        } else if cc_demo() && step != .working {
            Button("Close preview") { dismiss() }.controlSize(.large)
        }
    }

    private func start() {
        step = .working
        UIApplication.shared.isIdleTimerDisabled = true
        let on = change.on
        Task.detached(priority: .userInitiated) {
            let error = cc_button_set(on)
            await MainActor.run {
                if let error {
                    UIApplication.shared.isIdleTimerDisabled = false
                    failure = NSLocalizedString(error, comment: "")
                    step = .explain
                } else {
                    step = .restarting
                }
            }
            guard error == nil else { return }
            try? await Task.sleep(for: .seconds(cc_demo() ? 8 : 40))
            await MainActor.run { step = .byHand }
        }
    }
}
