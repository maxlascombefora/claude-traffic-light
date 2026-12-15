import Foundation

/// The open App Prompts of every desktop app Session, built from the lines of the Claude desktop
/// app's main log. See ADR 0007: Claude Code runs no hook for a prompt that the app raises while
/// a tool runs (for example the approval to start a preview server), so the log is the only
/// place that shows it.
///
/// Three kinds of line change the state. Every other line is ignored:
/// - `Emitted tool permission request <request> for <tool> in session <host session>` opens one;
/// - `Received permission response for <request>: ...` closes that one;
/// - `[Stop hook] Query completed for session <host session>` and `Stopping session <host session>`
///   close every one of that Session, because a prompt can't outlive its turn or its process.
public struct AppPrompts: Equatable, Sendable {
    /// host session id → request id → when the app showed the prompt (Unix epoch seconds).
    private var open: [String: [String: Double]] = [:]

    public init() {}

    /// When the oldest open App Prompt of this Session appeared; nil when it has none.
    public func openSince(hostSessionId: String) -> Double? {
        open[hostSessionId]?.values.min()
    }

    /// Feed one log line. `timeZone` is the zone the log's timestamps are written in (the app
    /// writes local time with no offset).
    public mutating func ingest(line: String, timeZone: TimeZone = .current) {
        if let r = line.range(of: Self.emitted) {
            let words = line[r.upperBound...].split(separator: " ")
            // <request> for <tool> in session <host session>
            guard words.count >= 6, words[1] == "for", words[3] == "in", words[4] == "session",
                  let at = Self.timestamp(of: line, timeZone: timeZone) else { return }
            open[String(words[5]), default: [:]][String(words[0])] = at
        } else if let r = line.range(of: Self.answered) {
            let request = line[r.upperBound...].prefix { $0 != ":" && $0 != " " }
            close(request: String(request))
        } else if let r = line.range(of: Self.turnEnded) ?? line.range(of: Self.sessionStopped) {
            let session = line[r.upperBound...].prefix { $0 != " " }
            open[String(session)] = nil
        }
    }

    private mutating func close(request: String) {
        for (session, requests) in open where requests[request] != nil {
            var rest = requests
            rest[request] = nil
            open[session] = rest.isEmpty ? nil : rest
        }
    }

    private static let emitted = "Emitted tool permission request "
    private static let answered = "Received permission response for "
    private static let turnEnded = "[Stop hook] Query completed for session "
    private static let sessionStopped = "] Stopping session "

    /// The leading `yyyy-MM-dd HH:mm:ss` of a log line as Unix epoch seconds.
    static func timestamp(of line: String, timeZone: TimeZone) -> Double? {
        let stamp = line.prefix(19)
        guard stamp.count == 19 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: String(stamp))?.timeIntervalSince1970
    }
}

/// Raise to Blocked every Session that has an open App Prompt. The Reporter can't write this
/// Status, because no hook runs for an App Prompt; the Overlay applies it to the records it read.
///
/// `changedAt` becomes the time the prompt appeared, so click-to-focus still goes to the Session
/// that has waited longest. A prompt older than the Session's process belongs to a process that
/// is gone (the app started a new one for the same desktop Session), so it is ignored.
public func applyAppPrompts(_ records: [SessionRecord], prompts: AppPrompts) -> [SessionRecord] {
    records.map { r in
        guard r.status != .blocked, let host = r.hostSessionId,
              let since = prompts.openSince(hostSessionId: host) else { return r }
        if let start = r.pidStart, since < start { return r }
        var raised = r
        raised.status = .blocked
        raised.changedAt = since
        return raised
    }
}

/// Reads a log file a piece at a time: each call returns the complete lines added since the call
/// before. When the file is replaced or cut short (the app rotates `main.log` to `main1.log`),
/// reading starts again from the top of the new file.
public final class LogTail {
    private let url: URL
    private var offset: UInt64 = 0
    private var fileNumber: UInt64?
    private var partial = Data()

    public init(url: URL) {
        self.url = url
    }

    public func readNewLines() -> [String] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return [] }
        let number = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        if number != fileNumber || size < offset {
            offset = 0
            partial = Data()
            fileNumber = number
        }
        guard size > offset, let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd(), !data.isEmpty else { return [] }
        offset += UInt64(data.count)
        partial.append(data)
        guard let lastNewline = partial.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        let complete = partial[partial.startIndex..<lastNewline]
        partial = Data(partial[partial.index(after: lastNewline)...])
        return String(decoding: complete, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }
}

/// The lines of the desktop app's log that can change `AppPrompts`. Cheap to test, so a whole
/// 10 MB log goes through it at launch without parsing each line.
public func isAppPromptLine(_ line: String) -> Bool {
    line.contains("ermission re") || line.contains("Query completed for session ")
        || line.contains("] Stopping session ")
}
