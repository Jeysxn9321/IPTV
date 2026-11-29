import SwiftUI

struct LoginView: View {
    @Environment(Library.self) private var library
    @State private var address = ""
    @State private var account = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: 14) {
            Text("IPTV")
                .font(.system(size: 44, weight: .heavy))
                .tracking(1)
                .foregroundStyle(Color.brand)
                .padding(.bottom, 12)
            field { TextField("URL", text: $address).keyboardType(.URL).textContentType(.URL) }
            field { TextField("Account", text: $account).textContentType(.username) }
            field { SecureField("Password", text: $password).textContentType(.password) }
            Button(action: submit) {
                Group {
                    if library.loading { ProgressView().tint(.white) } else { Text("Log in").fontWeight(.semibold) }
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Color.brand, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.white)
            }
            .disabled(library.loading || address.isEmpty)
        }
        .frame(maxWidth: 420)
        .padding(24)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(submit)
    }

    /// A failed login shows as a red outline, not as words.
    private func field<F: View>(@ViewBuilder _ content: () -> F) -> some View {
        content()
            .padding(12)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.brand, lineWidth: library.failed ? 1.5 : 0))
    }

    private func submit() {
        guard !library.loading, !address.isEmpty else { return }
        Task { await library.logIn(address: address, account: account, password: password) }
    }
}
