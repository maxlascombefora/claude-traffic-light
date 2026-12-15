import Foundation
import TrafficLightCore

// Minimal dependency-free self-test for the core aggregation/pruning logic.
// XCTest requires full Xcode; this runs anywhere Swift does. `swift run ctl-selftest`.

var failures = 0
func check(_ condition: Bool, _ label: String) {
    if condition {
        print("  ok   \(label)")
    } else {
        print("  FAIL \(label)")
        failures += 1
    }
}

let now: Double = 1000
let allAlive: (Int32) -> Bool = { _ in true }
let allDead: (Int32) -> Bool = { _ in false }

func rec(_ status: Status, pid: Int32? = nil, ageSeconds: Double = 0,
         interactive: Bool? = nil, changedAt: Double? = nil, cwd: String? = nil) -> SessionRecord {
    SessionRecord(sessionId: UUID().uuidString, status: status, pid: pid,
                  updatedAt: now - ageSeconds, cwd: cwd, interactive: interactive, changedAt: changedAt)
}

print("aggregation:")
check(aggregate([rec(.working, pid: 1), rec(.yourTurn, pid: 2), rec(.blocked, pid: 3)],
                now: now, alive: allAlive) == .blocked,
      "worst-wins: blocked beats all")
check(aggregate([rec(.working, pid: 1), rec(.yourTurn, pid: 2)], now: now, alive: allAlive) == .yourTurn,
      "your-turn beats working")
check(aggregate([], now: now) == .idle,
      "no sessions => idle")
check(aggregate([rec(.blocked, pid: 42), rec(.working, pid: 7)],
                now: now, alive: { $0 == 7 }) == .working,
      "dead pid excluded: stuck red cleared")

print("liveness:")
check(isLive(rec(.yourTurn, pid: nil, ageSeconds: 60), now: now, alive: allDead),
      "pid-less within TTL stays live")
check(!isLive(rec(.yourTurn, pid: nil, ageSeconds: defaultTTLSeconds + 1), now: now, alive: allDead),
      "pid-less past TTL expires")
check(isLive(rec(.yourTurn, pid: 99, ageSeconds: defaultTTLSeconds * 10), now: now, alive: allAlive),
      "live pid never expires by age (persist-until-closed)")

print("pid reuse:")
func fpRec(_ status: Status, pid: Int32, start: Double) -> SessionRecord {
    SessionRecord(sessionId: UUID().uuidString, status: status, pid: pid, pidStart: start,
                  updatedAt: now, cwd: nil)
}
check(isLive(fpRec(.yourTurn, pid: 802, start: 500), now: now,
             alive: allAlive, startTime: { _ in 500 }),
      "fingerprint matches: same process stays live")
check(!isLive(fpRec(.yourTurn, pid: 802, start: 500), now: now,
              alive: allAlive, startTime: { _ in 999 }),
      "fingerprint mismatch: recycled pid reads as dead")
check(isLive(fpRec(.working, pid: 802, start: 500), now: now,
             alive: allAlive, startTime: { _ in nil }),
      "unreadable start time stays lenient (not pruned)")
check(aggregate([fpRec(.yourTurn, pid: 802, start: 500), rec(.working, pid: 7)],
                now: now, alive: allAlive,
                startTime: { pid in pid == 7 ? 500 : 999 }) == .working,
      "stale your-turn on recycled pid no longer forces yellow")

print("interactive filter:")
check(!isLive(rec(.blocked, pid: 1, interactive: false), now: now, alive: allAlive),
      "headless session excluded even while alive")
check(isLive(rec(.working, pid: 1, interactive: true), now: now, alive: allAlive),
      "interactive session counts")
check(isLive(rec(.working, pid: 1, interactive: nil), now: now, alive: allAlive),
      "unknown interactivity treated as a window (backward compatible)")
check(aggregate([rec(.yourTurn, pid: 1, interactive: false),
                 rec(.working, pid: 2, interactive: true)],
                now: now, alive: allAlive) == .working,
      "headless your-turn (openclaw) no longer forces yellow over a real working window")

