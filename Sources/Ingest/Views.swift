import SwiftUI

struct ContentView: View {
    @EnvironmentObject var s: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var confirmClear = false
    @AppStorage(AppState.renderKey) private var renderProxies = false
    @AppStorage(ProxyRender.folderKey) private var proxyFolder = "Proxy"
    @State var page: Page = Page(rawValue: UserDefaults.standard.string(forKey: Page.startKey) ?? "") ?? .ingest
    @AppStorage("look.hud") private var hud = false

    enum Page: String, CaseIterable, Identifiable {
        case ingest, compact, mirror, cc
        static let startKey = "startPage"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .ingest: return "Ingest"
            case .compact: return "Compact"
            case .mirror: return "Mirror"
            case .cc: return "CC"
            }
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            if page == .cc {
                CCView()
            } else if page == .compact {
                CompactView()
            } else if page == .mirror {
                MirrorView()
            } else if s.card == nil {
                namingPlate
                EmptyCard()
            } else {
                namingPlate
                cardPlate
                if s.phase == .scanning {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Reading card …").font(Theme.ui(13)).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .plate()
                } else {
                    groupList
                }
                bottomBar
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 4)
        .frame(minWidth: 780, minHeight: 600)
        .background(AppBackground().ignoresSafeArea())
        .preferredColorScheme(Look.hud ? .dark : nil)
        .id(hud)
        .foregroundStyle(Theme.ink)
        .onAppear { s.openMain = { openWindow(id: "main") } }
        .confirmationDialog("Move \(s.clearCount) files on the card to the Trash?", isPresented: $confirmClear) {
            Button("Move to Trash", role: .destructive) { s.clearCard() }
        } message: {
            Text("Only files that were copied and verified or already exist elsewhere. They are gone for good only once you empty the Trash.")
        }
    }

    private var ledColor: Color {
        switch s.phase {
        case .idle: return Theme.muted.opacity(0.4)
        default: return Theme.ink
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            LED(color: ledColor).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
if Look.hud {
            Text("INGEST").font(.system(size: 19, weight: .light)).tracking(7)
} else {
            Text("ingest").font(Theme.ui(22, .bold))
}
            Text("v0.5").font(Theme.mono(10)).foregroundStyle(Theme.muted)
            Spacer()
            HStack(spacing: 6) {
                Button("Ingest") { page = .ingest }
                    .buttonStyle(KeyButtonStyle(kind: page == .ingest ? .accent : .plain, compact: true))
                Button("Compact") { page = .compact }
                    .buttonStyle(KeyButtonStyle(kind: page == .compact ? .accent : .plain, compact: true))
                Button("Mirror") { page = .mirror }
                    .buttonStyle(KeyButtonStyle(kind: page == .mirror ? .accent : .plain, compact: true))
                Button("CC") { page = .cc }
                    .buttonStyle(KeyButtonStyle(kind: page == .cc ? .accent : .plain, compact: true))
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Spacer()
            HStack(spacing: 6) {
                if s.indexing { ProgressView().controlSize(.mini) }
                Text(s.indexStatus).font(Theme.mono(11))
            }
            .foregroundStyle(Theme.muted)
            Toggle(isOn: Binding(get: { hud }, set: { Look.hud = $0; hud = $0 })) {
                Text("HUD").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(Theme.accent)
            .help("Switch between glass and HUD look")
        }
        .padding(.horizontal, 4)
    }

    private var cardPlate: some View {
        let files = s.cardFiles
        let newCount = files.filter { $0.existsAt == nil }.count
        let newBytes = files.filter { $0.existsAt == nil }.reduce(0) { $0 + $1.size }
        let cams = Array(Set(s.groups.map(\.camera).filter { !$0.isEmpty })).sorted()
        return HStack(spacing: 14) {
            KeyIcon(symbol: "sdcard.fill", size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.card?.lastPathComponent ?? "").font(Theme.ui(17, .semibold))
                if s.phase != .scanning {
                    HStack(spacing: 0) {
                        Text("\(files.count) files · \(fmtBytes(files.reduce(0) { $0 + $1.size })) · ")
                            .foregroundStyle(Theme.muted)
                        Text(newCount == 0 ? "all already backed up" : "\(newCount) new (\(fmtBytes(newBytes)))")
                            .foregroundStyle(Theme.ink).fontWeight(newCount == 0 ? .regular : .semibold)
                    }
                    .font(Theme.mono(12))
                }
            }
            Spacer()
            HStack(spacing: 6) { ForEach(cams, id: \.self) { Chip(text: $0) } }
        }
        .plate(14)
    }

    private var groupList: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach($s.groups) { $g in GroupRow(g: $g, locked: s.phase != .ready) }
            }
            .padding(.bottom, 2)
        }
        .scrollIndicators(.never)
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            if [.copying, .done, .clearing, .cleared].contains(s.phase) {
                KeyProgress(value: s.progress)
                Text(s.progressText).font(Theme.mono(11)).foregroundStyle(Theme.muted)
            }
            if s.proxyTotal > 0 {
                HStack(spacing: 8) {
                    Image(systemName: s.proxyPending > 0 ? "gearshape.2.fill" : "checkmark")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                    Text(s.proxyText).font(Theme.mono(11))
                    if s.proxyPending > 0 {
                        KeyProgress(value: (Double(s.proxyDone + s.proxyFailed) + s.proxyProgress) / Double(max(1, s.proxyTotal)), segments: 16)
                            .frame(maxWidth: 200)
                    }
                }
                .foregroundStyle(s.proxyFailed > 0 ? Theme.accent : Theme.muted)
            }
            HStack(spacing: 8) {
                Spacer()
                actions
            }
            if let m = s.message {
                Text(m).font(Theme.ui(12)).foregroundStyle(Theme.muted)
            }
        }
        .plate(14)
    }

    /// Always visible: naming, destination and proxies can be set before the card is inserted.
    private var namingPlate: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("NAME").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).frame(width: 52, alignment: .leading)
                InsetField(label: "Place", text: $s.defaultPlace)
                InsetField(label: "Topic", text: $s.defaultTopic)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold, design: .rounded))
                    Text(s.namePreview)
                }
                .font(Theme.mono(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 180, alignment: .leading)
            }
            HStack(spacing: 8) {
                Text("DEST").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).frame(width: 52, alignment: .leading)
                ForEach(s.destinations) { d in
                    Button(d.name) { s.destID = d.id }
                        .buttonStyle(KeyButtonStyle(kind: s.destID == d.id ? .accent : .plain, compact: true))
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Text("PROXIES").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).frame(width: 52, alignment: .leading)
                Button("Create") { renderProxies.toggle() }
                    .buttonStyle(KeyButtonStyle(kind: renderProxies ? .accent : .plain, compact: true))
                    .disabled(!ProxyRender.available)
                if renderProxies {
                    Text("ProRes Proxy 720p → per folder in").font(Theme.mono(10)).foregroundStyle(Theme.muted)
                    InsetField(label: "Proxy", text: $proxyFolder).frame(width: 120)
                        .help("Name of the proxy subfolder")
                } else if !ProxyRender.available {
                    Text("ffmpeg missing (brew install ffmpeg)").font(Theme.mono(10)).foregroundStyle(Theme.muted)
                }
                Spacer()
            }
        }
        .disabled(s.phase == .copying)
        .plate(14)
    }

    @ViewBuilder private var actions: some View {
        switch s.phase {
        case .copying:
            Button("Cancel") { s.cancelIngest() }.buttonStyle(KeyButtonStyle())
        case .done, .clearing:
            Button("Eject") { s.eject() }.buttonStyle(KeyButtonStyle())
            Button("Clear card …") { confirmClear = true }
                .buttonStyle(KeyButtonStyle(kind: .accent))
                .disabled(s.clearCount == 0 || s.phase == .clearing)
        case .cleared:
            Button("Eject") { s.eject() }.buttonStyle(KeyButtonStyle(kind: .accent, wide: true))
        default:
            Button { s.startIngest() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                    Text("Ingest")
                    Text(fmtBytes(s.selectedBytes)).font(Theme.mono(11, .medium)).opacity(0.85)
                }
            }
            .buttonStyle(KeyButtonStyle(kind: .accent, wide: true))
            .disabled(s.phase != .ready || s.selectedBytes == 0)
            .keyboardShortcut(.return, modifiers: .command)
        }
    }
}

