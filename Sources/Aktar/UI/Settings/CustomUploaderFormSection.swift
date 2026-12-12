import SwiftUI

/// The request and answer of a custom uploader, in the destination form
/// (docs/custom-uploaders.md, "The form").
struct CustomUploaderFormSection: View {
    @Binding var uploader: HTTPUploader
    @Binding var endpoint: String
    @Binding var token: String
    /// A saved destination keeps its token while the field is left empty.
    var hasSavedToken: Bool

    var body: some View {
        Section {
            TextField("Request URL", text: $endpoint, prompt: Text(verbatim: "https://files.example.com/api/upload"))
            Picker("Method", selection: $uploader.method) {
                ForEach(HTTPUploader.methods, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            Picker("Body", selection: $uploader.body) {
                Text("Multipart Form").tag(HTTPUploader.Body.multipart)
                Text("File Only (Binary)").tag(HTTPUploader.Body.binary)
            }
            if uploader.body == .multipart {
                TextField("File Field", text: $uploader.fileField, prompt: Text(verbatim: "file"))
            }
            SecureField("Token", text: $token, prompt: hasSavedToken ? Text("Unchanged") : Text("Optional"))
            if endpoint.lowercased().hasPrefix("http://") {
                Toggle("Allow Insecure HTTP", isOn: $uploader.insecureHTTP)
            }
        } header: {
            Text("Request")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let problem = endpointProblem {
                    Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if uploader.insecureHTTP, endpoint.lowercased().hasPrefix("http://") {
                    Text("Files and the token go over the network unencrypted.")
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Text("Write {token} where the token goes, for example Bearer {token} in an Authorization header. {filename}, {basename}, {ext} and {mime} are the file being sent.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }

        FieldTable(title: "Headers", fields: $uploader.headers)
        FieldTable(title: "Query", fields: $uploader.query)
        if uploader.body == .multipart {
            FieldTable(title: "Form Fields", fields: $uploader.formFields)
        }

        Section {
            TextField("Link", text: $uploader.url, prompt: Text(verbatim: "{json:url}"))
            TextField("Thumbnail Link", text: optional(\.thumbnailURL), prompt: Text("Optional"))
            TextField("Deletion Link", text: optional(\.deletionURL), prompt: Text("Optional"))
            if !(uploader.deletionURL ?? "").isEmpty {
                Picker("Deletion Method", selection: $uploader.deleteMethod) {
                    ForEach(HTTPUploader.deleteMethods, id: \.self) { Text(verbatim: $0).tag($0) }
                }
            }
            TextField("Error Message", text: optional(\.errorMessage), prompt: Text("Optional"))
        } header: {
            Text("Answer")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let problem = uploader.problem() {
                    Text(problem.localizedDescription).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Text("Read from the server\u{2019}s answer, as in ShareX: {json:path}, {xml:path}, {regex:pattern|group}, {header:name}, {response} (the whole answer), {responseurl}. An empty Link uses the whole answer. Without a deletion link, files can\u{2019}t be deleted from Aktar.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var endpointProblem: String? {
        guard !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return uploader.endpointProblem(endpoint)
    }

    /// An optional template as a text field: empty is nil.
    private func optional(_ path: WritableKeyPath<HTTPUploader, String?>) -> Binding<String> {
        Binding(
            get: { uploader[keyPath: path] ?? "" },
            set: { uploader[keyPath: path] = $0.isEmpty ? nil : $0 }
        )
    }
}

/// Names and values in order, with + and - buttons.
private struct FieldTable: View {
    let title: LocalizedStringKey
    @Binding var fields: [HTTPUploader.Field]

    var body: some View {
        Section {
            ForEach($fields) { $field in
                HStack {
                    TextField("Name", text: $field.name).labelsHidden()
                    TextField("Value", text: $field.value).labelsHidden()
                    Button {
                        fields.removeAll { $0.id == field.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Remove"))
                }
            }
            Button {
                fields.append(HTTPUploader.Field(name: "", value: ""))
            } label: {
                Label("Add", systemImage: "plus")
            }
            .buttonStyle(.borderless)
        } header: {
            Text(title)
        }
    }
}

/// What an imported uploader will do, before anything is saved
/// (docs/custom-uploaders.md, "Security"): the host that gets the files and
/// the token, the request, where the token goes and what the answer reads.
struct CustomUploaderConsentDetails: View {
    let uploader: CustomUploaderImport.Uploader

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if uploader.token.isEmpty {
                Text("This uploader will send your files to **\(uploader.host)**.")
            } else {
                Text("This uploader will send your files and your token to **\(uploader.host)**.")
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Method").foregroundStyle(.secondary)
                    Text(verbatim: uploader.uploader.method).font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Endpoint").foregroundStyle(.secondary)
                    Text(verbatim: uploader.endpoint)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !uploader.secretLocations.isEmpty {
                    GridRow {
                        Text("Token sent in").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(uploader.secretLocations, id: \.self) { location in
                                Text(ShareXConsentView.describe(location))
                            }
                        }
                    }
                }
                GridRow {
                    Text("Answer read with").foregroundStyle(.secondary)
                    if uploader.answerFunctions.isEmpty {
                        Text("The whole answer")
                    } else {
                        Text(verbatim: uploader.answerFunctions.map { "{\($0)}" }.joined(separator: ", "))
                            .font(.system(.body, design: .monospaced))
                    }
                }
            }
            if uploader.uploader.deletionURL == nil {
                Text("It has no deletion link, so files sent with it can\u{2019}t be deleted from Aktar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(uploader.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The consent sheet for a file with one uploader; the form opens after it.
struct CustomUploaderConsentView: View {
    let uploader: CustomUploaderImport.Uploader
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Uploader").font(.headline)
            Text(verbatim: uploader.name).foregroundStyle(.secondary)
            CustomUploaderConsentDetails(uploader: uploader)
            if !uploader.token.isEmpty {
                Text("The token is kept in your Keychain, not in the destination\u{2019}s settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Continue", action: confirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 480)
    }
}

/// The text Edit as JSON opens with.
struct UploaderJSON: Identifiable {
    let id = UUID()
    var text: String
}

/// Edit as JSON: a custom uploader's request and answer as text; Apply
/// fills the form when it reads, and says why when it doesn't.
struct UploaderJSONEditor: View {
    @State var text: String
    let apply: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit as JSON").font(.title3.weight(.semibold))
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .frame(minHeight: 320)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            if let error {
                Text(verbatim: error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do {
                        try apply(text)
                        dismiss()
                    } catch {
                        self.error = String(localized: "This isn\u{2019}t an uploader Aktar can read: \(error.localizedDescription)")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
    }
}