print("mute filter:")
func srec(_ id: String, _ status: Status) -> SessionRecord {
    SessionRecord(sessionId: id, status: status, pid: 1, updatedAt: now, cwd: nil)
}
let blockedA = srec("a", .blocked)
let workingB = srec("b", .working)

let muteBlocked = applyMutes([blockedA, workingB], mutes: ["a": .blocked])
check(muteBlocked.contributing.map(\.sessionId) == ["b"],
      "muted session excluded from the contributing set")
check(aggregate(muteBlocked.contributing, now: now, alive: allAlive) == .working,
      "muting the sole blocked session drops the Light to working")
check(muteBlocked.mutes["a"] == .blocked, "still-matching mute is retained")

let statusMoved = applyMutes([srec("a", .working), workingB], mutes: ["a": .blocked])
check(statusMoved.mutes["a"] == nil,
      "mute clears when status differs from the muted value (bind-to-value)")
check(statusMoved.contributing.count == 2, "a cleared-mute session contributes again")

let vanished = applyMutes([workingB], mutes: ["a": .blocked])
check(vanished.mutes["a"] == nil, "mute for a vanished session is dropped")

let twoYellow = applyMutes([srec("y1", .yourTurn), srec("y2", .yourTurn)], mutes: ["y1": .yourTurn])
check(aggregate(twoYellow.contributing, now: now, alive: allAlive) == .yourTurn,
      "muting one of two yellows leaves the Light yellow")

let allMuted = applyMutes([blockedA, srec("b2", .working)],
                          mutes: ["a": .blocked, "b2": .working])
check(aggregate(allMuted.contributing, now: now, alive: allAlive) == .idle,
      "muting every contributor dims the Light")

print("away mode:")
check(awayAggregate([rec(.working, pid: 1), rec(.yourTurn, pid: 2)], now: now, alive: allAlive) == .working,
      "away: a Working session beats Your Turn")
check(awayAggregate([rec(.working, pid: 1), rec(.yourTurn, pid: 2), rec(.blocked, pid: 3)],
                    now: now, alive: allAlive) == .blocked,
      "away: Blocked still wins")
check(awayAggregate([rec(.yourTurn, pid: 1), rec(.idle, pid: 2)], now: now, alive: allAlive) == .yourTurn,
      "away: no Working session falls back to Your Turn")
check(awayAggregate([rec(.working, pid: 42), rec(.yourTurn, pid: 7)],
                    now: now, alive: { $0 == 7 }) == .yourTurn,
      "away: a dead Working session does not keep the Light green")
check(awayAggregate([], now: now) == .idle, "away: nothing live => idle")
check(awayAggregate([rec(.working, pid: 1), rec(.yourTurn, pid: 2)],
                    now: now, minWorking: 2, alive: allAlive) == .yourTurn,
      "away threshold 2: one Working session is not enough")
check(awayAggregate([rec(.working, pid: 1), rec(.working, pid: 3), rec(.yourTurn, pid: 2)],
                    now: now, minWorking: 2, alive: allAlive) == .working,
      "away threshold 2: two Working sessions hold the Light green")
check(awayAggregate([rec(.working, pid: 1), rec(.working, pid: 42), rec(.yourTurn, pid: 2)],
                    now: now, minWorking: 2, alive: { $0 != 42 }) == .yourTurn,
      "away threshold 2: a dead Working session does not count")
check(awayAggregate([rec(.working, pid: 1), rec(.working, pid: 3), rec(.yourTurn, pid: 2), rec(.blocked, pid: 4)],
                    now: now, minWorking: 2, alive: allAlive) == .blocked,
      "away threshold 2: Blocked still wins")
check(awayAggregate([rec(.working, pid: 1), rec(.yourTurn, pid: 2)],
                    now: now, minWorking: 0, alive: allAlive) == .working,
      "away threshold below 1 is treated as 1")

