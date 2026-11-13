import SwiftUI

struct HomeView: View {
    @Environment(ComputerStore.self) private var store
    @State private var browser = LocalNetworkBrowser()
    @State private var editorDraft: EditorDraft?
    @State private var activeComputer: SavedComputer?
    @State private var showingSettings = false
    @State private var showingQuickConnect = false
    @State private var quickConnectTarget: SavedComputer?
    @Namespace private var transition

    private let columns = [GridItem(.adaptive(minimum: 156), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if store.computers.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(sortedComputers) { computer in
                                Button { activeComputer = computer } label: {
                                    ComputerCard(computer: computer, thumbnail: store.thumbnail(for: computer.id))
                                }
                                .buttonStyle(CardButtonStyle())
                                .matchedTransitionSource(id: computer.id, in: transition)
                                .contextMenu {
                                    Button("Connect", systemImage: "play.display") { activeComputer = computer }
                                    Button("Edit", systemImage: "pencil") { editorDraft = EditorDraft(computer: computer, isNew: false) }
                                    Divider()
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        withAnimation { store.delete(computer) }
                                    }
                                } preview: {
                                    ComputerCard(computer: computer, thumbnail: store.thumbnail(for: computer.id))
                                        .frame(width: 320)
                                        .padding(16)
                                }
                                .accessibilityHint(Text("Connects to the computer"))
                            }
                        }
                    }

                    if !discovered.isEmpty {
                        DiscoveredSection(services: discovered) { service in
                            editorDraft = EditorDraft(
                                computer: SavedComputer(name: service.name, host: "", bonjourName: service.name),
                                isNew: true
                            )
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .animation(.smooth, value: store.computers)
                .animation(.smooth, value: discovered)
            }
            .navigationTitle("Computers")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Quick Connect", systemImage: "bolt") { showingQuickConnect = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Computer", systemImage: "plus") {
                        editorDraft = EditorDraft(computer: SavedComputer(name: "", host: ""), isNew: true)
                    }
                }
            }
            .sheet(item: $editorDraft) { draft in
                ComputerEditor(computer: draft.computer, isNew: draft.isNew)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showingQuickConnect, onDismiss: startQuickConnect) {
                QuickConnectSheet(services: browser.services) { quickConnectTarget = $0 }
            }
            .fullScreenCover(item: $activeComputer) { computer in
                SessionView(computer: computer, store: store)
                    .navigationTransition(.zoom(sourceID: computer.id, in: transition))
            }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func startQuickConnect() {
        activeComputer = quickConnectTarget
        quickConnectTarget = nil
    }

    private var sortedComputers: [SavedComputer] {
        store.computers.sorted { lhs, rhs in
            switch (lhs.lastConnected, rhs.lastConnected) {
            case let (left?, right?): left > right
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    private var discovered: [LocalNetworkBrowser.Service] {
        let saved = Set(store.computers.flatMap { [$0.bonjourName, $0.name] }.compactMap { $0 })
        return browser.services.filter { !saved.contains($0.name) }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Computers", systemImage: "display.2")
        } description: {
            Text("Add a Mac with Screen Sharing turned on, or any computer running a VNC server.")
        } actions: {
            Button("Add Computer") {
                editorDraft = EditorDraft(computer: SavedComputer(name: "", host: ""), isNew: true)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
        .padding(.top, 60)
    }
}

private struct EditorDraft: Identifiable {
    var computer: SavedComputer
    var isNew: Bool
    var id: UUID { computer.id }
}

private struct DiscoveredSection: View {
    let services: [LocalNetworkBrowser.Service]
    let add: (LocalNetworkBrowser.Service) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("On This Network", systemImage: "wifi")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(services) { service in
                    Button { add(service) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: ComputerSymbol.name(for: service.name))
                                .font(.system(size: 20))
                                .foregroundStyle(.tint)
                                .frame(width: 40, height: 40)
                                .background(.tint.opacity(0.12), in: .circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(service.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("Screen Sharing")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "plus.circle.fill")
                                .font(.title2)
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.tint)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if service != services.last {
                        Divider().padding(.leading, 70)
                    }
                }
            }
            .background(.background.secondary, in: .rect(cornerRadius: 22))
        }
    }
}

struct ComputerCard: View {
    let computer: SavedComputer
    let thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        placeholder
                    }
                }
                .clipShape(.rect(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.18), radius: 10, y: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(computer.name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if computer.viewOnly {
                        Image(systemName: "eye")
                    }
                    if computer.bonjourName != nil, computer.host.isEmpty {
                        Image(systemName: "wifi")
                        Text("Local Network")
                    } else {
                        Text(computer.address)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var placeholder: some View {
        LinearGradient(
            colors: [Color(red: 0.24, green: 0.48, blue: 1.0), Color(red: 0.45, green: 0.27, blue: 0.95)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: ComputerSymbol.name(for: computer.name))
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.white.opacity(0.92))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
        }
    }
}

enum ComputerSymbol {
    /// A guess from the name, which is usually the computer's own (e.g. "Maria's MacBook Air").
    static func name(for computerName: String) -> String {
        let name = computerName.lowercased()
        if name.contains("macbook") { return "laptopcomputer" }
        if name.contains("mac mini") { return "macmini" }
        if name.contains("mac studio") { return "macstudio" }
        if name.contains("mac pro") { return "macpro.gen3" }
        if name.contains("imac") { return "desktopcomputer" }
        if name.contains("raspberry") || name.contains("pi") && name.count < 12 { return "cpu" }
        if name.contains("windows") || name.contains("pc") { return "pc" }
        if name.contains("server") || name.contains("linux") || name.contains("ubuntu") { return "server.rack" }
        return "desktopcomputer"
    }
}

/// Shrinks slightly while pressed, like the cards in Apple's own apps.
private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
