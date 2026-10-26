import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var serverName = ""
    @State private var quickCode = ""
    @State private var quickMessage = ""

    var body: some View {
        @Bindable var settings = model.settings
        List {
            Section("Account") {
                if let current = model.accounts.current {
                    HStack(spacing: 12) {
                        AvatarView(account: current, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(current.username).font(.headline)
                            Text(serverName.isEmpty ? current.server : "\(serverName) · \(current.server.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""))")
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                }
                ForEach(model.accounts.accounts.filter { $0.id != model.accounts.current?.id }) { account in
                    Button { model.accounts.switchTo(account) } label: {
                        HStack(spacing: 12) {
                            AvatarView(account: account, size: 32)
                            VStack(alignment: .leading) { Text(account.username); Text(account.server).font(.caption).foregroundStyle(Theme.muted) }
                            Spacer()
                            Text("Switch").font(.footnote).foregroundStyle(Theme.accent)
                        }
                    }
                    .swipeActions { Button(role: .destructive) { model.signOut(account) } label: { Label("Remove", systemImage: "trash") } }
                }
                Button { model.accounts.addingAccount = true } label: { Label("Add account", systemImage: "person.badge.plus") }
                Button(role: .destructive) { if let current = model.accounts.current { model.signOut(current) } } label: { Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right") }
            }

            Section("More") {
                ForEach([Destination.playlists, .together], id: \.self) { destination in
                    NavigationLink(value: Route.page(destination)) { Label(destination.title, systemImage: destination.symbol) }
                }
            }

            Section("Appearance") {
                @Bindable var appearance = Appearance.shared
                ForEach(Look.allCases) { look in
                    Button { appearance.look = look } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) { Text(look.label).foregroundStyle(Theme.text); Text(look.hint).font(.caption).foregroundStyle(Theme.muted) }
                            Spacer()
                            if appearance.look == look { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                }
            }

            Section("Playback") {
                Picker("Maximum quality", selection: $settings.maxBitrateMbps) {
                    ForEach([(120, "Maximum"), (40, "40 Mbps"), (20, "20 Mbps"), (12, "12 Mbps"), (8, "8 Mbps"), (4, "4 Mbps")], id: \.0) { Text($0.1).tag($0.0) }
                }
                Toggle("Play next episode automatically", isOn: $settings.autoplayNext).tint(.green)
                Toggle("Show subtitles", isOn: $settings.subtitlesEnabled).tint(.green)
                LanguageField(title: "Audio language", value: $settings.audioLanguage)
                LanguageField(title: "Subtitle language", value: $settings.subtitleLanguage)
            }

            Section {
                if model.settings.favoriteTeam.isEmpty {
                    Text("Press and hold a team on the Hockey tab to follow it.").font(.footnote).foregroundStyle(Theme.muted)
                } else {
                    HStack { Text("Following"); Spacer(); Text(model.settings.favoriteTeam).foregroundStyle(Theme.muted) }
                    Button("Stop following", role: .destructive) { model.settings.favoriteTeam = "" }
                }
            } header: { Text("Hockey") }

            Section {
                TextField("Code from another device", text: $quickCode).keyboardType(.numberPad)
                Button("Approve") { Task { await approve() } }.disabled(quickCode.count < 4)
                if !quickMessage.isEmpty { Text(quickMessage).font(.footnote).foregroundStyle(Theme.muted) }
            } header: { Text("Quick Connect") } footer: { Text("Enter the code a new device shows to sign it in as you.") }

            Section("About") {
                HStack { Text("Version"); Spacer(); Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").foregroundStyle(Theme.muted) }
                Button("Clear image cache") { URLCache.shared.removeAllCachedResponses(); ImageStore.shared.clear(); model.say("Cache cleared") }
            }
        }
        .scrollContentBackground(.hidden).listRowBackground(RowBackground())
        .navigationTitle("Settings")
        .screenBackground()
        .task { if let client = model.client { serverName = await client.serverName() } }
    }

    private func approve() async {
        do {
            try await model.client?.authorizeQuickConnect(code: quickCode)
            quickMessage = "Approved. The other device is signing in."
            quickCode = ""
        } catch { quickMessage = "That code wasn't accepted." }
    }
}

private struct LanguageField: View {
    let title: String
    @Binding var value: String
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("e.g. eng", text: $value).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(Theme.muted).frame(maxWidth: 120)
        }
    }
}

struct AvatarView: View {
    let account: Account
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle().fill(Theme.tile(account.username))
            Text(String(account.username.prefix(1)).uppercased()).font(.system(size: size * 0.42, weight: .bold))
        }
        .frame(width: size, height: size)
    }
}
