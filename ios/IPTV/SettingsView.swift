import SwiftUI

/// The app's few settings.
struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CloudSync.settingKey) private var sync = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Sync with iCloud", isOn: $sync)
                } footer: {
                    Text("Favorites, recent channels and watch positions only. Never your login or addresses.")
                }
                Section {
                    Button("Send a report") {
                        if let top = Player.topViewController() { CrashReports.share(from: top, source: nil) }
                    }
                } footer: {
                    Text("Holds only technical details of crashes, nothing you watched or listened to.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.brand)
        .onChange(of: sync) { _, on in
            if on { library.syncNow() }
        }
    }
}
