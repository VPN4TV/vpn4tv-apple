import Combine
import Foundation
import Libbox
import Library
import SwiftUI
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
public class LogDataModel: ObservableObject {
    @Published public var filteredLogs: [LogEntry] = []
    @Published public private(set) var visibleLogs: [LogEntry] = []
    @Published public private(set) var initialLogsReceived = false
    /// VPN4TV: the log has lines (Share is off without them, as on Android).
    @Published public private(set) var hasLines = false
    /// VPN4TV: lines at the chosen level exist, whatever the search: an empty
    /// result then reads "Nothing found", not "no entries at this level".
    @Published public private(set) var levelHasLines = false
    @Published public var showFileExporter = false
    @Published public var logFileURL: URL?

    private let commandClient: CommandClient
    private weak var viewModel: LogViewModel?
    private var pausedLogSnapshot: LogBuffer?
    private var lastPaused = false
    private var hasProcessed = false
    private var lastProcessedTotal = 0
    private var lastEffectiveLevel: Int?
    private var lastSearchText = ""
    private var cancellables = Set<AnyCancellable>()

    private static let maxVisibleLogs = 1000
    private static let maxFilteredLogs = 3000
    /// Trimming the head of visibleLogs makes the text view delete from the front of
    /// its storage, which invalidates layout for the whole document. Letting the
    /// window overgrow and trimming in chunks keeps steady-state batches append-only.
    private static let visibleLogsTrimThreshold = 1250

    public var isEmpty: Bool {
        commandClient.logBuffer.entries.isEmpty
    }

    public var isConnected: Bool {
        commandClient.isConnected
    }

    private func rebuildVisibleLogs() {
        if filteredLogs.count <= Self.maxVisibleLogs {
            visibleLogs = filteredLogs
        } else {
            visibleLogs = Array(filteredLogs.suffix(Self.maxVisibleLogs))
        }
    }

    private func appendVisibleLogs(_ newLogs: [LogEntry]) {
        visibleLogs.append(contentsOf: newLogs)
        if visibleLogs.count > Self.visibleLogsTrimThreshold {
            visibleLogs.removeFirst(visibleLogs.count - Self.maxVisibleLogs)
        }
    }

    public init(commandClient: CommandClient, viewModel: LogViewModel) {
        self.commandClient = commandClient
        self.viewModel = viewModel

        let debouncedSearchText = viewModel.$searchText
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)

        Publishers.CombineLatest3(
            Publishers.CombineLatest4(
                commandClient.$logBuffer,
                commandClient.$defaultLogLevel,
                viewModel.$selectedLogLevel,
                debouncedSearchText
            ),
            viewModel.$isPaused,
            commandClient.$initialLogsReceived
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] combined, isPaused, initialLogsReceived in
            guard let self else { return }
            if self.initialLogsReceived != initialLogsReceived {
                self.initialLogsReceived = initialLogsReceived
            }
            let (logBuffer, defaultLogLevel, selectedLogLevel, searchText) = combined
            let effectiveLevel = selectedLogLevel ?? defaultLogLevel

            if isPaused, !self.lastPaused {
                self.pausedLogSnapshot = logBuffer
            } else if !isPaused, self.lastPaused {
                self.pausedLogSnapshot = nil
            }
            self.lastPaused = isPaused

            let sourceBuffer = self.pausedLogSnapshot ?? logBuffer
            let has = !logBuffer.entries.isEmpty
            if self.hasLines != has { self.hasLines = has }
            let atLevel = searchText.isEmpty
                ? !sourceBuffer.entries.isEmpty
                : sourceBuffer.entries.contains { $0.level <= effectiveLevel }
            if self.levelHasLines != atLevel { self.levelHasLines = atLevel }
            // Search as the lines read on screen (LogEntry.text: the time, no
            // colour codes), case-insensitively, as on Android.
            let filter: (LogEntry) -> Bool = { log in
                log.level <= effectiveLevel &&
                    (searchText.isEmpty || log.text.localizedCaseInsensitiveContains(searchText))
            }

