import SwiftUI

/// App settings (⌘,): General and CC presets.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            PresetSettings().tabItem { Label("Presets", systemImage: "camera") }
        }
        .frame(width: 620)
    }
}

/// Start page, projects folder, project template, proxy folder name.
struct GeneralSettings: View {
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
            UpdateSettings()
        }
        .formStyle(.grouped)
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

/// Cameras and recorders per event type. In interview mode every camera of the active preset is one slot.
struct PresetSettings: View {
    @State private var presets = CCPresets.all
    @AppStorage(CCPresets.activeKey) private var activeID = CCPresets.standard.id
    @State private var selected = CCPresets.active.id

    private var index: Int? { presets.firstIndex { $0.id == selected } }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                List(selection: $selected) {
                    ForEach(presets) { p in
                        HStack {
                            Text(p.name).lineLimit(1)
                            Spacer()
                            if p.id == activeID { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                        }
                        .tag(p.id)
                    }
                }
                .frame(width: 210, height: 330)
                HStack(spacing: 4) {
                    Button { add() } label: { Image(systemName: "plus") }.help("New preset")
                    Button { duplicate() } label: { Image(systemName: "plus.square.on.square") }.help("Duplicate preset")
                    Button { remove() } label: { Image(systemName: "minus") }.help("Delete preset").disabled(presets.count < 2)
                }
                .buttonStyle(.borderless)
            }
            .padding(12)
            Divider()
            if let i = index { editor(i).padding(12) } else { Spacer() }
        }
        .onChange(of: presets) { _, new in CCPresets.all = new }
    }

    private func editor(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Preset name", text: $presets[i].name).textFieldStyle(.roundedBorder)
                Button(presets[i].id == activeID ? "Active" : "Use on CC page") { activeID = presets[i].id }
                    .disabled(presets[i].id == activeID)
            }
            Text("Cameras & recorders – in Interview mode each one is a slot")
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Name").font(.caption.bold())
                    Text("Type").font(.caption.bold())
                    Text("Card").font(.caption.bold())
                    Text("Detect by").font(.caption.bold())
                    Text("")
                }
                ForEach($presets[i].cams) { $cam in
                    GridRow {
                        TextField("FX3", text: $cam.name).frame(width: 80)
                        Picker("", selection: $cam.audio) {
                            Text("Video").tag(false)
                            Text("Audio").tag(true)
                        }
                        .labelsHidden().frame(width: 80)
                        TextField("CFexpress", text: $cam.media).frame(width: 80)
                        TextField("FX3, .mp4", text: $cam.match)
                        Button { presets[i].cams.removeAll { $0.id == cam.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Button { presets[i].cams.append(CCKind(name: "New camera", match: "")) } label: { Label("Add camera", systemImage: "plus") }
                Spacer()
                if presets[i].id == CCPresets.standard.id {
                    Button("Reset to standard") { presets[i] = CCPresets.standard }
                }
            }
            Text("Detect by: comma-separated model names as the camera reports them (e.g. FX3, ILCE-7SM3, Mavic) and/or file extensions (.mxf, .mp4, .wav). A model match wins over an extension. Audio cards are recognized automatically; with several audio recorders the one whose name matches the card name is used.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    private func add() {
        let p = CCPreset(name: "New preset", cams: [CCKind(name: "Camera", match: ".mp4, .mov"), CCKind(name: "Audio", audio: true, match: ".wav")])
        presets.append(p); selected = p.id
    }

    private func duplicate() {
        guard let i = index else { return }
        var p = presets[i]
        p.id = UUID().uuidString
        p.name += " copy"
        p.cams = p.cams.map { var c = $0; c.id = UUID().uuidString; return c }
        presets.append(p); selected = p.id
    }

    private func remove() {
        guard let i = index, presets.count > 1 else { return }
        let id = presets[i].id
        presets.remove(at: i)
        if activeID == id { activeID = presets[0].id }
        selected = presets[0].id
    }
}
