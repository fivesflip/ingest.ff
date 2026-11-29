import SwiftUI
import AppKit

/// Feedback goes to the GitHub issues of the repo: the sheet prefills an issue and opens it in the browser,
/// where it is sent with the user's own GitHub account. No token or e-mail address is built into the app.
@MainActor
enum Feedback {
    static func open(kind: String, text: String) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? ""
        let title = "[\(kind)] " + (firstLine.isEmpty ? "Feedback" : String(firstLine.prefix(70)))
        let body = """
        \(text)

        ---
        ingest.ff \(Updater.current) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
        """
        var c = URLComponents(string: "https://github.com/\(Updater.repo)/issues/new")!
        c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
        if let u = c.url { NSWorkspace.shared.open(u) }
    }
}

struct FeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind = "Bug"
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send feedback").font(Theme.ui(17, .bold))
            Picker("", selection: $kind) {
                Text("Bug").tag("Bug")
                Text("Idea").tag("Idea")
                Text("Question").tag("Question")
            }
            .pickerStyle(.segmented).labelsHidden()
            TextEditor(text: $text)
                .font(Theme.ui(13))
                .frame(height: 140)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.plateEdge))
            Text("Opens a GitHub issue in your browser with this text, the app version and the macOS version – you send it there (GitHub account needed). No files or paths are included.")
                .font(Theme.ui(11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(KeyButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Continue on GitHub") { Feedback.open(kind: kind, text: text); dismiss() }
                    .buttonStyle(KeyButtonStyle(kind: .accent))
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
