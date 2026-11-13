import RFBKit
import SwiftUI

struct SessionView: View {
    @State private var controller: SessionController
    @State private var toolbarExpanded = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppLock.self) private var lock
    @Namespace private var glassNamespace
    private let thumbnail: UIImage?

    init(computer: SavedComputer, store: ComputerStore) {
        _controller = State(initialValue: SessionController(computer: computer, store: store))
        thumbnail = store.thumbnail(for: computer.id)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if controller.phase != .connected {
                SessionBackdrop(thumbnail: thumbnail)
                    .transition(.opacity)
            }

            if let session = controller.session, controller.info != nil {
                RemoteScreen(
                    controller: controller,
                    framebuffer: session.framebuffer,
                    inputMode: controller.inputMode,
                    viewOnly: controller.viewOnly,
                    isKeyboardVisible: controller.isKeyboardVisible,
                    latchedModifiers: controller.latchedModifiers,
                    cursor: controller.cursor,
                    showsArrow: controller.showsArrow
                )
                .ignoresSafeArea()
                .opacity(controller.phase == .connected ? 1 : 0.25)
            }

            switch controller.phase {
            case .connecting where controller.credentialRequest == nil:
                ConnectingCard(name: controller.computer.name, address: controller.computer.address) {
                    controller.close()
                }
                .transition(.blurReplace)
            case .failed(let message):
                FailureCard(message: message, retry: controller.connect, close: controller.close)
                    .transition(.blurReplace)
            default:
                EmptyView()
            }
        }
        .overlay(alignment: .bottom) {
            if controller.phase == .connected, !controller.isKeyboardVisible {
                toolbar
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .top) {
            if let notice = controller.notice {
                Text(notice)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay {
            if lock.isLocked {
                LockScreen()
            }
        }
        .animation(.smooth(duration: 0.3), value: controller.phase)
        .animation(.smooth(duration: 0.3), value: controller.notice)
        .animation(.smooth(duration: 0.25), value: controller.isKeyboardVisible)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .preferredColorScheme(.dark)
        .sheet(isPresented: credentialsSheetBinding) {
            if let request = controller.credentialRequest {
                CredentialsSheet(
                    computerName: controller.computer.name,
                    request: request,
                    isChecking: controller.isCheckingCredentials,
                    username: controller.credentialDefaults.username,
                    password: controller.credentialDefaults.password,
                    submit: controller.submitCredentials,
                    cancel: controller.close
                )
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            controller.connect()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            controller.scenePhaseChanged(to: phase)
        }
        .onChange(of: controller.phase) { _, phase in
            if phase == .closed {
                dismiss()
            }
        }
    }

    private var credentialsSheetBinding: Binding<Bool> {
        Binding {
            controller.credentialRequest != nil
        } set: { isPresented in
            if !isPresented, controller.credentialRequest != nil {
                controller.close()
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if toolbarExpanded {
                    Button("Disconnect", systemImage: "xmark", action: controller.close)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 48, height: 48)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .glassEffectID("close", in: glassNamespace)

                    HStack(spacing: 2) {
                        if !controller.viewOnly {
                            ToolbarIcon(title: "Keyboard", systemImage: "keyboard") {
                                controller.isKeyboardVisible = true
                            }
                            ToolbarIcon(
                                title: controller.inputMode == .touch ? "Touch Mode" : "Trackpad Mode",
                                systemImage: controller.inputMode == .touch ? "hand.tap" : "cursorarrow.motionlines"
                            ) {
                                controller.inputMode = controller.inputMode == .touch ? .trackpad : .touch
                                controller.show(controller.inputMode == .touch
                                    ? String(localized: "Touch mode: tap where you want to click")
                                    : String(localized: "Trackpad mode: drag to move the pointer"))
                            }
                            shortcutsMenu
                            clipboardMenu
                        }
                        moreMenu
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 48)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("tools", in: glassNamespace)
                }

                Button(toolbarExpanded ? "Hide Toolbar" : "Show Toolbar", systemImage: toolbarExpanded ? "chevron.down" : "chevron.up") {
                    withAnimation(.bouncy(duration: 0.35)) { toolbarExpanded.toggle() }
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: toolbarExpanded ? 48 : 40, height: toolbarExpanded ? 48 : 40)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("toggle", in: glassNamespace)
            }
        }
        .tint(.white)
    }

    private var shortcutsMenu: some View {
        Menu {
            ForEach(Shortcut.all(for: controller.flavor)) { shortcut in
                Button {
                    controller.pressKey(shortcut.keysym, modifiers: shortcut.modifiers)
                } label: {
                    Label {
                        Text(shortcut.title)
                    } icon: {
                        Image(systemName: shortcut.systemImage)
                    }
                    Text(verbatim: shortcut.keys)
                }
            }
        } label: {
            ToolbarIconLabel(title: "Shortcuts", systemImage: "command")
        }
        .menuOrder(.fixed)
    }

    private var clipboardMenu: some View {
        Menu {
            // PasteButton reads the clipboard without the system's "Allow Paste" prompt.
            PasteButton(payloadType: String.self) { [controller] strings in
                Task { @MainActor in controller.pasteByTyping(strings.joined(separator: "\n")) }
            }
            if !controller.isMac {
                Button("Send to Remote Clipboard", systemImage: "arrow.up.doc.on.clipboard", action: controller.sendClipboard)
            }
        } label: {
            ToolbarIconLabel(title: "Clipboard", systemImage: "doc.on.clipboard")
        }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button("Fit to Screen", systemImage: "arrow.down.right.and.arrow.up.left") { controller.screen?.zoomToFit() }
                Button("Fill Screen", systemImage: "arrow.up.left.and.arrow.down.right") { controller.screen?.zoomToFill() }
            }
            Section {
                Toggle(isOn: $controller.viewOnly) {
                    Label("View Only", systemImage: "eye")
                }
                Button("Reconnect", systemImage: "arrow.clockwise", action: controller.connect)
            }
            if let info = controller.info {
                Section(info.name) {
                    Text(verbatim: "\(info.width) × \(info.height) · \(info.protocolVersion)")
                }
            }
        } label: {
            ToolbarIconLabel(title: "More", systemImage: "ellipsis")
        }
    }
}