print("focus candidate:")
check(focusCandidate(matching: .yourTurn, in: [
    rec(.yourTurn, changedAt: 500, cwd: "/a"),
    rec(.yourTurn, changedAt: 100, cwd: "/b"),
    rec(.blocked, changedAt: 1, cwd: "/c"),
]).map(\.cwd) == "/b",
      "oldest changedAt among matching-color candidates wins")
check(focusCandidate(matching: .yourTurn, in: [
    rec(.yourTurn, changedAt: 1, cwd: nil),
    rec(.yourTurn, changedAt: 500, cwd: "/b"),
]).map(\.cwd) == "/b",
      "cwd-less candidate skipped even though it's older, so the queue never gets stuck")
check(focusCandidate(matching: .working, in: [rec(.yourTurn, cwd: "/a")]) == nil,
      "no candidate of the requested color => nil")
check(focusCandidate(matching: .yourTurn, in: []) == nil,
      "no live sessions => nil")
check(focusCandidate(matching: .yourTurn, in: [
    rec(.yourTurn, ageSeconds: 10, cwd: "/a"),  // no changedAt: falls back to updatedAt (now - 10)
    rec(.yourTurn, changedAt: now - 5, cwd: "/b"),
]).map(\.cwd) == "/a",
      "missing changedAt (pre-upgrade record) falls back to updatedAt for ordering")

print("orphaned sessions:")
func orec(_ id: String, pid: Int32 = 1, start: Double? = 100) -> SessionRecord {
    SessionRecord(sessionId: id, status: .yourTurn, pid: pid, pidStart: start, updatedAt: now, cwd: nil)
}
let snap = GhosttyTTYSnapshot(ttys: ["/dev/ttys001"], takenAt: 500)
let ttyByPid: (Int32) -> String? = { $0 == 1 ? "/dev/ttys001" : "/dev/ttys005" }
let ghostty: (Int32) -> Bool = { _ in true }
func kept(_ r: [SessionRecord], snapshot: GhosttyTTYSnapshot? = snap,
          tty: @escaping (Int32) -> String? = ttyByPid,
          underGhostty: @escaping (Int32) -> Bool = ghostty) -> [String] {
    dropOrphans(r, snapshot: snapshot, tty: tty, underGhostty: underGhostty).map(\.sessionId)
}
check(kept([orec("open", pid: 1), orec("closed", pid: 2)]) == ["open"],
      "session on a tty no Ghostty terminal has is dropped")
check(kept([orec("closed", pid: 2)], snapshot: nil) == ["closed"],
      "no snapshot (Ghostty without tty support) keeps every session")
check(kept([orec("new", pid: 2, start: 600)]) == ["new"],
      "process started after the snapshot is kept until the next snapshot")
check(kept([orec("old", pid: 2, start: nil)]) == ["old"],
      "record without pidStart is kept")
check(kept([orec("vscode", pid: 2)], underGhostty: { _ in false }) == ["vscode"],
      "session outside Ghostty is kept")
check(kept([orec("unknown", pid: 2)], tty: { _ in nil }) == ["unknown"],
      "unreadable tty is kept")
check(kept([orec("closed", pid: 2)], snapshot: GhosttyTTYSnapshot(ttys: [], takenAt: 500)) == [],
      "Ghostty with no terminals open drops its sessions")

print("daemon pty (Claude Code 2.1.306):")
// Window `claude` 100 on ttys001 spawns `claude daemon run` 200 (no tty), which spawns
// `claude bg-pty-host` 300 (no tty), which spawns `claude bg-spare` 400 on ttys002, a pty the
// daemon made. The hooks run in 400. A closed-tab orphan 500 sits on ttys005 under zsh 501.
let chainParent: [Int32: Int32] = [400: 300, 300: 200, 200: 100, 100: 50, 50: 1, 500: 501, 501: 1]
let chainTTY: [Int32: String] = [400: "/dev/ttys002", 100: "/dev/ttys001", 50: "/dev/ttys001",
                                 500: "/dev/ttys005", 501: "/dev/ttys005"]
