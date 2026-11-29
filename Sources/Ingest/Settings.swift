import SwiftUI

/// App settings (⌘,): start page, projects folder, proxy folder name.
struct SettingsView: View {
    @AppStorage(ContentView.Page.startKey) private var startPage = ContentView.Page.ingest.rawValue
    @AppStorage(ProxyRender.folderKey) private var proxyFolder = "Proxy"
    @AppStorage("cc.projectsRoot") private var projectsRoot = ""
    @AppStorage(CCPlan.templateKey) private var templateFolder = ""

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

            LabeledContent("New project template") {
                HStack {
                    Text(templateFolder.isEmpty ? "built-in structure" : (templateFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(templateFolder.isEmpty ? .secondary : .primary)
                    Button("Choose …") { chooseTemplate() }
                    if !templateFolder.isEmpty { Button("Reset") { templateFolder = "" } }
                }
            }
            .help("This folder is copied as a whole when you create a new project on the CC page")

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

    private func chooseTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use as template"
        if panel.runModal() == .OK, let u = panel.url { templateFolder = u.path }
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use as projects folder"
        if panel.runModal() == .OK, let u = panel.url { projectsRoot = u.path }
    }
}
