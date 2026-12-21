import SwiftUI

/// The subscription belongs to the local CLI. Only Claude Code also
/// supports an OpenRouter key here, scoped to this app.
struct ConnectionSettings: View {
    let harnesses: Harnesses
    private var router: RouterConnection { harnesses.router }
    @State private var draft = ""
    @State private var editing = false
    @State private var removing = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Harness connections").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    for kind in HarnessKind.allCases { harnesses.refresh(kind) }
                    Task { await router.refresh(reloadModels: true) }
                } label: { Image(systemName: "arrow.clockwise").frame(width: 14) }
                .controlStyle(ConnectionButton())
                .disabled(router.checking || !harnesses.busy.isEmpty)
                .accessibilityLabel("Refresh connections").help("Refresh connections")
            }
            ForEach(HarnessKind.allCases) { kind in
                row(kind)
                if kind == .claude && editing { editor }
            }
        }
        .foregroundStyle(.white.opacity(0.95))
        .task {
            for kind in HarnessKind.allCases where Date().timeIntervalSince(harnesses.native[kind]?.checked ?? .distantPast) >= 60 {
                harnesses.refresh(kind)
            }
            await router.refresh(olderThan: 10)
        }
        .onDisappear { draft = "" }
        .alert("Remove OpenRouter key from this Mac?", isPresented: $removing) {
            Button("Remove", role: .destructive) { subscription(removeKey: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Agents using the API will need a key before they can run. The key stays valid at OpenRouter.") }
    }

    private func row(_ kind: HarnessKind) -> some View {
        let api = kind == .claude && router.active
        let info = harnesses.infos[kind]
        let checking = harnesses.busy.contains(kind) || (api && router.checking)
        let ready = info?.models.isEmpty == false && info?.problem == nil && (!api || router.problem == nil)
        let status: String = {
            if kind == .claude && editing && !api { return router.checking ? "Checking key…" : "Set up API key" }
            if checking { return "Checking…" }
            guard let info else { return "Not checked" }
            if !info.installed { return "Not installed" }
            if api { return router.problem?.rawValue ?? (ready ? "Connected" : "Checking…") }
            if info.signedIn == false { return "Sign in required" }
            return ready ? "Connected" : "Unavailable"
        }()
        let setup = kind == .claude && editing && !api
        return HStack(spacing: 10) {
            HarnessLogo(kind: kind, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.name).font(.system(size: 13, weight: .medium))
                HStack(spacing: 4) {
                    Image(systemName: setup ? "key" : checking ? "clock" : ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(checking || setup ? Color.secondary : ready ? Color.mint : Color.orange)
                    Text(status).foregroundStyle(.white.opacity(0.75))
                }.font(.system(size: 11))
            }
            Spacer(minLength: 0)
            if kind == .claude {
                if api {
                    Button { edit() } label: {
                        HStack(spacing: 5) {
                            Text(router.problem == nil ? router.account?.balance ?? "API key" : "Edit key").lineLimit(1).minimumScaleFactor(0.85).monospacedDigit()
                            Image(systemName: "pencil").font(.system(size: 11))
                        }
                    }.controlStyle(ConnectionButton()).disabled(router.checking)
                        .accessibilityLabel("Edit OpenRouter key, " + router.summary)
                        .help(router.account?.details ?? "Edit OpenRouter key")
                }
                HStack(spacing: 2) {
                    Button("Subscription") { subscription() }
                        .controlStyle(ConnectionButton(selected: !api && !editing))
                        .accessibilityAddTraits(!api && !editing ? .isSelected : [])
                    Button("OpenRouter API") { edit() }
                        .controlStyle(ConnectionButton(selected: api || editing))
                        .accessibilityAddTraits(api || editing ? .isSelected : [])
                }
                .padding(2).background(.white.opacity(0.06), in: .rect(cornerRadius: 8))
                .disabled(router.checking)
            } else {
                Text("Subscription").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).padding(.trailing, 10)
            }
        }
        .frame(minHeight: 40)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SecureField(router.hasKey ? "New OpenRouter key" : "OpenRouter key", text: $draft)
                    .textFieldStyle(.plain).focused($focused)
                    .padding(.horizontal, 8).frame(height: 28)
                    .fieldBorder(focused: focused, radius: 6, ink: .white, edge: .white.opacity(0.32))
                    .background(.black.opacity(0.22), in: .rect(cornerRadius: 6))
                    .onChange(of: draft) { error = nil }
                    .onSubmit { connect() }
                    .onExitCommand { cancel() }
                Button("Cancel") { cancel() }.controlStyle(ConnectionButton())
                Button(router.checking ? "Checking…" : draft.isEmpty && router.hasKey ? "Use saved key" : router.hasKey ? "Replace" : "Connect") {
                    connect()
                }.controlStyle(ConnectionButton(selected: true)).disabled(!canConnect)
            }
            HStack {
                if let error { Text(error).foregroundStyle(.orange) }
                else { Text(router.problem?.rawValue ?? router.account?.details ?? "Saved in macOS Keychain").foregroundStyle(.white.opacity(0.72)) }
                Spacer()
                if router.hasKey {
                    Button("Remove key") { removing = true }.controlStyle(ConnectionButton()).foregroundStyle(.red)
                }
            }.font(.system(size: 11))
        }
        .font(.system(size: 12))
        .padding(.leading, 34).padding(.bottom, 4)
        .disabled(router.checking)
        .onAppear { focused = true }
    }

    private var canConnect: Bool {
        !router.checking && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (router.hasKey && !router.active && draft.isEmpty))
    }

    private func edit() { editing = true; focused = true }
    private func cancel() { draft = ""; error = nil; editing = false }
    private func subscription(removeKey: Bool = false) {
        do {
            try router.subscription(removeKey: removeKey)
            cancel()
            harnesses.refresh(.claude)
        } catch { self.error = RouterError.keychain.rawValue }
    }
    private func connect() {
        guard canConnect else { return }
        let key = draft
        Task { @MainActor in
            do {
                try await router.connect(key.isEmpty ? nil : key)
                cancel()
                if harnesses.native[.claude]?.installed != true { harnesses.refresh(.claude) }
            } catch { self.error = (error as? RouterError ?? .offline).rawValue }
        }
    }
}

struct ConnectionButton: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let light = selected ? 0.16 : 0.0
        configuration.label
            .font(.system(size: 12, weight: selected ? .medium : .regular))
            .padding(.horizontal, 8).frame(height: 25)
            .background(.white.opacity(light + (enabled && configuration.isPressed ? 0.22 : enabled && hovered ? 0.11 : 0)), in: .rect(cornerRadius: 6))
            .opacity(enabled ? 1 : 0.42)
            .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}
