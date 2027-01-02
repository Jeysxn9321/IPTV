import SwiftUI

struct LoginView: View {
    @Environment(Library.self) private var library
    @State private var address = ""
    @State private var account = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: 14) {
            Text("IPTV")
                .font(.system(size: 40, weight: .semibold))
                .tracking(6)
                .foregroundStyle(Color.brand)
                .padding(.bottom, 12)
            field { TextField("URL", text: $address).keyboardType(.URL).textContentType(.URL) }
            field { TextField("Account", text: $account).textContentType(.username) }
            field { SecureField("Password", text: $password).textContentType(.password) }
            Button(action: submit) {
                Group {
                    if library.loading { ProgressView().tint(Color.onBrand) } else { Text("Log in").fontWeight(.semibold) }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.brand, in: Capsule())
                .foregroundStyle(Color.onBrand)
            }
            .buttonStyle(Press())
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
            .padding(15)
            .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.live, lineWidth: library.failed ? 1.5 : 0))
    }

    private func submit() {
        guard !library.loading, !address.isEmpty else { return }
        Task { await library.logIn(address: address, account: account, password: password) }
    }
}
