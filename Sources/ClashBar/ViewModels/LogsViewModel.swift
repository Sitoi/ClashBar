import Combine
import Foundation

enum LogLevelFilter: String, CaseIterable {
    case info = "INFO"
    case warning = "WARNING"
    case error = "ERROR"

    init(level: String) {
        let lower = level.trimmed.lowercased()
        if lower.contains("err") {
            self = .error
        } else if lower.contains("warn") {
            self = .warning
        } else {
            self = .info
        }
    }

    var titleKey: String {
        switch self {
        case .info: "ui.log_filter.info"
        case .warning: "ui.log_filter.warning"
        case .error: "ui.log_filter.error"
        }
    }
}

@MainActor
final class LogsViewModel: ObservableObject {
    @Published var selectedSources: Set<AppLogSource> = []
    @Published var selectedLevels: Set<LogLevelFilter> = []
    @Published var searchText: String = ""
    @Published private(set) var visibleLogs: [AppErrorLogEntry] = []

    init() {}

    func toggleSource(_ source: AppLogSource) {
        self.toggleSelection(source, selection: &self.selectedSources)
    }

    func toggleLevel(_ level: LogLevelFilter) {
        self.toggleSelection(level, selection: &self.selectedLevels)
    }

    func updateVisibleLogs(from logs: [AppErrorLogEntry], sourceLabel: (AppLogSource) -> String) {
        let source = logs.prefix(120)
        let trimmedKeyword = self.searchText.trimmed
        let isShowingAllSources = self.selectedSources.isEmpty
        let isShowingAllLevels = self.selectedLevels.isEmpty

        let nextLogs: [AppErrorLogEntry] = if trimmedKeyword.isEmpty, isShowingAllSources, isShowingAllLevels {
            Array(source)
        } else {
            source.filter { log in
                guard isShowingAllSources || self.selectedSources.contains(log.source) else { return false }
                if isShowingAllLevels, trimmedKeyword.isEmpty { return true }
                let level = LogLevelFilter(level: log.level)
                guard isShowingAllLevels || self.selectedLevels.contains(level) else { return false }
                guard !trimmedKeyword.isEmpty else { return true }
                let time = ValueFormatter.dateTime(log.timestamp)
                let text = "\(sourceLabel(log.source)) \(level.rawValue) \(time) \(log.message)"
                return text.localizedStandardContains(trimmedKeyword)
            }
        }

        guard nextLogs != self.visibleLogs else { return }
        self.visibleLogs = nextLogs
    }

    private func toggleSelection<Value: Hashable>(
        _ value: Value,
        selection: inout Set<Value>)
    {
        if selection.contains(value) {
            selection.remove(value)
        } else {
            selection.insert(value)
        }
    }
}
