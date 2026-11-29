import SwiftUI

/// App settings (⌘,): start page, projects folder, proxy folder name.
struct SettingsView: View {
    @AppStorage(ContentView.Page.startKey) private var startPage = ContentView.Page.ingest.rawValue
    @AppStorage(ProxyRender.folderKey) private var proxyFolder = "Proxy"
    @AppStorage("cc.projectsRoot") private var projectsRoot = ""

    var body: some View {
        Form {
            Picker("Start page", selection: $startPage) {
                ForEach(ContentView.Page.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .help("Page shown when the window opens")

            LabeledContent("CC projects folder") {
                HStack {
                    Text(projectsRoot.isEmpty ? "not set" : (projectsRoot as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(projectsRoot.isEmpty ? .secondary : .primary)
                    Button("Choose …") { chooseRoot() }
                }
            }
            .help("The CC page preselects the most recently modified project in this folder")

            TextField("Proxy subfolder", text: $proxyFolder)
                .help("Name of the proxy folder created inside each footage folder")

            LabeledContent("ffmpeg") {
                Text(ProxyRender.ffmpeg ?? "not found – brew install ffmpeg").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical, 8)
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use as projects folder"
        if panel.runModal() == .OK, let u = panel.url { projectsRoot = u.path }
    }
}
