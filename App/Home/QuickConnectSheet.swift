import SwiftUI

/// Connects to an address once, without saving the computer.
struct QuickConnectSheet: View {
    let services: [LocalNetworkBrowser.Service]
    let connect: (SavedComputer) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("mac.local"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($isAddressFocused)
                        .onSubmit(connectToAddress)
                } footer: {
                    Text("Connects once without saving the computer. To use another port, add it after a colon, as in mac.local:5901.")
                }

                if !services.isEmpty {
                    Section("On This Network") {
                        ForEach(services) { service in
                            Button {
                                finish(with: SavedComputer(name: service.name, host: "", bonjourName: service.name))
                            } label: {
                                Label(service.name, systemImage: ComputerSymbol.name(for: service.name))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Quick Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", systemImage: "checkmark", action: connectToAddress)
                        .disabled(target == nil)
                }
            }
            .onAppear { isAddressFocused = true }
        }
        .presentationDetents([.medium, .large])
    }

    /// Reads "host" or "host:port". An IPv6 address has more colons and keeps the default port.
    private var target: (host: String, port: Int)? {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return (trimmed, 5900) }
        guard !parts[0].isEmpty, let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
        return (String(parts[0]), port)
    }

    private func connectToAddress() {
        guard let target else { return }
        finish(with: SavedComputer(name: target.host, host: target.host, port: target.port))
    }

    private func finish(with computer: SavedComputer) {
        connect(computer)
        dismiss()
    }
}
