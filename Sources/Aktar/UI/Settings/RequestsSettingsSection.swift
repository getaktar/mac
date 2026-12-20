import SwiftUI

/// Settings > Privacy & Security > File Requests (docs/share-pages.md, part 7,
/// "Checking received files"): the optional VirusTotal lookup of received
/// files, with its API key kept in the Keychain.
struct RequestsSettingsSection: View {
    @AppStorage(VirusTotal.settingKey) private var checkWithVirusTotal = false
    @State private var apiKey = ""
    @State private var hasSavedKey = KeychainService.loadSecret(account: VirusTotal.keychainAccount) != nil
    @State private var error: String?

    var body: some View {
        SettingsSection(title: "File Requests") {
            SettingsCard {
                SettingsToggleRow(
                    title: "Check Received Files with VirusTotal",
                    subtitle: "Looks up each received file\u{2019}s SHA-256 on VirusTotal before it\u{2019}s collected; the file itself is never sent. A file engines flag as malicious is deleted. Files VirusTotal doesn\u{2019}t know are collected.",
                    isOn: $checkWithVirusTotal
                )
                if checkWithVirusTotal {
                    SettingsCardDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            SecureField("API Key", text: $apiKey, prompt: Text(hasSavedKey ? LocalizedStringKey("Saved key (unchanged)") : LocalizedStringKey("VirusTotal API key")))
                            Button("Save") { save() }
                                .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if hasSavedKey {
                                Button("Remove") { remove() }
                            }
                        }
                        if !hasSavedKey {
                            Text("Without a key nothing is looked up. A free key from virustotal.com allows 4 lookups a minute.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let error {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(12)
                }
                SettingsCardDivider()
                Text("When a request names file types, the first bytes of each received file must match its extension (PNG, JPEG, GIF, WebP, PDF, ZIP and Office files, HEIC, MP4, MOV, MP3, WAV). A file that doesn\u{2019}t is deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }

    private func save() {
        do {
            try KeychainService.saveSecret(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), account: VirusTotal.keychainAccount)
            apiKey = ""
            hasSavedKey = true
            error = nil
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func remove() {
        try? KeychainService.saveSecret("", account: VirusTotal.keychainAccount)
        hasSavedKey = false
    }
}
