//
//  SignerSettingsView.swift
//  Comingle
//
//  Settings for choosing between local and external signing (DIP-05).
//

import SwiftUI

/// Settings view for configuring the signing method.
///
/// Users can choose between:
/// - Local signing using a private key stored in keychain
/// - External signing via Damus (DIP-05)
struct SignerSettingsView: View {

    @AppStorage("useExternalSigner") private var useExternalSigner: Bool = false

    @State private var signerAvailable: Bool = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $useExternalSigner) {
                    Label {
                        Text("Use External Signer", comment: "Toggle to use external signer app")
                    } icon: {
                        Image(systemName: "signature")
                    }
                }
                .disabled(!signerAvailable)
            } header: {
                Text("Signing Method", comment: "Section header for signing method settings")
            } footer: {
                if useExternalSigner {
                    Text("Events will be signed by Damus. You'll be switched to Damus for each signing request.", comment: "Footer explaining external signer mode")
                } else {
                    Text("Events are signed locally using your private key stored on this device.", comment: "Footer explaining local signing mode")
                }
            }

            Section {
                HStack {
                    Label {
                        Text("Damus", comment: "Label for Damus signer app")
                    } icon: {
                        Image(systemName: "app.badge.checkmark")
                    }
                    Spacer()
                    if signerAvailable {
                        Text("Available", comment: "Status indicating signer is available")
                            .foregroundColor(.green)
                    } else {
                        Text("Not Installed", comment: "Status indicating signer is not installed")
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("External Signer Status", comment: "Section header for signer status")
            } footer: {
                if !signerAvailable {
                    Text("Install Damus to use external signing. This allows you to keep your private key in Damus only.", comment: "Footer explaining how to enable external signing")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Label {
                        Text("About External Signing", comment: "Header for about section")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.headline)

                    Text("External signing (DIP-05) allows Comingle to request signatures from Damus without storing your private key.", comment: "Description of external signing")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    Text("Benefits:", comment: "Benefits header")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    VStack(alignment: .leading, spacing: 4) {
                        benefitRow("Your private key stays in one app")
                        benefitRow("Review each signing request")
                        benefitRow("Works with read-only login (npub)")
                    }
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle(Text("Signer", comment: "Navigation title for signer settings"))
        .onAppear {
            signerAvailable = ExternalSigner.shared.isSignerAvailable
        }
    }

    private func benefitRow(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.caption)
            Text(text)
        }
    }
}

// MARK: - Signer Preference Helper

extension SignerSettingsView {

    /// Returns whether external signing is enabled.
    static var isExternalSigningEnabled: Bool {
        UserDefaults.standard.bool(forKey: "useExternalSigner")
    }
}

#Preview {
    NavigationStack {
        SignerSettingsView()
    }
}