let parentOf: (Int32) -> Int32? = { chainParent[$0] }
let ttyOf: (Int32) -> String? = { chainTTY[$0] }
func keptChain(_ r: [SessionRecord], snapshot: GhosttyTTYSnapshot? = snap,
               tty: @escaping (Int32) -> String? = ttyOf,
               underGhostty: @escaping (Int32) -> Bool = ghostty) -> [String] {
    dropOrphans(r, snapshot: snapshot, tty: tty, parent: parentOf, underGhostty: underGhostty)
        .map(\.sessionId)
}
check(terminalTTY(of: 400, snapshot: snap, tty: ttyOf, parent: parentOf) == "/dev/ttys001",
      "terminal tty resolves through the daemon chain to the window's tty")
check(terminalTTY(of: 500, snapshot: snap, tty: ttyOf, parent: parentOf) == nil,
      "chain with no open Ghostty tty resolves to nil")
check(terminalTTY(of: 400, snapshot: snap, tty: ttyOf, parent: { _ in 400 }, maxHops: 3) == nil,
      "hop cap stops a parent cycle")
check(keptChain([orec("spare", pid: 400), orec("closed", pid: 500)]) == ["spare"],
      "session on a daemon pty whose ancestor sits on an open Ghostty tty is kept, orphan dropped")
check(keptChain([orec("closed", pid: 500)], snapshot: nil) == ["closed"],
      "no snapshot keeps every session")
check(keptChain([orec("new", pid: 500, start: 600)]) == ["new"],
      "process started after the snapshot is kept")
check(keptChain([orec("old", pid: 500, start: nil)]) == ["old"],
      "record without pidStart is kept")
check(keptChain([orec("vscode", pid: 500)], underGhostty: { _ in false }) == ["vscode"],
      "session outside Ghostty is kept")
check(keptChain([orec("unknown", pid: 300)]) == ["unknown"],
      "own tty unreadable with no ancestor tty is kept")

print("one record per terminal:")
func trec(_ id: String, _ status: Status, pid: Int32, ageSeconds: Double) -> SessionRecord {
    SessionRecord(sessionId: id, status: status, pid: pid, pidStart: 100,
                  updatedAt: now - ageSeconds, cwd: nil)
}
func collapsed(_ r: [SessionRecord], snapshot: GhosttyTTYSnapshot? = snap,
               underGhostty: @escaping (Int32) -> Bool = ghostty) -> [SessionRecord] {
    collapseSameTerminal(r, snapshot: snapshot, tty: ttyOf, parent: parentOf, underGhostty: underGhostty)
}
// The exact bug: the window process 100 keeps its pre-restart record stuck on working, while
// the hooks now report under the spare 400 on the same terminal.
let stale = trec("stale", .working, pid: 100, ageSeconds: 600)
let fresh = trec("fresh", .yourTurn, pid: 400, ageSeconds: 5)
check(collapsed([stale, fresh]).map(\.sessionId) == ["fresh"],
      "two records on the same terminal keep only the newer updatedAt")
check(collapsed([fresh, stale]).map(\.sessionId) == ["fresh"],
      "newest wins whatever the input order")
check(aggregate(collapsed([stale, fresh]), now: now, alive: allAlive, startTime: { _ in nil }) == .yourTurn,
      "stale working record no longer hides your-turn on the same terminal")
let other = trec("other", .idle, pid: 500, ageSeconds: 1)
let wide = GhosttyTTYSnapshot(ttys: ["/dev/ttys001", "/dev/ttys005"], takenAt: 500)
check(collapsed([fresh, other], snapshot: wide).map(\.sessionId) == ["fresh", "other"],
      "records on different terminals both survive")
check(collapsed([fresh, other]).map(\.sessionId) == ["fresh", "other"],
      "record with no resolvable terminal passes through")
check(collapsed([stale, fresh], snapshot: nil).map(\.sessionId) == ["stale", "fresh"],
      "no snapshot collapses nothing")
check(collapsed([stale, fresh], underGhostty: { _ in false }).map(\.sessionId) == ["stale", "fresh"],
      "sessions outside Ghostty are not collapsed")
