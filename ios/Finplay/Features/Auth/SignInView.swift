import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var model

    private enum Mode: String, CaseIterable, Identifiable { case password = "Password", quick = "Quick Connect"; var id: String { rawValue } }
    private enum Field { case server, username, password }

    @State private var server = UserDefaults.standard.string(forKey: "lastServer") ?? ""
    @State private var username = ""
    @State private var password = ""
    @State private var mode: Mode = .password
    @State private var users: [JellyfinClient.PublicUser] = []
    @State private var checkedServer = ""
    @State private var error = ""
    @State private var busy = false
    @State private var code = ""
    @State private var poll: Task<Void, Never>?
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                if model.accounts.addingAccount && !model.accounts.accounts.isEmpty {
                    HStack {
                        Button { model.accounts.addingAccount = false } label: { Label("Back", systemImage: "chevron.left") }
                        Spacer()
                    }
                }
                Image("Logo").resizable().scaledToFit().frame(width: 76, height: 76).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.top, 24)
                VStack(spacing: 6) {
                    Text("Finplay").font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("Your Jellyfin library, played directly.").font(.subheadline).foregroundStyle(Theme.muted)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Server").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    TextField("192.168.1.20:8096 or https://jellyfin.example.com", text: $server)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .focused($focus, equals: .server).submitLabel(.next)
                        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onSubmit { Task { await findUsers(); focus = .username } }
                }

                Picker("Sign in with", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .onChange(of: mode) { _, _ in poll?.cancel(); code = ""; error = "" }

                if mode == .password { passwordForm } else { quickForm }

                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            }
            .padding(.horizontal, 24).padding(.bottom, 40)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .task { if !server.isEmpty { await findUsers() } }
        .onDisappear { poll?.cancel() }
    }

    private var passwordForm: some View {
        VStack(spacing: 14) {
            if !users.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(users.prefix(8)) { user in
                            Button {
                                username = user.name; password = ""; focus = .password
                            } label: {
                                HStack(spacing: 8) {
                                    Text(String(user.name.prefix(1)).uppercased()).font(.footnote.weight(.bold)).frame(width: 26, height: 26).background(Theme.tile(user.name), in: Circle())
                                    Text(user.name).font(.subheadline.weight(.medium))
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(username == user.name ? AnyShapeStyle(Theme.accent.opacity(0.35)) : Theme.surface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focus, equals: .username).submitLabel(.next).onSubmit { focus = .password }
                .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            SecureField("Password", text: $password)
                .focused($focus, equals: .password).submitLabel(.go).onSubmit { Task { await signIn() } }
                .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button { Task { await signIn() } } label: {
                Text(busy ? "Connecting…" : "Connect").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).foregroundStyle(Theme.accentFg)
            }
            .disabled(busy || server.trimmingCharacters(in: .whitespaces).isEmpty || username.isEmpty)
        }
    }

    private var quickForm: some View {
        VStack(spacing: 14) {
            if code.isEmpty {
                Text("Sign in without typing a password by approving this device from another signed-in app.").font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            } else {
                Text("On a device that's already signed in, open Quick Connect and enter:").font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                Text(code).font(.system(size: 44, weight: .bold, design: .monospaced)).kerning(8)
                Text("Waiting for approval…").font(.footnote).foregroundStyle(Theme.muted)
            }
            Button { Task { await startQuickConnect() } } label: {
                Text(busy ? "Starting…" : code.isEmpty ? "Get a code" : "Get a new code").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).foregroundStyle(Theme.accentFg)
            }
            .disabled(busy || server.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func normalized() -> String? {
        do { return try JellyfinClient.normalize(server) } catch { self.error = error.localizedDescription; return nil }
    }

    private func findUsers() async {
        guard let address = try? JellyfinClient.normalize(server), address != checkedServer else { return }
        checkedServer = address
        users = await JellyfinClient.publicUsers(server: address, deviceId: model.accounts.deviceId)
    }

    private func signIn() async {
        guard let address = normalized() else { return }
        busy = true; error = ""; focus = nil
        defer { busy = false }
        do {
            let account = try await JellyfinClient.login(server: address, username: username, password: password, deviceId: model.accounts.deviceId)
            UserDefaults.standard.set(address, forKey: "lastServer")
            model.accounts.signIn(account)
        } catch { self.error = error.localizedDescription }
    }

    private func startQuickConnect() async {
        guard let address = normalized() else { return }
        poll?.cancel(); code = ""; error = ""; busy = true; focus = nil
        defer { busy = false }
        let device = model.accounts.deviceId
        do {
            let started = try await JellyfinClient.quickConnectStart(server: address, deviceId: device)
            code = started.code
            poll = Task { @MainActor in
                let deadline = Date().addingTimeInterval(600)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2.5))
                    if Task.isCancelled { return }
                    do {
                        if try await JellyfinClient.quickConnectReady(server: address, deviceId: device, secret: started.secret) {
                            let account = try await JellyfinClient.quickConnectLogin(server: address, deviceId: device, secret: started.secret)
                            UserDefaults.standard.set(address, forKey: "lastServer")
                            model.accounts.signIn(account)
                            return
                        }
                        if Date() > deadline { throw APIError(status: 0, message: "That code expired. Start again for a new one.") }
                    } catch {
                        code = ""; self.error = error.localizedDescription; return
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
