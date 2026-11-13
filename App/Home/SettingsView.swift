import SwiftUI

struct SettingsView: View {
    @Environment(AppLock.self) private var lock
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var lock = lock
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $lock.isEnabled) {
                        Label("Require \(lock.biometryName)", systemImage: "faceid")
                    }
                    .disabled(!lock.isAvailable)
                } footer: {
                    if lock.isAvailable {
                        Text("FastScreen asks for it whenever you return to the app.")
                    } else {
                        Text("Set a passcode on this iPhone to lock FastScreen.")
                    }
                }

                Section {
                    Link(destination: URL(string: "https://support.apple.com/guide/mac-help/mh11848/mac")!) {
                        Label("Turn On Screen Sharing on a Mac", systemImage: "questionmark.circle")
                    }
                } footer: {
                    Text("On the Mac, open System Settings › General › Sharing and turn on Screen Sharing. Then log in here with a user account from that Mac.")
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}

struct LockScreen: View {
    @Environment(AppLock.self) private var lock

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(.tint)
                Text("FastScreen Is Locked")
                    .font(.title2.weight(.semibold))
                Button("Unlock with \(lock.biometryName)") {
                    Task { await lock.unlock() }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            }
        }
        .task { await lock.unlock() }
    }
}