let noPid = SessionRecord(sessionId: "nopid", status: .yourTurn, pid: nil, updatedAt: now, cwd: nil)
check(collapsed([stale, noPid]).map(\.sessionId) == ["stale", "nopid"],
      "record without a pid passes through")

print("auto-resume:")
check(willAutoResume(hookJSON: ["background_tasks": [["id": "x", "status": "running"]]]),
      "running background task => session resumes on its own")
check(willAutoResume(hookJSON: ["background_tasks": [["id": "x"]]]),
      "task with no status assumed running")
check(!willAutoResume(hookJSON: ["background_tasks": [["id": "x", "status": "completed"]]]),
      "completed background task does not hold green")
check(willAutoResume(hookJSON: ["session_crons": [["id": "c"]]]),
      "scheduled wakeup => session resumes on its own")
check(!willAutoResume(hookJSON: ["background_tasks": [], "session_crons": []]),
      "empty arrays => your turn")
check(!willAutoResume(hookJSON: ["session_id": "s"]),
      "payload without the arrays (older CLI) => your turn")

print("long-lived background tasks:")
let devServer: [String: Any] = [
    "id": "b1", "type": "shell", "status": "running",
    "description": "Restart the dev server on port 3009 in the background",
    "command": "PID=$(lsof -nP -tiTCP:3009 -sTCP:LISTEN | head -1); [ -n \"$PID\" ] && kill \"$PID\"; sleep 2; exec node_modules/.bin/next dev -p 3009",
]
let ciWatch: [String: Any] = [
    "id": "b2", "type": "shell", "status": "running",
    "description": "Wait for CI on the PR",
    "command": "gh pr checks 2448 --watch",
]
let subagent: [String: Any] = ["id": "b3", "type": "subagent", "status": "running", "agent_type": "Explore"]
check(!willAutoResume(hookJSON: ["background_tasks": [devServer]]),
      "a dev server never exits, so it does not hold green")
check(willAutoResume(hookJSON: ["background_tasks": [ciWatch]]),
      "a CI watch finishes, so it holds green")
check(willAutoResume(hookJSON: ["background_tasks": [devServer, ciWatch]]),
      "a CI watch next to a dev server still holds green")
check(willAutoResume(hookJSON: ["background_tasks": [subagent]]),
      "a subagent has no command and holds green")
check(willAutoResume(hookJSON: ["background_tasks": [["id": "b4", "type": "shell", "status": "running"]]]),
      "a shell task without a command keeps the benefit of the doubt")
for cmd in [
    "yarn dev", "npm run dev", "pnpm start", "bun run serve", "yarn storybook",
    "./node_modules/.bin/vite", "vite dev --port 5173", "nodemon server.js",
    "python manage.py runserver 0.0.0.0:8000", "docker compose up web", "docker-compose up",
    "python3 -m http.server 8080", "tail -f /var/log/syslog", "tail -n0 -F app.log",
    "yarn vitest --watch", "npx tsc --watch", "tsc -w -p .",
    "./dev", "cd /Users/me/fora-tools/.claude/worktrees/x && ./dev", "exec bin/dev --port 3005",
    "bash scripts/dev.sh",
] {
    check(isLongLived(command: cmd), "long-lived: \(cmd)")
}
for cmd in [
    "gh pr checks 2448 --watch", "scripts/ci_state.sh ForaTravel/fora-tools 2448 --wait",
    "yarn build", "vite build", "vite preview", "docker compose up -d web", "yarn test",
    "npx vitest run src/app", "tail -n 20 app.log", "npm run dev:build", "git push",
    "sleep 600 && echo done", "nextcloud dev", "yarn start-release-notes",
    "cd ~/Desktop/dev && yarn test", "git checkout dev", "./dev-build", "scripts/dev/seed.sh",
    "ls ./dev",
] {
    check(!isLongLived(command: cmd), "finishes: \(cmd)")
}

print("session title:")
let fm = FileManager.default
let titleRoot = fm.temporaryDirectory
    .appendingPathComponent("ctl-title-\(ProcessInfo.processInfo.globallyUniqueString)", isDirectory: true)
