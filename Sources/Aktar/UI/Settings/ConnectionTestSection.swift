import SwiftUI

/// What Test Connection found, as a Form section: why it couldn't reach the
/// bucket at all, or one line per step of the test, so a bucket that takes
/// uploads but won't serve them reads as a problem instead of a success.
/// Before a test has run, nothing, or "Not tested yet" with `showsUntested`.
struct ConnectionTestSection: View {
    var result: ConnectionResult?
    /// Why the test couldn't reach the bucket at all.
    var error: String?
    /// The kind of storage tested, for hints in its own words (a folder
    /// and an account rather than a bucket and a key).
    var kind: StorageKind = .s3
    /// "Not tested yet" before a test has run.
    var showsUntested = false
    /// What the storage can do, for the checks a test can't run here
    /// (auto-delete rules, temporary links, listing): ticked or a dash.
    var capabilities: StorageCapabilities? = nil

    var body: some View {
        if let error {
            Section {
                Label(error, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
        } else if let result {
            Section {
                // SFTP: which server key this was, as `ssh-keygen -l` shows it.
                if let hostKey = result.sshHostKey, let fingerprint = SSHHostKey.fingerprint(hostKey) {
                    Label("Server key: \(fingerprint)", systemImage: "key.fill")
                        .textSelection(.enabled)
                }
                if result.writable {
                    Label("Upload: works", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label(
                        kind == .s3
                            ? String(localized: "Upload: failed. This key can read the bucket but can\u{2019}t write to it.")
                            : String(localized: "Upload: failed. This account can read the folder but can\u{2019}t write to it."),
                        systemImage: "xmark.circle.fill"
                    )
                    .foregroundStyle(.red)
                }
                // What the server told (its version, a share link, a quota).
                ForEach(result.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .textSelection(.enabled)
                }
                ForEach(result.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                // A custom uploader: the link its answer gave.
                if let link = result.uploadedLink {
                    Label(link.absoluteString, systemImage: "link")
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                switch result.publicLink {
                case .reachable:
                    Label("Public link: works", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .status(let code):
                    Label("Public link: failed (HTTP \(String(code)))", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                case .noResponse:
                    Label("Public link: no response", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                case nil:
                    EmptyView()
                }
                if let capabilities, result.writable {
                    capabilityGrid(capabilities)
                }
            } footer: {
                if kind == .http, result.testFileStays {
                    Text("The server gave no deletion link, so the test file (aktar-test.png) stays there.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let hint = kind == .s3 ? Self.publicLinkHint(result.publicLink) : [.webdav, .sftp, .ftp, .scp, .local].contains(kind) ? Self.serverPublicLinkHint(result.publicLink) : nil {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else if showsUntested {
            // Before a test: what Test Connection will check.
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.secondary)
                    Text("Not tested yet")
                    Spacer()
                    Text("Test checks upload, public read and delete")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
    }

    /// What this storage offers besides upload and read: a tick, or a
    /// dash for what it doesn't have (the panel then says links stay).
    private func capabilityGrid(_ capabilities: StorageCapabilities) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    capability("Delete", capabilities.delete)
                    capability("Auto-delete rules", capabilities.expiryRules)
                }
                GridRow {
                    capability("Temporary links", capabilities.temporaryLinks)
                    capability("Folder listing", capabilities.list)
                }
            }
            if !capabilities.expiryRules, !capabilities.temporaryLinks {
                Text("No auto-delete or temporary links here, so the panel says links on this destination are permanent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func capability(_ title: LocalizedStringKey, _ available: Bool) -> some View {
        Label {
            Text(title).foregroundStyle(available ? .primary : .secondary)
        } icon: {
            Image(systemName: available ? "checkmark" : "minus")
                .foregroundStyle(available ? Color.green : Color.secondary)
        }
    }

    private static func publicLinkHint(_ check: PublicLinkCheck?) -> String? {
        switch check {
        case .status(401), .status(403):
            return String(localized: "Uploads work, but anyone who opens a link gets an error. Allow public reads on the bucket (on R2, turn on the r2.dev URL or connect a custom domain), or keep it private and share files with Copy Temporary Link in the Library.")
        case .status(404):
            return String(localized: "The test file was uploaded, but it isn\u{2019}t at the Public Base URL. Check that the URL points to this bucket.")
        case .status, .noResponse:
            return String(localized: "The Public Base URL didn\u{2019}t serve the test file. Check the domain and that it points to this bucket.")
        case .reachable, nil:
            return nil
        }
    }

    /// The same hints for a folder on a server (WebDAV), which has no
    /// public reads to allow or temporary links to fall back on.
    private static func serverPublicLinkHint(_ check: PublicLinkCheck?) -> String? {
        switch check {
        case .status(401), .status(403):
            return String(localized: "Uploads work, but anyone who opens a link gets an error. The Public Base URL has to serve this folder without signing in.")
        case .status(404):
            return String(localized: "The test file was uploaded, but it isn\u{2019}t at the Public Base URL. Check that the URL points to this folder.")
        case .status, .noResponse:
            return String(localized: "The Public Base URL didn\u{2019}t serve the test file. Check the domain and that it points to this folder.")
        case .reachable, nil:
            return nil
        }
    }
}
