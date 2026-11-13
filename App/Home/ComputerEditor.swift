import RFBKit
import SwiftUI

struct ComputerEditor: View {
    @Environment(ComputerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var computer: SavedComputer
    @State private var password: String
    @State private var confirmingDelete = false
    private let isNew: Bool

    init(computer: SavedComputer, isNew: Bool) {
        _computer = State(initialValue: computer)
        _password = State(initialValue: isNew ? "" : PasswordVault.password(for: computer.id) ?? "")
        self.isNew = isNew
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name") {
                        TextField("Name", text: $computer.name, prompt: Text("My Mac"))
                            .textInputAutocapitalization(.words)
                            .multilineTextAlignment(.trailing)
                    }
                    if let bonjourName = computer.bonjourName, computer.host.isEmpty {
                        LabeledContent("Address") {
                            Label(bonjourName, systemImage: "wifi")
                                .labelStyle(.titleAndIcon)
                                .lineLimit(1)
                        }
                        Button("Use a Manual Address") {
                            computer.bonjourName = nil
                        }
                    } else {
                        LabeledContent("Address") {
                            TextField("Address", text: $computer.host, prompt: Text("mac.local"))
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Port") {
                            TextField("Port", value: $computer.port, format: .number.grouping(.never))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } header: {
                    Text("Computer")
                } footer: {
                    if computer.bonjourName == nil || !computer.host.isEmpty {
                        Text("The computer’s network name, like mac.local, or its IP address.")
                    }
                }

                Section {
                    LabeledContent("User Name") {
                        TextField("User Name", text: $computer.username, prompt: Text("Optional"))
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Password") {
                        SecureField("Password", text: $password, prompt: Text("Ask Every Time"))
                            .textContentType(.password)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Login")
                } footer: {
                    Text("For a Mac, use the name and password of a user account on it. Other VNC servers only need their own password.")
                }

                Section {
                    Picker(selection: $computer.quality) {
                        Text("Automatic").tag(StreamQuality.balanced)
                        Text("Best").tag(StreamQuality.lossless)
                        Text("Data Saver").tag(StreamQuality.low)
                    } label: {
                        Label("Quality", systemImage: "sparkles.tv")
                    }
                    Picker(selection: $computer.inputMode) {
                        Text("Touch").tag(InputMode.touch)
                        Text("Trackpad").tag(InputMode.trackpad)
                    } label: {
                        Label("Control", systemImage: "hand.tap")
                    }
                    Toggle(isOn: $computer.viewOnly) {
                        Label("View Only", systemImage: "eye")
                    }
                } header: {
                    Text("Session")
                } footer: {
                    Text(qualityFooter)
                }

                if !isNew {
                    Section {
                        Button("Delete Computer", role: .destructive) {
                            confirmingDelete = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(isNew ? "New Computer" : "Edit Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark", action: save)
                        .disabled(!draftIsValid)
                }
            }
            .confirmationDialog("Delete \(computer.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Computer", role: .destructive) {
                    store.delete(computer)
                    dismiss()
                }
            } message: {
                Text("Its saved password is removed too.")
            }
        }
    }

    private var qualityFooter: LocalizedStringKey {
        switch computer.quality {
        case .balanced: "Sharp text with compressed photos when the server supports it."
        case .lossless: "Every pixel exactly as on the computer. Best on a fast network."
        case .low: "Fewer colors and stronger compression, for slow or metered connections."
        }
    }

    private var draftIsValid: Bool {
        var draft = computer
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty {
            draft.name = draft.host
        }
        return draft.isValid
    }

    private func save() {
        computer.host = computer.host.trimmingCharacters(in: .whitespaces)
        computer.name = computer.name.trimmingCharacters(in: .whitespaces)
        if computer.name.isEmpty {
            computer.name = computer.host
        }
        store.save(computer)
        PasswordVault.setPassword(password, for: computer.id)
        dismiss()
    }
}