let projDir = titleRoot.appendingPathComponent("-Users-me-project", isDirectory: true)
try? fm.createDirectory(at: projDir, withIntermediateDirectories: true)

let titleSid = "11111111-2222-3333-4444-555555555555"
let transcript = """
{"type":"mode","sessionId":"\(titleSid)"}
{"type":"ai-title","aiTitle":"First title","sessionId":"\(titleSid)"}
{"type":"user"}
{"type":"ai-title","aiTitle":"Latest title","sessionId":"\(titleSid)"}
"""
try? transcript.write(to: projDir.appendingPathComponent("\(titleSid).jsonl"),
                      atomically: true, encoding: .utf8)

check(SessionTitle.read(sessionId: titleSid, projectsDir: titleRoot) == "Latest title",
      "reads the last ai-title in the transcript")
check(SessionTitle.read(sessionId: "no-such-id", projectsDir: titleRoot) == nil,
      "missing transcript => nil")
// Escape attempt: `..` resolves back to the real file on disk; sanitizing the id blocks it.
check(SessionTitle.read(sessionId: "../-Users-me-project/\(titleSid)", projectsDir: titleRoot) == nil,
      "path-separator id cannot escape the projects dir")

let noTitleSid = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
try? "{\"type\":\"user\"}".write(to: projDir.appendingPathComponent("\(noTitleSid).jsonl"),
                                 atomically: true, encoding: .utf8)
check(SessionTitle.read(sessionId: noTitleSid, projectsDir: titleRoot) == nil,
      "transcript without an ai-title => nil")

let desktopOrg = titleRoot.appendingPathComponent("desktop/acct/org", isDirectory: true)
try? fm.createDirectory(at: desktopOrg, withIntermediateDirectories: true)
try? "{\"sessionId\":\"local_abc\",\"title\":\"06 [blocked] Sidebar title\"}"
    .write(to: desktopOrg.appendingPathComponent("local_abc.json"), atomically: true, encoding: .utf8)
let desktopRoot = titleRoot.appendingPathComponent("desktop", isDirectory: true)
check(SessionTitle.readDesktop(hostSessionId: "local_abc", desktopDir: desktopRoot) == "06 [blocked] Sidebar title",
      "reads the desktop app's sidebar title")
check(SessionTitle.readDesktop(hostSessionId: "local_missing", desktopDir: desktopRoot) == nil,
      "missing desktop metadata => nil")
check(SessionTitle.readDesktop(hostSessionId: "../acct/org/local_abc", desktopDir: desktopRoot) == nil,
      "path-separator host id cannot escape the desktop dir")

try? fm.removeItem(at: titleRoot)

print("last placement:")
var memory = PlacementMemory()
let external = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
check(memory.placement(display: "ext", displayFrame: external) == nil,
      "no Light has sat on the display => nil")
memory.record(display: "ext", origin: CGPoint(x: 1612, y: 900), diameter: 40, displayFrame: external)
let same = memory.placement(display: "ext", displayFrame: external)
check(same?.origin == CGPoint(x: 1612, y: 900) && same?.diameter == 40,
      "same arrangement => same position and Lamp Diameter")
let movedLeft = CGRect(x: -2560, y: 200, width: 2560, height: 1440)
check(memory.placement(display: "ext", displayFrame: movedLeft)?.origin == CGPoint(x: -2460, y: 1100),
      "display moved in the arrangement => same offset inside the display")
memory.record(display: "ext", origin: CGPoint(x: 2000, y: 300), diameter: 64, displayFrame: external)
let latest = memory.placement(display: "ext", displayFrame: external)
check(latest?.origin == CGPoint(x: 2000, y: 300) && latest?.diameter == 64,
      "a later record replaces the earlier one")
check(memory.placement(display: "laptop", displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982)) == nil,
      "each display has its own Last Placement")
check(PlacementMemory(plist: memory.plist) == memory,
      "survives a save and a load")
