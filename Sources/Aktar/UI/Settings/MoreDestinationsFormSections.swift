import AppKit
import SwiftUI

/// The destination form's settings for the presets of
/// docs/more-destinations.md that don't fit the S3-shaped fields. The
/// shared fields (endpoint, folder in `bucket`, Public Base URL, user name
/// and secret) stay the form's own.
struct MoreDestinationsFormState: Equatable {
    var ftpsMode: FTPSMode = .explicit
    var tlsCertFingerprint: String?
    var scpCommands: Bool?
    var nextcloudServer = ""
    var nextcloudUserId = ""
    var nextcloudFolder = NextcloudSettings.defaultFolder
    var nextcloudLinks: NextcloudSettings.Links = .page
    var githubBranch = ""
    var githubLinks: GitHubLinks = .jsDelivr
    var immichLinks: ImmichLinks = .page
    var folderBookmark: String?
    /// Why the chosen folder can't be used, from choosing it.
    var folderProblem: String?
    var uploadProvider: String?

    init(_ seed: DestinationConfig?) {
        guard let seed else { return }
        ftpsMode = seed.ftpsMode ?? .explicit
        tlsCertFingerprint = seed.tlsCertFingerprint
        scpCommands = seed.scpCommands
        if let nextcloud = seed.nextcloud {
            nextcloudServer = nextcloud.server
            nextcloudUserId = nextcloud.userId
            nextcloudFolder = nextcloud.folder
            nextcloudLinks = nextcloud.links
        }
        githubBranch = seed.githubBranch ?? ""
        githubLinks = seed.preset == .github ? GitHubLinks.style(of: seed.publicBaseURL) : .jsDelivr
        immichLinks = seed.immichLinks ?? .page
        folderBookmark = seed.folderBookmark
        uploadProvider = seed.preset == .customHTTP ? seed.uploadProvider : nil
    }

    /// The Public Base URL the destination gets: GitHub's jsDelivr and raw
    /// links are made from the repository and branch.
    func publicBaseURL(preset: ProviderPreset, typed: String, repository: String) -> String {
        guard preset == .github, githubLinks != .custom else { return typed }
        let branch = githubBranch.trimmingCharacters(in: .whitespaces)
        return githubLinks.baseURL(repository: repository, branch: branch.isEmpty ? "main" : branch) ?? typed
    }

    /// Whether the form shows the Public Base URL field for `preset`.
    func showsPublicBaseURL(preset: ProviderPreset) -> Bool {
        switch preset {
        case .customHTTP, .pcloud: return false
        case .nextcloud: return nextcloudLinks == .publicBaseURL
        case .github: return githubLinks == .custom
        default: return true
        }
    }

    /// Whether the destination needs a Public Base URL to save.
    func requiresPublicBaseURL(preset: ProviderPreset) -> Bool {
        switch preset {
        case .nextcloud: return nextcloudLinks == .publicBaseURL
        default: return preset.requiresPublicBaseURL
        }
    }

    /// The settings `config` gets from this state.
    func apply(to config: inout DestinationConfig, login: String) {
        switch config.preset {
        case .ftps:
            config.ftpsMode = ftpsMode
            config.tlsCertFingerprint = tlsCertFingerprint
        case .scp:
            config.scpCommands = scpCommands
        case .nextcloud:
            let userId = nextcloudUserId.isEmpty ? login : nextcloudUserId
            let settings = NextcloudSettings(server: nextcloudServer.trimmingCharacters(in: .whitespacesAndNewlines), userId: userId, folder: nextcloudFolder, links: nextcloudLinks)
            config.nextcloud = settings
            config.endpoint = userId.isEmpty ? settings.serverBase : settings.webDAVEndpoint
            if nextcloudLinks != .publicBaseURL { config.publicBaseURL = "" }
        case .github:
            let branch = githubBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            config.githubBranch = branch.isEmpty ? nil : branch
            if config.endpoint.isEmpty { config.endpoint = GitHubLinks.apiBase }
            config.bucket = GitHubLinks.normalizedRepository(config.bucket) ?? config.bucket
        case .immich:
            config.immichLinks = immichLinks
        case .pcloud:
            config.publicBaseURL = ""
            if config.bucket.trimmingCharacters(in: .whitespaces).isEmpty { config.bucket = PCloudBackend.defaultFolder }
        case .localFolder:
            config.folderBookmark = folderBookmark
        case .customHTTP:
            config.uploadProvider = uploadProvider
        default:
            break
        }
    }
}

