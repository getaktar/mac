import Foundation

/// What a Before Upload script's output means (`BeforeUploadHook`).
enum BeforeUploadOutput {
    /// The name the upload goes by: the first non-empty line the script
    /// printed, when it's a plain file name, keeping the extension when the
    /// new name has none. Anything else keeps `original`.
    static func newName(fromOutput output: String, original: String) -> String {
        guard let line = output.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else {
            return original
        }
        let forbidden = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        guard line != ".", line != "..", line.count <= 255, line.rangeOfCharacter(from: forbidden) == nil, !line.hasPrefix(".") else {
            return original
        }
        let originalExtension = (original as NSString).pathExtension
        if (line as NSString).pathExtension.isEmpty, !originalExtension.isEmpty {
            return line + "." + originalExtension
        }
        return line
    }

    /// The last non-empty line of standard error, shortened.
    static func reason(fromError output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { !$0.isEmpty }) else {
            return nil
        }
        return line.count > 200 ? String(line.prefix(200)) + "\u{2026}" : line
    }
}