check(PlacementMemory(plist: ["ext": ["x": 1.0, "y": 2.0]]).has(display: "ext") == false,
      "an entry with a missing field is dropped")
check(PlacementMemory(plist: nil) == PlacementMemory(),
      "nothing saved => empty")

print("light per display:")
check(reconcileLights(homes: ["laptop"], connected: ["laptop", "ext"], previous: ["laptop"])
        == LightReconcile(add: ["ext"], close: []),
      "a display I connect gets a Light")
check(reconcileLights(homes: ["laptop", "ext"], connected: ["laptop"], previous: ["laptop", "ext"])
        == LightReconcile(add: [], close: [1]),
      "the Light of a display I disconnect closes")
check(reconcileLights(homes: ["laptop", "ext", "ext"], connected: ["laptop"], previous: ["laptop", "ext"])
        == LightReconcile(add: [], close: [1, 2]),
      "every Light of a disconnected display closes")
check(reconcileLights(homes: ["laptop", "laptop"], connected: ["laptop"], previous: ["laptop"])
        == LightReconcile(add: [], close: []),
      "two Lights on a connected display both stay")
check(reconcileLights(homes: ["laptop", "ext"], connected: ["laptop", "ext"], previous: ["laptop"])
        == LightReconcile(add: [], close: []),
      "a new display that already has a Light gets no second one")
check(reconcileLights(homes: ["ext"], connected: ["laptop", "ext"], previous: ["laptop", "ext"])
        == LightReconcile(add: [], close: []),
      "a Light I closed by hand stays closed while its display stays connected")
check(reconcileLights(homes: ["laptop"], connected: ["laptop", "ext"], previous: [])
        == LightReconcile(add: ["ext"], close: []),
      "at launch each display without a Light gets one")
check(reconcileLights(homes: ["ext"], connected: ["laptop"], previous: ["ext"])
        == LightReconcile(add: ["laptop"], close: [0]),
      "lid opens as the only display disconnects => the Light moves to the laptop")
check(reconcileLights(homes: ["ext"], connected: ["laptop"], previous: ["laptop", "ext"])
        == LightReconcile(add: ["laptop"], close: [0]),
      "the last Light closes => the remaining display gets one")
check(reconcileLights(homes: ["laptop", "ext"], connected: [], previous: ["laptop", "ext"])
        == LightReconcile(add: [], close: []),
      "no connected display => nothing changes")
check(reconcileLights(homes: [nil, "ext"], connected: ["laptop"], previous: ["laptop", "ext"])
        == LightReconcile(add: [], close: [1]),
      "a Light with no Home Display is never closed")

print("app prompts:")
let utc = TimeZone(identifier: "UTC")!
// 2026-12-15 13:44:32 UTC
let promptAt: Double = 1_797_342_272
let emittedLine = "2026-12-15 13:44:32 [info] Emitted tool permission request req-1 for "
    + "mcp__Claude_Browser__preview_start in session local_aaa"
func prompts(_ lines: [String]) -> AppPrompts {
    var p = AppPrompts()
    for line in lines { p.ingest(line: line, timeZone: utc) }
    return p
}
check(prompts([emittedLine]).openSince(hostSessionId: "local_aaa") == promptAt,
      "an emitted permission request opens an App Prompt at the log time")
check(prompts([emittedLine]).openSince(hostSessionId: "local_bbb") == nil,
      "another Session has no App Prompt")
check(prompts([emittedLine,
               "2026-12-15 13:46:00 [info] Received permission response for req-1: once (tool: x)"])
        .openSince(hostSessionId: "local_aaa") == nil,
      "the response closes the App Prompt")
check(prompts([emittedLine,
               "2026-12-15 13:46:00 [info] Received permission response for req-9: once (tool: x)"])
        .openSince(hostSessionId: "local_aaa") == promptAt,
      "a response to another request leaves it open")
check(prompts([emittedLine,
               "2026-12-15 13:45:00 [info] Emitted tool permission request req-2 for AskUserQuestion in session local_aaa",
               "2026-12-15 13:46:00 [info] Received permission response for req-1: once (tool: x)"])
        .openSince(hostSessionId: "local_aaa") == promptAt + 28,
      "two open prompts: closing the first leaves the second")