struct GroupRow: View {
    @Binding var g: IngestGroup
    var locked: Bool

    var body: some View {
        let empty = g.newFiles.isEmpty
        HStack(alignment: .top, spacing: 14) {
            Button { g.include.toggle() } label: {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy, design: .rounded))
                    .opacity(g.include ? 1 : 0).frame(width: 14, height: 14)
            }
            .buttonStyle(KeyButtonStyle(kind: g.include ? .accent : .plain, compact: true))
            .disabled(locked || empty)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text(g.date).font(Theme.mono(13, .semibold))
                    Chip(text: g.camera.isEmpty ? "unknown" : g.camera)
                    if g.fpv { Chip(text: "FPV", accent: true) }
                    Spacer()
                    Text("\(g.files.count) files · \(fmtBytes(g.bytes))")
                        .font(Theme.mono(11)).foregroundStyle(Theme.muted)
                }
                if empty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Already backed up \(g.whereText)")
                        if !g.topic.isEmpty { Text("· \(g.topic)").foregroundStyle(Theme.muted) }
                    }
                    .font(Theme.ui(12))
                } else {
                    HStack(spacing: 8) {
                        InsetField(label: "Place", text: $g.place)
                        InsetField(label: "Topic", text: $g.topic)
                    }
                    .disabled(locked)
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold, design: .rounded))
                        Text(g.folderName).foregroundStyle(Theme.ink)
                        if g.files.count > g.newFiles.count {
                            Text("· \(g.files.count - g.newFiles.count) already \(g.whereText)").foregroundStyle(Theme.muted)
                        }
                    }
                    .font(Theme.mono(11))
                    .lineLimit(1)
                }
            }
        }
        .plate(14)
        .opacity(g.include || empty ? 1 : 0.55)
    }
}

