#if os(macOS)
    import AppKit
    import Library
    import SwiftUI
    import UniformTypeIdentifiers

    /// VPN4TV: Settings › Per-app Proxy: chosen programs of this Mac past the VPN, or only they through it (PerApp), as in
    /// our former program for the Mac and in the one for Windows.
    @MainActor
    public struct PerAppView: View {
        private struct Program: Identifiable, Hashable {
            let path: String
            let name: String
            var id: String { path }
        }

        @EnvironmentObject private var environments: ExtensionEnvironments
        @State private var mode = PerApp.Mode.off
        @State private var chosen: Set<String> = []
        @State private var programs: [Program] = []
        /// Chosen when the page was opened: they stand first, and do not jump while the person ticks.
        @State private var first: Set<String> = []
        @State private var search = ""
        @State private var loaded = false
        @State private var applying: Task<Void, Never>?
        @State private var alert: AlertState?

        public init() {}

        public var body: some View {
            FormView {
                Section {
                    Picker("Mode", selection: $mode) {
                        Text("All applications through VPN").tag(PerApp.Mode.off)
                        Text("All except selected").tag(PerApp.Mode.exclude)
                        Text("Only selected").tag(PerApp.Mode.include)
                    }
                    .onChangeCompat(of: mode) { _ in keep() }
                } footer: {
                    Text(explanation)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if mode != .off {
                    Section {
                        ForEach(shown) { program in
                            Toggle(isOn: Binding(
                                get: { chosen.contains(program.path) },
                                set: { on in
                                    if on { chosen.insert(program.path) } else { chosen.remove(program.path) }
                                    keep()
                                }
                            )) {
                                HStack(spacing: 8) {
                                    // Safari in /Applications is a link: its icon would have the arrow of one.
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: program.path).resolvingSymlinksInPath().path))
                                        .resizable()
                                        .frame(width: 20, height: 20)
                                        .accessibilityHidden(true)
                                    Text(verbatim: program.name)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                        Button("Add Application…") { add() }
                    }
                }
            }
            .searchable(text: $search)
            .navigationTitle("Per-app Proxy")
            .alert($alert)
            .task { await load() }
        }

        private var explanation: LocalizedStringKey {
            switch mode {
            case .off: "Every application uses the VPN."
            case .exclude: "The applications you tick go direct; everything else uses the VPN."
            case .include: "Only the applications you tick use the VPN; everything else goes direct."
            }
        }

        private var shown: [Program] {
            search.isEmpty ? programs : programs.filter { $0.name.localizedCaseInsensitiveContains(search) }
        }

        private func load() async {
            guard !loaded else { return }
            #if DEBUG
                if UserDefaults.standard.string(forKey: "vpn4tv.shot") == "programs" {
                    // Pictures of the page: nothing is kept (`loaded` stays off).
                    (mode, chosen, first) = (.exclude, ["/Applications/Safari.app"], ["/Applications/Safari.app"])
                    programs = await Self.find(first)
                    return
                }
            #endif
            let bundles = await SharedPreferences.perAppBundles.get()
            mode = await PerApp.Mode(rawValue: SharedPreferences.perAppMode.get()) ?? .off
            (chosen, first) = (Set(bundles), Set(bundles))
            programs = await Self.find(first)
            loaded = true
        }

        /// The programs of this Mac; the chosen ones first, wherever they lie.
        private static func find(_ chosen: Set<String>) async -> [Program] {
            await BlockingIO.run {
                let files = FileManager.default
                var paths = chosen
                for folder in ["/Applications", "/System/Applications", files.homeDirectoryForCurrentUser.path + "/Applications"] {
                    for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] {
                        let path = "\(folder)/\(name)"
                        if name.hasSuffix(".app") {
                            paths.insert(path)
                        } else if !name.hasPrefix(".") {
                            // One folder down: suites and the system's utilities.
                            for inner in (try? files.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") { paths.insert("\(path)/\(inner)") }
                        }
                    }
                }
                paths.remove(Bundle.main.bundlePath)
                func name(_ path: String) -> String {
                    let name = files.displayName(atPath: path)
                    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
                }
                return paths.map { Program(path: $0, name: name($0)) }.sorted {
                    chosen.contains($0.path) != chosen.contains($1.path) ? chosen.contains($0.path) : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
        }

        private func add() {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.application]
            panel.allowsMultipleSelection = true
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            guard panel.runModal() == .OK else { return }
            for path in panel.urls.map(\.path) {
                chosen.insert(path)
                first.insert(path)
            }
            keep()
            Task { programs = await Self.find(first) }
        }

        /// Kept at once; a running tunnel takes it up a moment after the last tick.
        private func keep() {
            guard loaded else { return }
            applying?.cancel()
            let (mode, bundles) = (mode, chosen.sorted())
            applying = Task {
                let before = await (SharedPreferences.perAppMode.get(), SharedPreferences.perAppBundles.get())
                guard before != (mode.rawValue, bundles) else { return }
                await SharedPreferences.perAppMode.set(mode.rawValue)
                await SharedPreferences.perAppBundles.set(bundles)
                try? await Task.sleep(nanoseconds: 1500 * NSEC_PER_MSEC)
                guard !Task.isCancelled else { return }
                do {
                    try await environments.extensionProfile?.applyProfileChange()
                } catch {
                    alert = AlertState(action: "reload service", error: error)
                }
            }
        }
    }
#endif