/// The connection section of each new preset.
struct MoreDestinationsConnectionSection: View {
    let preset: ProviderPreset
    @Binding var state: MoreDestinationsFormState
    @Binding var endpoint: String
    @Binding var bucket: String
    @Binding var accessKeyId: String
    @Binding var secretAccessKey: String
    /// A saved destination keeps its secrets while the fields stay empty.
    let isEditing: Bool
    /// The watched folders' paths, which a folder destination can't overlap.
    let watchedFolders: [String]
    var onEdited: () -> Void = {}

    var body: some View {
        switch preset {
        case .ftp, .ftps: ftpSection
        case .nextcloud: nextcloudSection
        case .github: githubSection
        case .immich: immichSection
        case .pcloud: PCloudSection(endpoint: $endpoint, bucket: $bucket, token: $secretAccessKey, isEditing: isEditing, onEdited: onEdited)
        case .localFolder: localFolderSection
        default: EmptyView()
        }
    }

    private var unchanged: Text? { isEditing ? Text("Unchanged") : nil }

    // MARK: - FTP and FTPS

    @ViewBuilder
    private var ftpSection: some View {
        Section {
            TextField("Server", text: $endpoint, prompt: Text(verbatim: "ftp.example.com"))
            if preset == .ftps {
                Picker("Encryption", selection: $state.ftpsMode) {
                    Text("Explicit").tag(FTPSMode.explicit)
                    Text("Implicit").tag(FTPSMode.implicit)
                }
                .onChange(of: state.ftpsMode) { onEdited() }
            }
            TextField("Folder", text: $bucket, prompt: Text(verbatim: "/public_html/files"))
        } header: {
            Text("Connection")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if preset == .ftp {
                    Text("FTP sends your password and files unencrypted. Use FTPS or SFTP if the server offers them.")
                        .foregroundStyle(.orange)
                } else {
                    Text("Explicit starts encryption on the normal port (21); Implicit is encrypted from the start (port 990).")
                }
                Text("The folder uploads go into, such as /public_html/files, or one in the login folder. Empty is the login folder.")
                if let fingerprint = state.tlsCertFingerprint {
                    Text("Trusted certificate: \(fingerprint)")
                        .textSelection(.enabled)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Section("Credentials") {
            TextField("User Name", text: $accessKeyId, prompt: unchanged)
            SecureField("Password", text: $secretAccessKey, prompt: unchanged)
        }
    }

    // MARK: - Nextcloud

    private var nextcloudSection: some View {
        Section {
            TextField("Server", text: $state.nextcloudServer, prompt: Text(verbatim: "https://cloud.example.com"))
                .onChange(of: state.nextcloudServer) { onEdited() }
            TextField("Login", text: $accessKeyId, prompt: unchanged)
            SecureField("App Password", text: $secretAccessKey, prompt: unchanged)
            TextField("Folder", text: $state.nextcloudFolder, prompt: Text(verbatim: NextcloudSettings.defaultFolder))
                .onChange(of: state.nextcloudFolder) { onEdited() }
            Picker("Links", selection: $state.nextcloudLinks) {
                Text("Share page").tag(NextcloudSettings.Links.page)
                Text("Direct download").tag(NextcloudSettings.Links.download)
                Text("Public Base URL").tag(NextcloudSettings.Links.publicBaseURL)
            }
        } header: {
            Text("Server")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let problem = serverProblem(state.nextcloudServer) {
                    Text(problem).foregroundStyle(.red)
                }
                if !state.nextcloudUserId.isEmpty {
                    Text(verbatim: NextcloudSettings(server: state.nextcloudServer, userId: state.nextcloudUserId, folder: state.nextcloudFolder).webDAVEndpoint)
                        .textSelection(.enabled)
                }
                Text("Make an app password in your Nextcloud under Settings > Security > Devices & sessions. It\u{2019}s needed when two-factor sign-in is on.")
                if let url = URL(string: NextcloudSettings(server: state.nextcloudServer, userId: "").serverBase + "/settings/user/security"),
                   serverProblem(state.nextcloudServer) == nil, !state.nextcloudServer.isEmpty {
                    Link(String(localized: "Open Security Settings"), destination: url)
                }
                if state.nextcloudLinks != .publicBaseURL {
                    Text("Each upload gets a public share link. Share pages, galleries and encrypted links aren\u{2019}t available with share links.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func serverProblem(_ server: String) -> String? {
        guard !server.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return WebDAVBackend.problem(withServerURL: server) == nil
            ? nil
            : String(localized: "Enter your Nextcloud\u{2019}s address, such as https://cloud.example.com.")
    }

    // MARK: - GitHub

    private var githubSection: some View {
        Section {
            TextField("Repository", text: $bucket, prompt: Text(verbatim: "owner/repo"))
            TextField("Branch", text: $state.githubBranch, prompt: Text("Default branch"))
                .onChange(of: state.githubBranch) { onEdited() }
            SecureField("Token", text: $secretAccessKey, prompt: unchanged)
            Picker("Links", selection: $state.githubLinks) {
                Text(verbatim: "jsDelivr").tag(GitHubLinks.jsDelivr)
                Text(verbatim: "raw.githubusercontent.com").tag(GitHubLinks.raw)
                Text("Custom").tag(GitHubLinks.custom)
            }
        } header: {
            Text("Repository")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !bucket.trimmingCharacters(in: .whitespaces).isEmpty, GitHubLinks.normalizedRepository(bucket) == nil {
                    Text("Enter the repository as owner/repo.").foregroundStyle(.red)
                }
                Text("A fine-grained personal access token for this repository with Contents: Read and write.")
                if let url = URL(string: "https://github.com/settings/personal-access-tokens/new") {
                    Link(String(localized: "Make a Token on GitHub"), destination: url)
                }
                Text("Every upload is a commit. Deleted files stay in the repository\u{2019}s history.")
                switch state.githubLinks {
                case .jsDelivr: Text("jsDelivr serves files up to 20 MB and keeps them for up to 12 hours after they change.")
                case .raw: Text("raw.githubusercontent.com shows images, but serves web pages as plain text.")
                case .custom: Text("Any address in front of the repository, such as GitHub Pages (https://owner.github.io/repo).")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Immich

    private var immichSection: some View {
        Section {
            TextField("Server", text: $endpoint, prompt: Text(verbatim: "https://photos.example.com"))
            SecureField("API Key", text: $secretAccessKey, prompt: unchanged)
            Picker("Links", selection: $state.immichLinks) {
                Text("Share page").tag(ImmichLinks.page)
                Text("Original file").tag(ImmichLinks.original)
            }
        } header: {
            Text("Server")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Make an API key in Immich under Account Settings > API Keys, with asset.upload, asset.delete, asset.share, sharedLink.create and sharedLink.delete (or all).")
                Text("Immich takes only photos and videos. Other files go to your other destinations.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Folder

    private var localFolderSection: some View {
        Section {
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text(endpoint.isEmpty ? String(localized: "None") : (endpoint as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose Folder\u{2026}") { chooseFolder() }
                }
            }
        } header: {
            Text("Folder")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let problem = state.folderProblem {
                    Text(problem).foregroundStyle(.red)
                }
                if !endpoint.isEmpty, state.folderBookmark == nil {
                    Text("Aktar can\u{2019}t open \(endpoint). Choose the folder again.").foregroundStyle(.red)
                }
                if LocalFolderBackend.isSyncedFolder(endpoint) {
                    Text("The upload is done when the copy is in the folder. Syncing happens later.")
                }
                Text("Files are copied into this folder. With a Public Base URL (the address a web server serves it from) links point there; without one the copied link is the file on this Mac.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose the folder uploads are copied into.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if LocalFolderBackend.overlapsWatchedFolder(url.path, watched: watchedFolders) {
            state.folderProblem = String(localized: "Aktar would upload its own uploads again.")
            return
        }
        guard let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else {
            state.folderProblem = String(localized: "Aktar can\u{2019}t open \(url.path). Choose the folder again.")
            return
        }
        state.folderProblem = nil
        state.folderBookmark = bookmark.base64EncodedString()
        endpoint = url.path
        onEdited()
    }
}

/// pCloud: sign in in the browser (OAuth's token flow back through
/// aktar://pcloud), then the folder. Without Aktar's client id in this
/// build the button says so.
private struct PCloudSection: View {
    @Binding var endpoint: String
    @Binding var bucket: String
    @Binding var token: String
    let isEditing: Bool
    var onEdited: () -> Void

    @State private var signIn = PCloudSignIn.shared
    @State private var error: String?

    var body: some View {
        Section {
            LabeledContent("Account") {
                HStack(spacing: 8) {
                    Text(statusText).foregroundStyle(.secondary)
                    if PCloudAuth.isConfigured {
                        Button(signIn.isWaiting ? String(localized: "Waiting for pCloud\u{2026}") : String(localized: "Sign in with pCloud")) {
                            error = nil
                            signIn.start()
                        }
                        .disabled(signIn.isWaiting)
                    }
                }
            }
            TextField("Folder", text: $bucket, prompt: Text(verbatim: PCloudBackend.defaultFolder))
        } header: {
            Text("pCloud")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !PCloudAuth.isConfigured {
                    Text("Not configured in this build.").foregroundStyle(.red)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Text("Each upload gets a pCloud public link: a page with a download button. Share pages aren\u{2019}t available here.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: signIn.answerCount) {
            guard let result = signIn.takeAnswer() else { return }
            switch result {
            case .success(let answer):
                token = answer.accessToken
                endpoint = answer.hostname
                onEdited()
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    private var statusText: String {
        if !token.isEmpty {
            return endpoint == "eapi.pcloud.com" ? String(localized: "Signed in (Europe)") : String(localized: "Signed in (US)")
        }
        if isEditing { return String(localized: "Signed in") }
        return String(localized: "Not signed in")
    }
}

/// The sign-in a pCloud form is waiting for: its `state`, and the answer
/// aktar://pcloud brought.
@MainActor
@Observable
final class PCloudSignIn {
    static let shared = PCloudSignIn()

    private(set) var isWaiting = false
    /// Bumped with every answer, for the form to notice.
    private(set) var answerCount = 0
    private var expectedState: String?
    private var answer: Result<PCloudAuth.Answer, Error>?

    func start() {
        let state = UUID().uuidString
        guard let url = PCloudAuth.authorizeURL(state: state) else { return }
        expectedState = state
        isWaiting = true
        NSWorkspace.shared.open(url)
    }

    /// An aktar://pcloud link: taken only while a sign-in waits, and only
    /// with that sign-in's state.
    func receive(_ url: URL) {
        guard isWaiting, let expectedState else { return }
        switch PCloudAuth.parse(url) {
        case .success(let parsed):
            guard parsed.state == expectedState else { return }
            answer = .success(parsed)
        case .failure(let failure):
            answer = .failure(failure)
        }
        isWaiting = false
        self.expectedState = nil
        answerCount += 1
        NSApp.activate(ignoringOtherApps: true)
    }

    func takeAnswer() -> Result<PCloudAuth.Answer, Error>? {
        defer { answer = nil }
        return answer
    }
}

/// A custom uploader set up from the provider list (Imgur): the name and
/// the token; the request is fixed. "Edit as Custom Uploader" opens the
/// whole request and drops the provider.
struct UploadProviderSection: View {
    let provider: UploadProvider
    @Binding var token: String
    let hasSavedToken: Bool
    var onEditAsCustom: () -> Void

    var body: some View {
        Section {
            LabeledContent("Service", value: provider.name)
            SecureField(LocalizedStringKey(provider.token?.label ?? "Token"), text: $token, prompt: hasSavedToken ? Text("Unchanged") : nil)
            Button("Edit as Custom Uploader", action: onEditAsCustom)
        } header: {
            Text("Request")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if provider.id == "imgur" {
                    Text("Register an application at Imgur with \u{201C}Anonymous usage without user authorization\u{201D} and enter its Client ID. Uploads are anonymous: they don\u{2019}t appear in your Imgur account.")
                    Text("Imgur takes only images.")
                }
                if let help = provider.token?.help.flatMap(URL.init(string:)) {
                    Link(String(localized: "Register an Application"), destination: help)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