            if self.hasProcessed, effectiveLevel == self.lastEffectiveLevel, searchText == self.lastSearchText {
                let newCount = sourceBuffer.totalCount - self.lastProcessedTotal
                if newCount == 0 {
                    return
                }
                // Tracking the cumulative total keeps appends incremental even after
                // the buffer saturates and starts dropping entries from the front.
                if newCount > 0, newCount <= sourceBuffer.entries.count {
                    self.lastProcessedTotal = sourceBuffer.totalCount
                    let newFilteredLogs = sourceBuffer.entries.suffix(newCount).filter(filter)
                    guard !newFilteredLogs.isEmpty else {
                        return
                    }
                    self.filteredLogs.append(contentsOf: newFilteredLogs)
                    if self.filteredLogs.count > Self.maxFilteredLogs {
                        self.filteredLogs.removeFirst(self.filteredLogs.count - Self.maxFilteredLogs)
                    }
                    self.appendVisibleLogs(newFilteredLogs)
                    return
                }
            }

            self.filteredLogs = sourceBuffer.entries.filter(filter)
            self.rebuildVisibleLogs()
            self.hasProcessed = true
            self.lastProcessedTotal = sourceBuffer.totalCount
            self.lastEffectiveLevel = effectiveLevel
            self.lastSearchText = searchText
        }
        .store(in: &cancellables)
    }

    public func clearLogs() {
        viewModel?.isPaused = false
        pausedLogSnapshot = nil
        lastPaused = false
        hasProcessed = false
        lastProcessedTotal = 0
        lastEffectiveLevel = nil
        lastSearchText = ""
        filteredLogs = []
        visibleLogs = []
        hasLines = false
        levelHasLines = false
        commandClient.clearLogs()
        Task.detached {
            try? CommandTarget.standaloneClient().clearLogs()
        }
    }

    #if !os(tvOS)
        private static let fileDateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            return formatter
        }()

        /// VPN4TV: the log as Android's Share gives it: every line collected,
        /// whatever the level and the search show (support wants the lines
        /// around an error too), under a header with the build, the device and
        /// the installation ID support asks for.
        private func logFileText() async -> String {
            let installationID = await HwidService.get()
            var text = "VPN4TV \(Bundle.main.version) (\(Bundle.main.versionNumber))\n"
            text += "\(CrashUpload.model), \(HwidService.deviceOS) \(CrashUpload.osVersion)\n"
            text += "ID \(installationID)\n\n"
            for entry in commandClient.logBuffer.entries {
                text += entry.text
                text += "\n"
            }
            return text
        }

        #if os(macOS)
            /// The same text as the file (macOS: its share picker offers no Copy).
            public func copyToClipboard() {
                Task {
                    let text = await logFileText()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        #endif

        public func cleanupLogFile() {
            guard let url = logFileURL else { return }
            try? FileManager.default.removeItem(at: url)
        }

        /// Writes vpn4tv-log-YYYYMMDD-HHMMSS.txt (logFileText) and hands it to
        /// LogExportView: the share sheet, or with `export` the file exporter.
        public func prepareLogFile(export: Bool = false) {
            Task {
                let text = await logFileText()
                cleanupLogFile()
                do {
                    let dateString = Self.fileDateFormatter.string(from: Date())
                    let fileURL = FilePath.cacheDirectory.appendingPathComponent("vpn4tv-log-\(dateString).txt")
                    try text.write(to: fileURL, atomically: true, encoding: .utf8)
                    if export {
                        showFileExporter = true
                    }
                    logFileURL = fileURL
                } catch {
                    viewModel?.alert = AlertState(action: "prepare log file", error: error)
                }
            }
        }
    #endif
}

@MainActor
public class LogViewModel: BaseViewModel {
    @Published public var selectedLogLevel: Int?
    @Published public var isPaused = false
    @Published public var searchText = ""
    @Published public var isSearching = false

    public let commandClient: CommandClient
    public private(set) var dataModel: LogDataModel!

    public init(commandClient: CommandClient, searchText: String = "") {
        self.commandClient = commandClient
        self.searchText = searchText
        isSearching = !searchText.isEmpty
        super.init()
        // VPN4TV: warnings and errors first, as on Android's log screen (the
        // core at info writes several lines per connection, and the log is
        // opened to chase a problem): TVLogControls, LogLevelRow.
        selectedLogLevel = LogLevel.warn.rawValue
        dataModel = LogDataModel(commandClient: commandClient, viewModel: self)
    }

    public func togglePause() {
        isPaused.toggle()
    }

    public func toggleSearch() {
        isSearching.toggle()
        if !isSearching {
            searchText = ""
        }
    }
}