check(prompts([emittedLine,
               "2026-12-15 13:50:00 [info] [Stop hook] Query completed for session local_aaa"])
        .openSince(hostSessionId: "local_aaa") == nil,
      "the end of the turn closes every App Prompt of the Session")
check(prompts([emittedLine, "2026-12-15 13:50:00 [info] Stopping session local_aaa"])
        .openSince(hostSessionId: "local_aaa") == nil,
      "a stopped Session has no App Prompt")
check(prompts([emittedLine,
               "2026-12-15 13:50:00 [info] [Stop hook] Query completed for session local_bbb",
               "2026-12-15 13:50:01 [info] Stopping shell PTY for session local_aaa",
               "2026-12-15 13:50:02 [info] LocalSessions.sendMessage: sessionId=local_aaa"])
        .openSince(hostSessionId: "local_aaa") == promptAt,
      "other Sessions and other log lines leave it open")
check(prompts(["garbage", "", "Emitted tool permission request", "2026 Emitted tool permission request a b c"])
        == AppPrompts(),
      "malformed lines are ignored")
check(isAppPromptLine(emittedLine) && !isAppPromptLine("2026-12-15 13:50:02 [info] LocalSessions.sendMessage: x"),
      "the cheap line filter keeps prompt lines only")

func hostRec(_ status: Status, host: String?, pidStart: Double? = nil) -> SessionRecord {
    SessionRecord(sessionId: "s-\(host ?? "none")", status: status, pid: 5, pidStart: pidStart,
                  updatedAt: now, cwd: "/x", changedAt: 10, hostSessionId: host)
}
let openPrompts = prompts([emittedLine])
let raised = applyAppPrompts([hostRec(.working, host: "local_aaa"), hostRec(.working, host: "local_bbb"),
                              hostRec(.working, host: nil)], prompts: openPrompts)
check(raised.map(\.status) == [.blocked, .working, .working],
      "only the Session with an open App Prompt becomes Blocked")
check(raised[0].changedAt == promptAt && raised[1].changedAt == 10,
      "a raised Session has waited since the prompt appeared")
check(applyAppPrompts([hostRec(.yourTurn, host: "local_aaa")], prompts: openPrompts)[0].status == .blocked,
      "an open App Prompt beats Your Turn")
check(applyAppPrompts([hostRec(.working, host: "local_aaa", pidStart: promptAt + 60)],
                      prompts: openPrompts)[0].status == .working,
      "a prompt older than the Session's process is ignored")
check(aggregate(applyAppPrompts([hostRec(.working, host: "local_aaa")], prompts: openPrompts),
                now: now, alive: allAlive) == .blocked,
      "the Light turns red for an App Prompt")

print("log tail:")
let tailDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("ctl-selftest-tail-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: tailDir, withIntermediateDirectories: true)
let tailLog = tailDir.appendingPathComponent("main.log")
func appendToLog(_ text: String) {
    if let handle = try? FileHandle(forWritingTo: tailLog) {
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
        try? handle.close()
    } else {
        try? Data(text.utf8).write(to: tailLog)
    }
}
let tail = LogTail(url: tailLog)
check(tail.readNewLines().isEmpty, "a missing log reads as no lines")
appendToLog("one\ntwo\nthr")
check(tail.readNewLines() == ["one", "two"], "complete lines only; the cut line waits")
appendToLog("ee\nfour\n")
check(tail.readNewLines() == ["three", "four"], "the next read joins the cut line and goes on")
check(tail.readNewLines().isEmpty, "nothing new reads as no lines")
try? FileManager.default.moveItem(at: tailLog, to: tailDir.appendingPathComponent("main1.log"))
appendToLog("fresh\n")
check(tail.readNewLines() == ["fresh"], "after a rotation reading starts at the top of the new log")
try? FileManager.default.removeItem(at: tailDir)

print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
