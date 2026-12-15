import Foundation
import TrafficLightCore

// The Reporter is invoked by Claude Code hooks. It must be fast and must NEVER disrupt a
// session: every path exits 0, and all errors are swallowed.

/// Read the hook JSON that Claude Code writes to stdin. nil if absent/invalid.
func readHookJSON() -> [String: Any]? {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard !data.isEmpty else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

/// Process names (kinfo p_comm) we treat as pass-through wrappers between the hook and the
/// Claude session, and step over when resolving the owning process.
let wrapperNames: Set<String> = [
    "sh", "-sh", "bash", "-bash", "zsh", "-zsh", "dash", "fish", "ksh", "csh", "tcsh",
    "login", "env",
]

/// The Claude session process that owns this hook = the NEAREST ancestor of the reporter
/// that isn't a shell/login wrapper. We can't match by name: Claude Code's own process name
/// (kinfo p_comm) is its CLI *version string* (e.g. "2.1.203"), not "claude". But hooks are
/// always spawned `claude → sh -c → reporter`, so the first non-wrapper ancestor is the
/// session. "Nearest" is load-bearing — it stops below launchers like openclaw's long-lived
/// `node` gateway, which sits ABOVE the session and would otherwise be recorded as a shared,
/// immortal pid that pins every session live forever. The start time is captured alongside
/// to fingerprint the exact process against later pid reuse.
func resolveClaudeProcess() -> (pid: Int32, start: Double?)? {
    var pid = getppid()
    var hops = 0
    while pid > 1, hops < 12 {
        let name = (processName(pid) ?? "").lowercased()
        if !name.isEmpty, !wrapperNames.contains(name) {
            return (pid, processStartTime(pid))
        }
        guard let parent = parentPID(of: pid), parent != pid else { break }
        pid = parent
        hops += 1
    }
    return nil
}

/// The record currently on disk for `sid`, if any — read so `report` can tell whether Status is
/// actually changing before it overwrites `changedAt`.
func existingRecord(_ sid: String) -> SessionRecord? {
    guard let data = try? Data(contentsOf: Paths.sessionFile(sid)) else { return nil }
    return try? JSONDecoder().decode(SessionRecord.self, from: data)
}

/// The Claude desktop app's id for this Session, from the env the hook inherits. Only a
/// well-formed `local_...` id is kept: the overlay builds a URL from it.
func desktopSessionID() -> String? {
    guard let id = ProcessInfo.processInfo.environment["CLAUDE_CODE_HOST_SESSION_ID"],
          id.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    else { return nil }
    return id
}

func report(_ status: Status) {
    guard let json = readHookJSON(),
          let sid = json["session_id"] as? String, !sid.isEmpty else { return }
    // Stop also fires when a turn ends only to wait on background work — a run_in_background
    // command (CI watch, server poll) or a scheduled wakeup — that re-invokes the session
    // without the user. That's still Working: nothing needs them yet.
    let status = (status == .yourTurn && willAutoResume(hookJSON: json)) ? .working : status
    let proc = resolveClaudeProcess()
    let now = Date().timeIntervalSince1970
    let previous = existingRecord(sid)
    // changedAt carries forward across same-status updates (e.g. repeated PostToolUse while
    // Working) and only resets when Status actually transitions — see ADR 0005. A previous
    // record with no changedAt predates this field; its updatedAt is the best guess available.
    let changedAt = (previous?.status == status) ? (previous?.changedAt ?? previous?.updatedAt) : now
    let record = SessionRecord(
        sessionId: sid,
        status: status,
        pid: proc?.pid,
        pidStart: proc?.start,
        updatedAt: now,
        cwd: json["cwd"] as? String,
        // A resolved process with no controlling terminal is headless automation (claude -p);
        // exclude it from the Light. Unknown (no pid) stays nil → treated as a real window.
        // The Claude desktop app runs its sessions with no tty, so a session under it counts
        // as a real window too.
        interactive: proc.map { hasControllingTerminal($0.pid) || hasAncestor($0.pid, named: "Claude") },
        changedAt: changedAt,
        hostSessionId: desktopSessionID()
    )
    Paths.ensureDir(Paths.sessionsDir)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(record) else { return }
    try? data.write(to: Paths.sessionFile(sid), options: .atomic)
}

func remove() {
    guard let json = readHookJSON(),
          let sid = json["session_id"] as? String, !sid.isEmpty else { return }
    try? FileManager.default.removeItem(at: Paths.sessionFile(sid))
}

/// Debug helper: print the current aggregate and live sessions.
func printAggregate() {
    let now = Date().timeIntervalSince1970
    var prompts = AppPrompts()
    for log in [Paths.rotatedDesktopLogFile, Paths.desktopLogFile] {
        for line in LogTail(url: log).readNewLines() where isAppPromptLine(line) {
            prompts.ingest(line: line)
        }
    }
    let live = applyAppPrompts(loadRecords().filter { isLive($0, now: now) }, prompts: prompts)
    let agg = aggregate(live, now: now)
    print("aggregate=\(agg.rawValue)  live=\(live.count)")
    for r in live.sorted(by: { $0.status.priority > $1.status.priority }) {
        let pid = r.pid.map(String.init) ?? "-"
        print("  \(r.status.rawValue)\tpid=\(pid)\t\(r.cwd ?? "-")\t\(r.sessionId)")
    }
}

let command = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
switch command {
case "working":   report(.working)
case "your-turn": report(.yourTurn)
case "blocked":   report(.blocked)
case "idle":      report(.idle)
case "end":       remove()
case "aggregate": printAggregate()
case "install":   Installer.install()
case "uninstall": Installer.uninstall()
default:
    FileHandle.standardError.write(Data(
        "usage: reporter <working|your-turn|blocked|idle|end|aggregate|install|uninstall>\n".utf8))
}
exit(0)
