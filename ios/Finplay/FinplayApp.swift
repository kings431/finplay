import SwiftUI

@main
struct FinplayApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            let appearance = Appearance.shared
            RootView()
                .environment(model)
                .preferredColorScheme(appearance.look.colorScheme)
                .tint(Theme.accent)
                .id(appearance.look)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var playback = model.playback
        ZStack {
            if let account = model.accounts.current, !model.accounts.addingAccount {
                MainView()
                    .id(account.id)
            } else {
                SignInView()
            }
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 56)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .task(id: model.accounts.current?.id) { model.connectSocket(); await model.refreshAdmin() }
        .fullScreenCover(item: $playback.session) { session in
            PlayerScreen(session: session)
                .environment(model)
        }
    }
}
