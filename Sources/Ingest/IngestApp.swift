import SwiftUI
import AppKit

@main
struct IngestApp: App {
    @StateObject private var state: AppState
    @StateObject private var compact: CompactState
    @StateObject private var mirror: MirrorState
    @StateObject private var cc: CCState

    init() {
        // `Ingest --snapshot <file.png> [dark] [empty] [compact] [two]` renders the UI with sample data and exits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.render(to: args[i + 1], dark: args.contains("dark"), empty: args.contains("empty"),
                            compact: args.contains("compact"), two: args.contains("two"), mirror: args.contains("mirror"),
                            cc: args.contains("cc"))
            exit(0)
        }
        if let i = args.firstIndex(of: "--mirror"), i + 2 < args.count {
            MirrorState.cli(Array(args[(i + 1)...]))
            exit(0)
        }
        // `Ingest --new-project <name> <parent folder>` – creates a project from the template (Settings) or the built-in structure.
        if let i = args.firstIndex(of: "--new-project"), i + 2 < args.count {
            do { print(try CCPlan.createProject(named: args[i + 1], in: URL(fileURLWithPath: args[i + 2])).path) }
            catch { print("error: \(error.localizedDescription)") }
            exit(0)
        }
        // `Ingest --card-info <volume>` – which camera the CC page would show for a card.
        if let i = args.firstIndex(of: "--card-info"), i + 1 < args.count {
            print(CCPlan.quickCamera(URL(fileURLWithPath: args[i + 1])))
            exit(0)
        }
        if let i = args.firstIndex(of: "--cc") {
            CCPlan.cli(Array(args[(i + 1)...]))
            exit(0)
        }
        if let i = args.firstIndex(of: "--analyze") {
            CompactState.report(Array(args[(i + 1)...]))
            exit(0)
        }
        _state = StateObject(wrappedValue: AppState())
        _compact = StateObject(wrappedValue: CompactState())
        _mirror = StateObject(wrappedValue: MirrorState())
        _cc = StateObject(wrappedValue: CCState())
        DispatchQueue.main.async { Updater.shared.start() }
    }

    var body: some Scene {
        Window("ingest.ff", id: "main") {
            ContentView().environmentObject(state).environmentObject(compact).environmentObject(mirror).environmentObject(cc)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
        }

        MenuBarExtra {
            MenuContent().environmentObject(state)
        } label: {
            Image(systemName: state.phase == .copying ? "arrow.down.circle.fill" : (state.card == nil ? "sdcard" : "sdcard.fill"))
        }
    }
}

@MainActor
enum Snapshot {
    static func render(to path: String, dark: Bool, empty: Bool, compact: Bool, two: Bool, mirror: Bool, cc: Bool) {
        CCOverall.snapshotTick = CommandLine.arguments.first { $0.hasPrefix("tick=") }.flatMap { Int($0.dropFirst(5)) }
        let s = AppState.mock()
        if empty { s.card = nil; s.groups = []; s.phase = .idle }
        let size = NSSize(width: 820, height: 680)
        let view = ContentView(page: cc ? .cc : mirror ? .mirror : (compact ? .compact : .ingest)).environmentObject(s)
            .environmentObject(CompactState.mock(two: two)).environmentObject(MirrorState.mock()).environmentObject(CommandLine.arguments.contains("broll") ? CCState.mockBroll() : CommandLine.arguments.contains("swap") ? CCState.mockSwap() : CCState.mock()).frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: view)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
