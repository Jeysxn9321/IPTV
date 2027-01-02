import SwiftUI

/// The app's few settings.
struct SettingsView: View {
    @Environment(Library.self) private var library
    @AppStorage(CloudSync.settingKey) private var sync = true
    @AppStorage(TVModel.effectKey) private var effect = false
    @AppStorage(TVModel.clickKey) private var click = false

    var body: some View {
        Form {
            Section {
                Toggle("Channel-switch effect", isOn: $effect)
                Toggle("Remote click sound", isOn: $click)
            }
            Section {
                Toggle("Sync with iCloud", isOn: $sync)
            } footer: {
                Text("Favorites, recent channels and watch positions only. Never your login or addresses.")
            }
            Section {
                Button("Reload") { Task { await library.reload() } }.disabled(library.loading)
                Button("Send a report") {
                    if let top = Player.topViewController() { CrashReports.share(from: top, source: nil) }
                }
            } footer: {
                Text("Holds only technical details of crashes, nothing you watched or listened to.")
            }
            Section {
                Button("Log out", role: .destructive) { library.logOut() }
            }
        }
        .scrollContentBackground(.hidden)
        .tint(.brand)
        .onChange(of: sync) { _, on in
            if on { library.syncNow() }
        }
    }
}