private struct ToolbarIcon: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ToolbarIconLabel(title: title, systemImage: systemImage)
        }
        .buttonStyle(.plain)
    }
}

private struct ToolbarIconLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .medium))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

// MARK: Cards

/// Behind the connecting and error cards: the last screenshot of this computer, blurred,
/// or a dark gradient the first time.
private struct SessionBackdrop: View {
    let thumbnail: UIImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 40)
                    .overlay(Color.black.opacity(0.45))
            } else {
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        [0, 0], [0.5, 0], [1, 0],
                        [0, 0.5], [0.6, 0.45], [1, 0.5],
                        [0, 1], [0.5, 1], [1, 1],
                    ],
                    colors: [
                        Color(red: 0.05, green: 0.07, blue: 0.20), Color(red: 0.09, green: 0.10, blue: 0.32), Color(red: 0.16, green: 0.08, blue: 0.30),
                        Color(red: 0.04, green: 0.10, blue: 0.28), Color(red: 0.12, green: 0.20, blue: 0.55), Color(red: 0.20, green: 0.10, blue: 0.42),
                        .black, Color(red: 0.03, green: 0.05, blue: 0.16), .black,
                    ]
                )
            }
        }
        .ignoresSafeArea()
    }
}

private struct ConnectingCard: View {
    let name: String
    let address: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
            VStack(spacing: 6) {
                Text("Connecting to \(name)")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(address)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Button("Cancel", action: cancel)
                .buttonStyle(.glass)
                .controlSize(.large)
        }
        .padding(.vertical, 32)
        .padding(.horizontal, 36)
        .glassEffect(.regular, in: .rect(cornerRadius: 34))
        .padding(24)
    }
}

private struct FailureCard: View {
    let message: String
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "network.slash")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse, options: .repeat(2))
            VStack(spacing: 8) {
                Text("Couldn’t Connect")
                    .font(.title3.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button("Close", action: close)
                    .buttonStyle(.glass)
                Button("Try Again", action: retry)
                    .buttonStyle(.glassProminent)
            }
            .controlSize(.large)
        }
        .padding(.vertical, 30)
        .padding(.horizontal, 28)
        .frame(maxWidth: 380)
        .glassEffect(.regular, in: .rect(cornerRadius: 34))
        .padding(24)
    }
}

// MARK: Credentials

private struct CredentialsSheet: View {
    let computerName: String
    let request: SessionController.CredentialRequest
    let isChecking: Bool
    @State var username: String
    @State var password: String
    let submit: (String, String, Bool) -> Void
    let cancel: () -> Void

    @State private var remember = true
    @FocusState private var focusedField: Field?

    private enum Field {
        case username, password
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "lock.display")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.tint)
                            .symbolRenderingMode(.hierarchical)
                        Text(request.kind == .usernameAndPassword ? "Log In to This Mac" : "This Computer Needs a Password")
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section {
                    if request.kind == .usernameAndPassword {
                        TextField("User Name", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .username)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .password }
                    }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focusedField, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(connect)
                } footer: {
                    if request.rejected {
                        Label(
                            request.kind == .usernameAndPassword ? "The user name or password is incorrect." : "The password is incorrect.",
                            systemImage: "exclamationmark.circle.fill"
                        )
                        .foregroundStyle(.red)
                    } else if request.kind == .usernameAndPassword {
                        Text("Use the name and password of a user account on the Mac.")
                    } else {
                        Text("Enter the VNC password set on the computer.")
                    }
                }

                Section {
                    Toggle("Remember Password", isOn: $remember)
                }
            }
            .disabled(isChecking)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle(computerName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel, action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isChecking {
                        ProgressView()
                    } else {
                        Button("Connect", systemImage: "checkmark", action: connect)
                            .disabled(!canConnect)
                    }
                }
            }
            .onChange(of: request.attempt) {
                password = ""
                Task {
                    // The form is re-enabled in this same update; focus only sticks after it.
                    try? await Task.sleep(for: .milliseconds(150))
                    focusedField = .password
                }
            }
            .onAppear {
                focusedField = request.kind == .usernameAndPassword && username.isEmpty ? .username : .password
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }

    private var canConnect: Bool {
        !password.isEmpty && (request.kind == .password || !username.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func connect() {
        guard canConnect else { return }
        submit(username.trimmingCharacters(in: .whitespaces), password, remember)
    }
}