struct KeyIcon: View {
    var symbol: String
    var size: CGFloat
    var body: some View {
if Look.hud {
        // HUD: symbol inside a ring with a fine scale
        ZStack {
            Circle().stroke(Theme.accent.opacity(0.18), lineWidth: 1)
            Circle().inset(by: size * 0.08)
                .stroke(Theme.accent.opacity(0.55), style: StrokeStyle(lineWidth: size * 0.05, dash: [1, size * 0.09]))
            Circle().inset(by: size * 0.02).trim(from: 0.05, to: 0.32)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            Image(systemName: symbol)
                .font(.system(size: size * 0.32, weight: .regular))
                .foregroundStyle(Theme.accent)
                .shadow(color: Theme.accent.opacity(0.6), radius: 5)
        }
        .frame(width: size, height: size)
} else {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.ink)
            .frame(width: size, height: size)
            .modifier(IconSurface(shape: shape, size: size))
}
    }
}

/// Window background; in HUD mode with a fine grid and a soft glow from the top.
struct AppBackground: View {
    var body: some View {
if Look.hud {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.accent.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 520)
            Canvas { ctx, size in
                var p = Path()
                let step: CGFloat = 28
                for x in stride(from: 0, through: size.width, by: step) { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) }
                for y in stride(from: 0, through: size.height, by: step) { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) }
                ctx.stroke(p, with: .color(Theme.accent.opacity(0.035)), lineWidth: 1)
            }
        }
} else {
        Theme.bg
}
    }
}

private struct IconSurface: ViewModifier {
    let shape: RoundedRectangle
    let size: CGFloat
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background { KeySurface(shape: shape) }
                .shadow(color: .black.opacity(0.12), radius: 1.2, y: 1)
                .shadow(color: .black.opacity(0.10), radius: size * 0.18, y: size * 0.08)
        }
    }
}

struct EmptyCard: View {
    @EnvironmentObject var s: AppState
    var body: some View {
        VStack(spacing: 18) {
            KeyIcon(symbol: "sdcard.fill", size: 84)
            Text("Insert a card").font(Theme.ui(20, .semibold))
            Text("ingest reads the card, detects the camera and checks what is already on your Mac or external drives. Only new files are copied.")
                .font(Theme.ui(13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
            if let m = s.message { Text(m).font(Theme.ui(12)).foregroundStyle(Theme.ink) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .plate()
    }
}

struct MenuContent: View {
    @EnvironmentObject var s: AppState
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(s.menuStatus)
        Divider()
        Button("Open Window") { NSApp.activate(ignoringOtherApps: true); openWindow(id: "main") }
        SettingsLink { Text("Settings …") }.keyboardShortcut(",")
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
