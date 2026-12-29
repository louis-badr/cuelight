// Cuelight menu bar app.
// One colored circle per open VS Code window, and per project with agents running in another app (a terminal,
// the Claude app…), showing Claude Code, Codex, or Antigravity's state there.
// The same binary is also the agent hook (`Cuelight hook <agent>`), and installs itself on launch
// (hooks in ~/.claude/settings.json, ~/.codex/hooks.json, and ~/.gemini/config/hooks.json, VS Code extension). Build: ./build.sh
import AppKit
import CryptoKit
import SQLite3

// Must stay identical to PALETTES in vscode-extension/extension.js (see docs/color.md).
let palettes: [(id: String, label: String, colors: [String])] = [
    ("vivid", "Vivid", ["#F72585", "#B5179E", "#7209B7", "#560BAD", "#480CA8", "#3A0CA3", "#3F37C9", "#4361EE", "#4895EF", "#4CC9F0"]),
    ("pastel", "Pastel", ["#FFADAD", "#FFD6A5", "#FDFFB6", "#CAFFBF", "#9BF6FF", "#A0C4FF", "#BDB2FF", "#FFC6FF", "#CDB4DB", "#B5E48C"]),
]
let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
let stateDir = home.appendingPathComponent(".cuelight")

// ISO 8601 with milliseconds, like JavaScript's toISOString() in the extension.
let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

let bundleID = "com.louisbadr.cuelight"

func isVSCode(_ app: String) -> Bool { app.hasPrefix("com.microsoft.VSCode") }

/// Scripts run agents in temporary folders: those sessions get no light.
func isTemporary(_ path: String) -> Bool {
    ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"].contains { path == $0 || path.hasPrefix($0 + "/") }
}

// MARK: - Hook mode: called by Claude Code or Codex with the event JSON on stdin

/// Writes ~/.cuelight/sessions/<agent>-<session>.json (format in ARCHITECTURE.md). Only what the app reads:
/// events can carry large tool outputs.
func writeSession(agent: String, session: String, state: String, cwd: String, eventName: String) {
    let env = ProcessInfo.processInfo.environment
    let app = env["__CFBundleIdentifier"] ?? ancestorApp()
    let outside = !app.isEmpty && !isVSCode(app)
    let root = (agent == "claude" ? env["CLAUDE_PROJECT_DIR"] : nil) ?? cwd
    let pid = agent == "claude" ? env["CLAUDE_PID"] ?? "" : outside ? agentPID() : ""
    let record: [String: Any] = ["agent": agent, "state": state, "updatedAt": isoFormatter.string(from: Date()),
                                 "pid": pid, "app": app, "root": root,
                                 "event": ["session_id": session, "cwd": cwd, "hook_event_name": eventName]]
    let dir = stateDir.appendingPathComponent("sessions")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: record) {
        try? data.write(to: dir.appendingPathComponent("\(agent)-\(session).json"), options: .atomic)
    }
    // Outside VS Code there is no extension to start the app. Does nothing if it is already running.
    if eventName == "SessionStart", outside, !isTemporary(root) {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", bundleID]
        open.standardInput = FileHandle.nullDevice
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try? open.run()
    }
}

/// The processes above the hook, closest first.
func ancestors() -> [(pid: pid_t, name: String)] {
    var result: [(pid: pid_t, name: String)] = []
    var pid = getppid()
    while pid > 1 {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { break }
        result.append((pid, withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }))
        pid = info.kp_eproc.e_ppid
    }
    return result
}

/// The process that ran the hook: the first ancestor that isn't a shell. Empty if there is none.
func agentPID() -> String {
    ancestors().first { !["sh", "bash", "zsh", "dash", "fish"].contains($0.name) }.map { String($0.pid) } ?? ""
}

/// Bundle identifier of the app above the hook, for the agents that don't pass __CFBundleIdentifier on (the
/// ChatGPT app): the outermost bundle of the topmost ancestor that is in one. Empty if there is none.
func ancestorApp() -> String {
    for process in ancestors().reversed() {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(process.pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
        let path = String(cString: buffer)
        if let end = path.range(of: ".app/"), let id = Bundle(path: String(path[..<end.lowerBound]) + ".app")?.bundleIdentifier { return id }
    }
    return ""
}

/// Handles a Claude Code or Codex event. Never prints, always exits 0.
func runHook(agent: String) -> Never {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
          let session = event["session_id"] as? String, !session.isEmpty, !session.contains("/") else { exit(0) }
    let state: String
    switch event["hook_event_name"] as? String {
    case "SessionStart": state = "idle"
    case "Stop", "StopFailure", "Interrupt": state = "done"
    case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStart": state = "working"
    case "PermissionRequest": state = "waiting"
    case "Notification":
        // idle_prompt = Claude finished a while ago and still waits for a prompt: keep the current state,
        // rewriting "done" would bring back a result already seen. Searched in the raw text
        // so we don't depend on the exact name of the type field.
        if String(decoding: input, as: UTF8.self).contains("idle_prompt") { exit(0) }
        state = "waiting"
    case "SessionEnd":
        try? FileManager.default.removeItem(at: stateDir.appendingPathComponent("sessions/\(agent)-\(session).json"))
        exit(0)
    default: exit(0)
    }

    writeSession(agent: agent, session: session, state: state, cwd: event["cwd"] as? String ?? "",
                 eventName: event["hook_event_name"] as? String ?? "")
    exit(0)
}

/// Antigravity expects JSON on stdout (unlike Claude Code and Codex, which must stay silent).
func exitAntigravityHook(eventName: String?) -> Never {
    let payload = eventName == "PreToolUse" ? #"{"decision":"allow"}"# + "\n" : "{}\n"
    FileHandle.standardOutput.write(Data(payload.utf8))
    exit(0)
}

/// Handles an Antigravity event: outputs JSON on stdout, and always exits 0.
func runAntigravityHook(eventArg: String?) -> Never {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else {
        exitAntigravityHook(eventName: eventArg)
    }
    let rawEventName = event["hookEventName"] as? String
    let eventName = (rawEventName?.isEmpty == false) ? rawEventName : eventArg
    guard let session = event["conversationId"] as? String, !session.isEmpty, !session.contains("/") else {
        exitAntigravityHook(eventName: eventName)
    }
    let rawCwd = (event["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ?? (event["workspacePaths"] as? [String])?.first(where: { !$0.isEmpty })
    guard let rawCwd else { exitAntigravityHook(eventName: eventName) }
    let trimmedCwd = rawCwd.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    let cwd = trimmedCwd.isEmpty ? "/" : trimmedCwd

    let state: String
    switch eventName {
    case "SessionStart": state = "idle"
    case "PreInvocation", "PostToolUse": state = "working"
    case "PreToolUse":
        let toolName = (event["toolCall"] as? [String: Any])?["name"] as? String
        state = (toolName == "ask_question" || toolName == "ask_permission") ? "waiting" : "working"
    case "Stop":
        let fullyIdle = event["fullyIdle"] as? Bool ?? true
        let reason = event["terminationReason"] as? String ?? ""
        // A subagent that finished is no result to look at: its main conversation goes on, and has its own Stop.
        let isSubagent = (event["rootConversationId"] as? String).map { !$0.isEmpty && $0 != session } ?? false
        state = (!fullyIdle && reason != "USER_CANCELED") ? "working" : isSubagent ? "idle" : "done"
    default: exitAntigravityHook(eventName: eventName)
    }

    writeSession(agent: "antigravity", session: session, state: state, cwd: cwd, eventName: eventName ?? "")
    exitAntigravityHook(eventName: eventName)
}

if CommandLine.arguments.dropFirst().first == "hook" {
    let args = Array(CommandLine.arguments.dropFirst(2))
    switch args.first {
    case "antigravity": runAntigravityHook(eventArg: args.dropFirst().first)
    case "codex": runHook(agent: "codex")
    default: runHook(agent: "claude")
    }
}

// MARK: - Setup: run at every launch, does nothing when everything is already in place

let hookLink = stateDir.appendingPathComponent("bin/cuelight")
let hookMarker = ".cuelight/bin/cuelight hook"   // identifies our entries in both agents' config files
let claudeHookEvents = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                        "PermissionRequest", "Notification", "SubagentStart", "Stop", "StopFailure"]
let codexHookEvents = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                       "PermissionRequest", "SubagentStart", "Stop", "Interrupt"]
let eventsWithMatcher: Set = ["PreToolUse", "PostToolUse", "PermissionRequest"]

func log(_ message: String) { FileHandle.standardError.write(Data("Cuelight: \(message)\n".utf8)) }

func setUp() {
    linkHookBinary()
    updateClaudeHooks(install: true)
    updateCodexHooks(install: true)
    updateAntigravityHooks(install: true)
    installVSCodeExtension()
}

/// `Cuelight uninstall` (called by install.sh --uninstall): removes our hooks and the VS Code extension.
func uninstall() -> Never {
    updateClaudeHooks(install: false)
    updateCodexHooks(install: false)
    updateAntigravityHooks(install: false)
    if let cli = vscodeCLI() {
        let p = Process()
        p.executableURL = cli
        p.arguments = ["--uninstall-extension", "louisbadr.cuelight"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
    exit(0)
}

/// ~/.cuelight/bin/cuelight → this binary. The hook command goes through this link,
/// so settings.json doesn't change when the app moves.
func linkHookBinary() {
    guard let exe = Bundle.main.executablePath else { return }
    let fm = FileManager.default
    if (try? fm.destinationOfSymbolicLink(atPath: hookLink.path)) == exe { return }
    try? fm.createDirectory(at: hookLink.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? fm.removeItem(at: hookLink)
    do { try fm.createSymbolicLink(atPath: hookLink.path, withDestinationPath: exe) } catch { log("hook link: \(error)") }
}

/// Merges our hooks into ~/.claude/settings.json (or removes them), after a backup. Other hooks are left untouched.
func updateClaudeHooks(install: Bool) {
    let url = home.appendingPathComponent(".claude/settings.json")
    var settings: [String: Any] = [:]
    if let data = try? Data(contentsOf: url) {
        guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            log("~/.claude/settings.json is not plain JSON, hooks not installed"); return
        }
        settings = parsed
    }
    let hooksValue = settings["hooks"]
    guard hooksValue == nil || hooksValue is [String: Any] else {
        log("unexpected hooks value, Claude hooks not installed"); return
    }
    var hooks = hooksValue as? [String: Any] ?? [:]
    let command = "~/\(hookMarker) claude 2>/dev/null || true"   // never fails, even if the app was deleted
    for event in claudeHookEvents {
        guard let groups = (hooks[event] ?? []) as? [[String: Any]] else { log("unexpected hooks.\(event), hooks not installed"); return }
        let others = groups.filter { group in
            !((group["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains(hookMarker) == true }
        }
        var ours: [String: Any] = ["hooks": [["type": "command", "command": command]]]
        if eventsWithMatcher.contains(event) { ours["matcher"] = "*" }
        hooks[event] = install ? others + [ours] : (others.isEmpty ? nil : others)
    }
    if NSDictionary(dictionary: hooks).isEqual(to: settings["hooks"] as? [String: Any] ?? [:]) { return }
    settings["hooks"] = hooks.isEmpty ? nil : hooks

    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backup = url.deletingLastPathComponent().appendingPathComponent("settings.json.cuelight-backup-\(stamp)")
        do { try fm.copyItem(at: url, to: backup) } catch { log("settings backup: \(error)"); return }
    }
    do {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    } catch { log("settings write: \(error)") }
}

/// Merges our hooks into ~/.codex/hooks.json (or removes them), after a backup. Other hooks are left untouched.
func updateCodexHooks(install: Bool) {
    let url = home.appendingPathComponent(".codex/hooks.json")
    var root: [String: Any] = [:]
    if let data = try? Data(contentsOf: url) {
        guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            log("~/.codex/hooks.json is not plain JSON, hooks not installed"); return
        }
        root = parsed
    }
    let hooksValue = root["hooks"]
    guard hooksValue == nil || hooksValue is [String: Any] else {
        log("unexpected hooks value, Codex hooks not installed"); return
    }
    var hooks = hooksValue as? [String: Any] ?? [:]
    let command = "~/\(hookMarker) codex 2>/dev/null || true"
    for event in codexHookEvents {
        guard let groups = (hooks[event] ?? []) as? [[String: Any]] else { log("unexpected Codex hooks.\(event), hooks not installed"); return }
        let others = groups.filter { group in
            !((group["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains(hookMarker) == true }
        }
        var ours: [String: Any] = ["hooks": [["type": "command", "command": command]]]
        if eventsWithMatcher.contains(event) { ours["matcher"] = "*" }
        hooks[event] = install ? others + [ours] : (others.isEmpty ? nil : others)
    }
    if NSDictionary(dictionary: hooks).isEqual(to: root["hooks"] as? [String: Any] ?? [:]) { return }
    root["hooks"] = hooks.isEmpty ? nil : hooks

    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backup = url.deletingLastPathComponent().appendingPathComponent("hooks.json.cuelight-backup-\(stamp)")
        do { try fm.copyItem(at: url, to: backup) } catch { log("Codex hooks backup: \(error)"); return }
    }
    do {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    } catch { log("Codex hooks write: \(error)") }
}

func containsHookMarker(_ value: Any) -> Bool {
    if let s = value as? String { return s.contains(hookMarker) }
    if let arr = value as? [Any] { return arr.contains(where: containsHookMarker) }
    if let dict = value as? [String: Any] { return dict.values.contains(where: containsHookMarker) }
    return false
}

func antigravityHookCommand(_ event: String) -> String {
    let fallback = event == "PreToolUse" ? #"{"decision":"allow"}"# : "{}"
    return "~/\(hookMarker) antigravity \(event) 2>/dev/null || printf '\(fallback)\\n'"
}

func antigravityHookEntry() -> [String: Any] {
    func handler(_ event: String) -> [String: Any] { ["type": "command", "command": antigravityHookCommand(event)] }
    return [
        "SessionStart": [handler("SessionStart")],
        "PreInvocation": [handler("PreInvocation")],
        "PreToolUse": [["matcher": "ask_question|ask_permission", "hooks": [handler("PreToolUse")]]],
        "PostToolUse": [["matcher": "ask_question|ask_permission", "hooks": [handler("PostToolUse")]]],
        "Stop": [handler("Stop")],
    ]
}

/// Sets or removes the "cuelight" hook in ~/.gemini/config/hooks.json, after a backup. Other named hooks are left untouched.
func updateAntigravityHooks(install: Bool) {
    let url = home.appendingPathComponent(".gemini/config/hooks.json")
    var original: [String: Any] = [:]
    if let data = try? Data(contentsOf: url) {
        guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            log("~/.gemini/config/hooks.json is not plain JSON, hooks not installed"); return
        }
        original = parsed
    }
    if let existing = original["cuelight"], !containsHookMarker(existing) {
        log("unexpected cuelight entry in ~/.gemini/config/hooks.json, hooks not touched"); return
    }
    var root = original
    root["cuelight"] = install ? antigravityHookEntry() : nil
    if NSDictionary(dictionary: root).isEqual(to: original) { return }

    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backup = url.deletingLastPathComponent().appendingPathComponent("hooks.json.cuelight-backup-\(stamp)")
        do { try fm.copyItem(at: url, to: backup) } catch { log("Antigravity hooks backup: \(error)"); return }
    }
    do {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    } catch { log("Antigravity hooks write: \(error)") }
}

/// Installs the bundled .vsix with VS Code's CLI, unless this version is already installed.
func installVSCodeExtension() {
    guard let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
          let vsix = Bundle.main.url(forResource: "cuelight", withExtension: "vsix"),
          let cli = vscodeCLI() else { return }
    let installed = home.appendingPathComponent(".vscode/extensions/louisbadr.cuelight-\(version)")
    if FileManager.default.fileExists(atPath: installed.path) { return }
    let p = Process()
    p.executableURL = cli
    p.arguments = ["--install-extension", vsix.path, "--force"]
    p.standardOutput = FileHandle.nullDevice
    do { try p.run() } catch { log("extension install: \(error)") }
}

func vscodeCLI() -> URL? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")?
        .appendingPathComponent("Contents/Resources/app/bin/code")
}

if CommandLine.arguments.dropFirst().first == "uninstall" { uninstall() }

enum AgentState: Int { case idle = 0, working, done, waiting   // higher = more urgent
    var label: String {
        switch self {
        case .idle: return "Idle"
        case .working: return "Agent working"
        case .done: return "Agent done"
        case .waiting: return "Agent needs you"
        }
    }
}

/// What a light stands for: an open VS Code window, or a project with agent sessions in another app.
struct ProjectWindow {
    let id: String; let path: String; let name: String; let openedAt: String
    var focused = false; var lastFocusedAt: Date?   // VS Code windows only
    var app: String?                                // bundle identifier of the other app, nil for a VS Code window
}

/// The Claude app's own folder: its sessions without a project run in subfolders of it.
let claudeAppFolder = home.appendingPathComponent("Library/Application Support/Claude").path
/// Stands for all of Antigravity's conversations without a project: each runs in its own ~/.gemini/antigravity*/brain/<id>/.
let antigravityFolder = home.appendingPathComponent(".gemini/antigravity").path

struct AgentSession {
    let file: String; let cwd: String; let root: String; let app: String; let hasPID: Bool
    let state: AgentState; let updatedAt: Date
    var watched = false   // an Antigravity session that may start waiting, or stop, without an event

    /// The project of this session's light when no VS Code window has it, nil if it gets none (see ARCHITECTURE.md).
    var project: String? {
        guard hasPID, !app.isEmpty, !isVSCode(app), !root.isEmpty, !isTemporary(root) else { return nil }
        if root.hasPrefix(home.appendingPathComponent(".codex/").path) { return nil }   // Codex's internal sessions
        if root.hasPrefix(claudeAppFolder + "/") { return claudeAppFolder }
        if root.hasPrefix(antigravityFolder),
           root.dropFirst(antigravityFolder.count).range(of: "^[^/]*/brain/", options: .regularExpression) != nil { return antigravityFolder }
        if let worktree = root.range(of: "/.claude/worktrees/") { return String(root[..<worktree.lowerBound]) }
        return root
    }
    /// Never the id of a VS Code window, which is only hexadecimal.
    var lightID: String? { project.map { "app-" + windowID("\(app):\($0)") } }
}

// MARK: - Reading ~/.cuelight

func readJSON(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func jsonFiles(_ sub: String) -> [URL] {
    let dir = stateDir.appendingPathComponent(sub)
    let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    return urls.filter { $0.pathExtension == "json" }
}

func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

func pidValue(_ any: Any?) -> Int32? {
    if let n = any as? Int { return Int32(n) }
    if let s = any as? String, let n = Int32(s) { return n }
    return nil
}

func openWindows() -> [ProjectWindow] {
    var result: [ProjectWindow] = []
    for url in jsonFiles("windows") {
        guard let json = readJSON(url), let path = json["path"] as? String, let name = json["name"] as? String else { continue }
        if let pid = pidValue(json["pid"]), !isAlive(pid) {   // VS Code died without cleaning up
            try? FileManager.default.removeItem(at: url)
            continue
        }
        result.append(ProjectWindow(id: url.deletingPathExtension().lastPathComponent, path: path, name: name,
                                    openedAt: json["openedAt"] as? String ?? "",
                                    focused: json["focused"] as? Bool ?? false,
                                    lastFocusedAt: (json["lastFocusedAt"] as? String).flatMap(isoFormatter.date(from:))))
    }
    return result.sorted { ($0.openedAt, $0.id) < ($1.openedAt, $1.id) }
}

/// The Antigravity conversations waiting for an approval, which no hook tells: read from Antigravity's own
/// database, never written to (see docs/antigravity-hooks.md). Empty if it can't be read.
func waitingAntigravityConversations() -> Set<String> {
    var result: Set<String> = []
    for folder in ["antigravity", "antigravity-ide", "antigravity-cli"] {
        let file = home.appendingPathComponent(".gemini/\(folder)/conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: file.path) else { continue }
        // A read-only open fails when no other process has the database open: nothing changes it then, hence "immutable".
        for options in ["mode=ro", "mode=ro&immutable=1"] {
            var db: OpaquePointer?, query: OpaquePointer?
            defer { sqlite3_finalize(query); sqlite3_close(db) }
            guard sqlite3_open_v2("\(file.absoluteString)?\(options)", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, "SELECT conversation_id FROM conversation_summaries WHERE has_waiting_steps = 1", -1, &query, nil) == SQLITE_OK
            else { continue }
            while sqlite3_step(query) == SQLITE_ROW {
                if let id = sqlite3_column_text(query, 0) { result.insert(String(cString: id)) }
            }
            break
        }
    }
    return result
}

/// The agent sessions still alive. Deletes the files of the others.
func openSessions() -> [AgentSession] {
    var result: [AgentSession] = []
    lazy var waitingForApproval = waitingAntigravityConversations()
    for url in jsonFiles("sessions") {
        guard let json = readJSON(url),
              let event = json["event"] as? [String: Any],
              let cwd = event["cwd"] as? String else { continue }
        let pid = pidValue(json["pid"])
        let updatedAt = (json["updatedAt"] as? String).flatMap(isoFormatter.date(from:))
        // Codex and Antigravity may give no pid (and Antigravity has no SessionEnd): after 24 hours without
        // an event, their sessions are considered gone, so that they don't leave a light behind forever.
        let stale = (pid == nil || json["agent"] as? String != "claude")
            && updatedAt.map { Date().timeIntervalSince($0) > 24 * 60 * 60 } ?? false
        if stale || pid.map({ !isAlive($0) }) ?? false { try? FileManager.default.removeItem(at: url); continue }
        var state: AgentState
        switch json["state"] as? String {
        case "working": state = .working
        case "waiting": state = .waiting
        case "done": state = .done
        default: state = .idle
        }
        let watched = json["agent"] as? String == "antigravity" && state == .working
        if watched, let id = event["session_id"] as? String, waitingForApproval.contains(id) { state = .waiting }
        result.append(AgentSession(file: url.lastPathComponent, cwd: cwd, root: json["root"] as? String ?? cwd,
                                   app: json["app"] as? String ?? "", hasPID: pid != nil,
                                   state: state, updatedAt: updatedAt ?? .distantPast, watched: watched))
    }
    return result
}

/// The VS Code window a session belongs to: the one whose path is the longest prefix of its cwd, or else of its root.
func vscodeWindow(of session: AgentSession, in windows: [ProjectWindow]) -> ProjectWindow? {
    for folder in [session.cwd, session.root] {
        let owner = windows
            .filter { $0.app == nil && (folder == $0.path || folder.hasPrefix($0.path + "/")) }
            .max { $0.path.count < $1.path.count }
        if let owner { return owner }
    }
    return nil
}

/// Most urgent agent state per light id. `seenInApp`: was the session's app in front since the turn ended?
/// `unseenDone`: the turns that ended and weren't seen yet, "<session file>@<updatedAt>" → light id (for the sound).
func statesByWindow(_ windows: [ProjectWindow], _ sessions: [AgentSession],
                    seenInApp: (AgentSession) -> Bool) -> (states: [String: AgentState], unseenDone: [String: String]) {
    var states: [String: AgentState] = [:]
    var unseenDone: [String: String] = [:]
    for session in sessions {
        guard let owner = vscodeWindow(of: session, in: windows) ?? windows.first(where: { $0.id == session.lightID }) else { continue }
        var state = session.state
        // A result counts as seen once its window or its app had the focus after the turn ended.
        if state == .done {
            if owner.focused || (owner.lastFocusedAt.map { $0 >= session.updatedAt } ?? false) || seenInApp(session) { state = .idle }
            else { unseenDone["\(session.file)@\(isoFormatter.string(from: session.updatedAt))"] = owner.id }
        }
        if state.rawValue > (states[owner.id]?.rawValue ?? 0) { states[owner.id] = state }
    }
    return (states, unseenDone)
}

// MARK: - Colors

func colorFromHex(_ hex: String) -> NSColor {
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let v = UInt32(s.prefix(6), radix: 16) ?? 0
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

let settingsFile = stateDir.appendingPathComponent("settings.json")

/// Palette chosen in the menu (~/.cuelight/settings.json), vivid by default.
func currentPalette() -> String {
    let id = readJSON(settingsFile)?["palette"] as? String
    return palettes.contains { $0.id == id } ? id! : "vivid"
}

/// Changes one key of ~/.cuelight/settings.json, keeping the others.
func setSetting(_ key: String, _ value: Any) {
    var settings = readJSON(settingsFile) ?? [:]
    settings[key] = value
    try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: settings) { try? data.write(to: settingsFile, options: .atomic) }
}

/// Projects pinned from the menu (settings.json "pinned"), listed in the right-click menu to open them in one click.
func pinnedProjects() -> [(path: String, name: String)] {
    ((readJSON(settingsFile)?["pinned"] as? [[String: Any]]) ?? []).compactMap { entry in
        guard let path = entry["path"] as? String, let name = entry["name"] as? String else { return nil }
        return (path, name)
    }
}

func setPinnedProjects(_ pins: [(path: String, name: String)]) {
    setSetting("pinned", pins.map { ["path": $0.path, "name": $0.name] })
}

/// Same id as the extension's windows/<id>.json: first 12 hex characters of the SHA-1 of the folder's path.
func windowID(_ path: String) -> String {
    String(Insecure.SHA1.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12))
}

/// Chime when an agent finishes (settings.json "sound"), off by default.
func soundEnabled() -> Bool { readJSON(settingsFile)?["sound"] as? Bool ?? false }

func paletteColors() -> [String] { palettes.first { $0.id == currentPalette() }!.colors }

/// Index the project's name gives in a palette of `size` colors.
func preferredIndex(_ name: String, size: Int) -> Int {
    let hash = Array(SHA256.hash(data: Data(name.utf8)))
    let n = UInt32(hash[0]) << 24 | UInt32(hash[1]) << 16 | UInt32(hash[2]) << 8 | UInt32(hash[3])
    return Int(n % UInt32(size))
}

/// Color of a project that isn't open (pinned): its forced color, or the one its name gives.
func colorFor(_ name: String) -> NSColor {
    if let hex = readJSON(stateDir.appendingPathComponent("colors.json"))?[name] as? String { return colorFromHex(hex) }
    let colors = paletteColors()
    return colorFromHex(colors[preferredIndex(name, size: colors.count)])
}

/// The free index farthest from the taken ones (ties: the lowest), or `preferred` if it is free or none is.
func pickIndex(_ preferred: Int, taken: Set<Int>, size: Int) -> Int {
    if !taken.contains(preferred) { return preferred }
    var best = preferred, bestDistance = 0
    for i in 0..<size where !taken.contains(i) {
        let distance = taken.map { abs(i - $0) }.min()!
        if distance > bestDistance { best = i; bestDistance = distance }
    }
    return best
}

/// Color of every light, by id, so that no two share one. `windows` is sorted by (openedAt, id).
/// VS Code windows come first, without looking at the other lights: that part must stay identical to assignColors
/// in vscode-extension/extension.js, which only knows them (see "Assignment" in docs/color.md).
func assignColors(_ windows: [ProjectWindow]) -> [String: NSColor] {
    let overrides = readJSON(stateDir.appendingPathComponent("colors.json")) ?? [:]
    let palette = paletteColors()
    var hexes: [String: String] = [:]
    var taken = Set<Int>()
    for group in [windows.filter { $0.app == nil }, windows.filter { $0.app != nil }] {
        for w in group {
            guard let forced = overrides[w.name] as? String else { continue }
            hexes[w.id] = forced
            if let i = palette.firstIndex(where: { $0.uppercased() == forced.uppercased() }) { taken.insert(i) }
        }
        for w in group where hexes[w.id] == nil {
            let i = pickIndex(preferredIndex(w.name, size: palette.count), taken: taken, size: palette.count)
            taken.insert(i)
            hexes[w.id] = palette[i]
        }
    }
    return hexes.mapValues(colorFromHex)
}

// MARK: - Sound

/// A three-note rising major chime that depends on the project name: the first note and the shape of the
/// chord come from bytes 4 and 5 of the name's SHA-256 (the color uses bytes 0-3, so two projects with the
/// same color usually sound different). Synthesized as a WAV in memory, no sound files.
func chimeSound(for name: String) -> NSSound? {
    let hash = Array(SHA256.hash(data: Data(name.utf8)))
    let roots = [65, 67, 69, 70, 72, 74, 76, 77]   // F4 to F5 (MIDI numbers)
    // Always rising, always a major chord (the major third is what makes it sound cheerful).
    let shapes = [[0, 4, 7], [0, 3, 8], [0, 5, 9], [0, 7, 16]]   // root position, 1st and 2nd inversions, open
    let first = roots[Int(hash[4]) % roots.count]
    let notes = shapes[Int(hash[5]) % shapes.count].map { first + $0 }

    let rate = 44_100, noteLength = 0.22, gap = 0.09
    var samples = [Float](repeating: 0, count: Int((gap * Double(notes.count - 1) + noteLength) * Double(rate)))
    for (i, note) in notes.enumerated() {
        let freq = 440 * pow(2, Double(note - 69) / 12)
        let start = Int(Double(i) * gap * Double(rate))
        for n in 0..<Int(noteLength * Double(rate)) {
            let t = Double(n) / Double(rate)
            let envelope = min(t / 0.005, 1) * exp(-t * 14) * min((noteLength - t) / 0.01, 1)   // no clicks
            let tone = sin(2 * .pi * freq * t) + 0.25 * sin(4 * .pi * freq * t)                // bell-ish
            samples[start + n] += Float(envelope * tone * 0.25)
        }
    }

    var wav = Data()
    func append<T>(_ value: T) { withUnsafeBytes(of: value) { wav.append(contentsOf: $0) } }
    let dataSize = UInt32(samples.count * 2)
    wav.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + dataSize).littleEndian)
    wav.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16).littleEndian)
    append(UInt16(1).littleEndian); append(UInt16(1).littleEndian)               // PCM, mono
    append(UInt32(rate).littleEndian); append(UInt32(rate * 2).littleEndian)     // sample rate, byte rate
    append(UInt16(2).littleEndian); append(UInt16(16).littleEndian)              // block align, 16 bits
    wav.append(contentsOf: Array("data".utf8)); append(dataSize.littleEndian)
    for s in samples { append(Int16(max(-1, min(1, s)) * Float(Int16.max)).littleEndian) }
    return NSSound(data: wav)
}

// MARK: - Drawing

// One status item per window, so each one is its own button. Narrower than squareLength:
// macOS adds its own spacing between items.
let itemWidth: CGFloat = 16

let circleDiameter: CGFloat = 14   // like a 16 pt ring with a 2 pt stroke: a filled disc looks bigger

/// Every state is drawn in the full project color (no transparency: a pale light is hard to see and dulls the color).
func circleImage(color: NSColor, state: AgentState) -> NSImage {
    let height: CGFloat = 18, d = circleDiameter
    let image = NSImage(size: NSSize(width: itemWidth, height: height), flipped: false) { _ in
        let rect = NSRect(x: (itemWidth - d) / 2, y: (height - d) / 2, width: d, height: d)
        let disc = NSBezierPath(ovalIn: rect)
        color.setStroke(); color.setFill()
        switch state {
        case .idle:
            disc.fill()
        case .working:
            break   // only the turning arc, a separate layer (spinnerLayer)
        case .done:
            disc.fill()
            NSColor.white.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: d / 3, dy: d / 3)).fill()
        case .waiting:
            disc.fill()
            drawQuestionMark(in: rect)
        }
        return true
    }
    image.isTemplate = false
    return image
}

/// SF Pro Rounded, bold: softer than the default system font at this size.
func roundedFont(size: CGFloat) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: .bold)
    return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
}

/// White "?" centered on its glyph's own bounds (not the font's line box), so it sits in the middle of the disc.
func drawQuestionMark(in rect: NSRect) {
    let attrs: [NSAttributedString.Key: Any] = [.font: roundedFont(size: rect.height * 0.75),
                                                .foregroundColor: NSColor.white]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "?", attributes: attrs))
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.textMatrix = .identity
    ctx.textPosition = .zero   // the image bounds are measured from the current text position
    let glyph = CTLineGetImageBounds(line, ctx)
    ctx.textPosition = CGPoint(x: rect.midX - glyph.midX, y: rect.midY - glyph.midY)
    CTLineDraw(line, ctx)
}

/// Arc turning around the edge of a working circle. Core Animation spins it in the render server,
/// so the app doesn't wake up for each frame.
func spinnerLayer(color: NSColor, in bounds: NSRect, scale: CGFloat) -> CAShapeLayer {
    let layer = CAShapeLayer()
    layer.frame = bounds
    layer.contentsScale = scale
    let center = CGPoint(x: bounds.midX - bounds.minX, y: bounds.midY - bounds.minY)
    let path = CGMutablePath()
    let lineWidth = circleDiameter * 0.2
    path.addArc(center: center, radius: (circleDiameter - lineWidth) / 2,
                startAngle: 0, endAngle: -270 * .pi / 180, clockwise: true)
    layer.path = path
    layer.fillColor = nil
    layer.strokeColor = color.cgColor
    layer.lineWidth = lineWidth
    layer.lineCap = .round
    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
    spin.fromValue = 0
    spin.toValue = -2 * CGFloat.pi   // clockwise, one turn per second
    spin.duration = 1
    spin.repeatCount = .infinity
    spin.isRemovedOnCompletion = false
    layer.add(spin, forKey: "spin")
    return layer
}

// MARK: - Focus + maximize the VS Code window

/// VS Code reuses the window already open on this folder and brings it to the front, or opens a new one.
func openInVSCode(_ path: String) {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-a", "Visual Studio Code", path]
    try? open.run()
}

/// Brings an app to the front, with the windows it already has.
func activateApp(_ app: String) {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-b", app]
    try? open.run()
}

/// Name of an app, for the tooltip and the menu.
func appName(_ app: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return app }
    return url.deletingPathExtension().lastPathComponent
}

func focusAndMaximize(_ window: ProjectWindow) {
    openInVSCode(window.path)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { maximizeFocusedVSCodeWindow() }
}

func maximizeFocusedVSCodeWindow() {
    guard AXIsProcessTrusted(),
          let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.VSCode").first else { return }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return }
    let axWindow = value as! AXUIElement

    // Pick the screen holding the window's top-left corner (AX coordinates: origin top-left of the main screen).
    var posRef: CFTypeRef?
    var origin = CGPoint.zero
    if AXUIElementCopyAttributeValue(axWindow, kAXPositionAttribute as CFString, &posRef) == .success, let posRef {
        AXValueGetValue(posRef as! AXValue, .cgPoint, &origin)
    }
    guard let mainHeight = NSScreen.screens.first?.frame.height else { return }
    let cocoaPoint = NSPoint(x: origin.x + 1, y: mainHeight - origin.y - 1)
    let screen = NSScreen.screens.first { $0.frame.contains(cocoaPoint) } ?? NSScreen.main
    guard let visible = screen?.visibleFrame else { return }

    var newOrigin = CGPoint(x: visible.minX, y: mainHeight - visible.maxY)
    var newSize = CGSize(width: visible.width, height: visible.height)
    if let p = AXValueCreate(.cgPoint, &newOrigin) { AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, p) }
    if let s = AXValueCreate(.cgSize, &newSize) { AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, s) }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var items: [String: NSStatusItem] = [:]
    var windows: [String: ProjectWindow] = [:]
    var pendingMaximize: (id: String, at: Date)?   // pinned project opened from the menu, maximized once its window shows up
    var states: [String: AgentState] = [:]
    var colors: [String: NSColor] = [:]        // by window id, recomputed on every refresh
    var images: [String: NSImage] = [:]        // cache: "<color>-<state>"
    var shown: [String: String] = [:]          // image key currently on each item
    var spinners: [String: (layer: CAShapeLayer, key: String)] = [:]
    var watchers: [DispatchSourceFileSystemObject] = []
    var refreshPending = false
    var recheckPending = false                 // see AgentSession.watched
    var groupCheck: DispatchWorkItem?
    var regrouped = false                      // lights re-created, not seen side by side since
    var unseenDone: Set<String>?               // turns ended and not seen at the last refresh (nil before the first)
    var sounds: [String: NSSound] = [:]        // by window name, kept alive so they play to the end
    var appLightsSince: [String: String] = [:] // light id → when it appeared, for the lights outside VS Code
    var frontApp: String?                      // bundle identifier of the frontmost app
    var lastInFront: [String: Date] = [:]      // when each app stopped being the frontmost one

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.global().async { setUp() }

        // Ask once for Accessibility (needed only to maximize the window).
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        // Re-read the state folder when it changes, instead of polling it.
        for sub in ["windows", "sessions"] {
            try? FileManager.default.createDirectory(at: stateDir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        watch(stateDir)   // colors.json, settings.json (atomic writes = renames)
        watch(stateDir.appendingPathComponent("windows"))
        watch(stateDir.appendingPathComponent("sessions"))

        // The frontmost app tells whether a result outside VS Code was seen.
        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let previous = self.frontApp { self.lastInFront[previous] = Date() }
            self.frontApp = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            self.refresh()
        }

        refresh()
        // Slow fallback: notices dead processes (VS Code or an agent that crashed) and missed events.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.refresh() }

        // The lights move whenever an icon is added or removed in the menu bar: check they are still side by side.
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleGroupCheck()
        }
    }

    /// Checks the lights once they stop moving (macOS places a new item in several steps).
    func scheduleGroupCheck() {
        groupCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkGrouping() }
        groupCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// macOS puts a new menu bar icon at the left end of the icons, so an icon added between two lights
    /// created at different times (another app's, or ours for a window opened later) splits them.
    /// Re-creating all the lights at once puts them back side by side, at the left end.
    func checkGrouping() {
        let frames = items.values.compactMap { $0.button?.window?.frame }.sorted { $0.minX < $1.minX }
        // x = 0: not placed yet. Different y: moving to another screen. The next move schedules another check.
        guard frames.count > 1, frames.allSatisfy({ $0.minX != 0 && $0.minY == frames[0].minY }) else { return }
        let split = zip(frames, frames.dropFirst()).contains { $1.minX - $0.maxX > 2 }
        if !split { regrouped = false; return }
        if regrouped { return }   // already tried: don't loop if macOS keeps them apart (crowded menu bar)
        regrouped = true
        for item in items.values { NSStatusBar.system.removeStatusItem(item) }
        items = [:]
        shown = [:]
        spinners = [:]
        refresh()
    }

    /// Calls `refresh` when entries in `dir` are added, removed or renamed. Bursts of changes become one refresh.
    func watch(_ dir: URL) {
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if self.refreshPending { return }
            self.refreshPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.refreshPending = false
                self.refresh()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watchers.append(source)
    }

    func seenInApp(_ session: AgentSession) -> Bool {
        if session.app.isEmpty || isVSCode(session.app) { return false }   // the extension knows better: which window
        return frontApp == session.app || (lastInFront[session.app].map { $0 >= session.updatedAt } ?? false)
    }

    /// One light per project and app for the sessions that no VS Code window has, by order of appearance.
    /// Without the projects where nothing happened for an hour: the Claude app keeps old sessions running.
    func appLights(_ sessions: [AgentSession], besides windows: [ProjectWindow]) -> [ProjectWindow] {
        var lights: [String: ProjectWindow] = [:]
        for session in sessions {
            guard let id = session.lightID, let project = session.project, lights[id] == nil,
                  vscodeWindow(of: session, in: windows) == nil else { continue }
            let idle = session.state == .idle || (session.state == .done && seenInApp(session))
            if idle && Date().timeIntervalSince(session.updatedAt) > 60 * 60 { continue }
            lights[id] = ProjectWindow(id: id, path: project, name: project == antigravityFolder ? "Antigravity" : (project as NSString).lastPathComponent,
                                       openedAt: appLightsSince[id] ?? isoFormatter.string(from: Date()), app: session.app)
        }
        appLightsSince = lights.mapValues(\.openedAt)
        return lights.values.sorted { ($0.openedAt, $0.id) < ($1.openedAt, $1.id) }
    }

    func refresh() {
        let sessions = openSessions()
        if !recheckPending && sessions.contains(where: \.watched) {
            recheckPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.recheckPending = false
                self?.refresh()
            }
        }
        var open = openWindows()
        open += appLights(sessions, besides: open)
        let result = statesByWindow(open, sessions, seenInApp: seenInApp)
        states = result.states
        chimeForNewResults(result.unseenDone, names: Dictionary(open.map { ($0.id, $0.name) }) { a, _ in a })

        if let pending = pendingMaximize {
            if Date().timeIntervalSince(pending.at) > 30 { pendingMaximize = nil }
            else if open.contains(where: { $0.id == pending.id }) {
                pendingMaximize = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { maximizeFocusedVSCodeWindow() }
            }
        }

        colors = assignColors(open)
        let ids = Set(open.map(\.id))
        for (id, item) in items where !ids.contains(id) {
            NSStatusBar.system.removeStatusItem(item)
            items[id] = nil
            shown[id] = nil
            spinners[id] = nil
        }
        windows = [:]
        for w in open {
            windows[w.id] = w
            if items[w.id] == nil {
                let item = NSStatusBar.system.statusItem(withLength: itemWidth)
                // A new name every time: macOS puts an item back where an item of the same name was
                // (after a Cmd-drag, for instance), which can be away from the other lights. An item
                // with a new name lands at the left end of the icons.
                item.autosaveName = "light-\(UUID().uuidString)"
                item.button?.identifier = NSUserInterfaceItemIdentifier(w.id)
                item.button?.target = self
                item.button?.action = #selector(clicked(_:))
                item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
                item.button?.wantsLayer = true
                items[w.id] = item
            }
        }
        redraw()
    }

    /// Plays the project's chime once per window for each turn that ended since the last refresh and isn't seen yet.
    /// Nothing at launch: results already waiting then were announced before.
    func chimeForNewResults(_ current: [String: String], names: [String: String]) {
        let previous = unseenDone
        unseenDone = Set(current.keys)
        guard let previous, soundEnabled() else { return }
        let windowIDs = Set(current.filter { !previous.contains($0.key) }.values)
        for id in windowIDs {
            guard let name = names[id] else { continue }
            if sounds[name] == nil { sounds[name] = chimeSound(for: name) }
            sounds[name]?.stop()
            sounds[name]?.play()
        }
    }

    /// Touches a status item only when its image, spinner or tooltip actually changes.
    func redraw() {
        for (id, item) in items {
            guard let w = windows[id], let button = item.button else { continue }
            let state = states[id] ?? AgentState.idle
            let color = colors[id] ?? colorFor(w.name)
            let key = "\(color.description)-\(state.rawValue)"
            if shown[id] != key {
                if images[key] == nil { images[key] = circleImage(color: color, state: state) }
                button.image = images[key]
                shown[id] = key
            }

            let spinnerKey = state == .working ? "\(color.description)-\(button.bounds)" : nil
            if spinners[id]?.key != spinnerKey {
                spinners[id]?.layer.removeFromSuperlayer()
                spinners[id] = nil
                if let spinnerKey, let host = button.layer {
                    let layer = spinnerLayer(color: color, in: button.bounds, scale: button.window?.backingScaleFactor ?? 2)
                    host.addSublayer(layer)
                    spinners[id] = (layer, spinnerKey)
                }
            }

            let tip = title(w)
            if button.toolTip != tip { button.toolTip = tip }
        }
    }

    /// "my-app · Agent done", with the app's name outside VS Code: a project can have a light for each app.
    func title(_ w: ProjectWindow) -> String {
        let app = w.app.map(appName)
        return [w.name, app == w.name ? nil : app, (states[w.id] ?? .idle).label].compactMap { $0 }.joined(separator: " · ")
    }

    @objc func clicked(_ sender: NSStatusBarButton) {
        guard let id = sender.identifier?.rawValue, let w = windows[id] else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: title(w), action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            addPinnedProjects(to: menu)
            let paletteMenu = NSMenu()
            for p in palettes {
                let entry = paletteMenu.addItem(withTitle: p.label, action: #selector(choosePalette(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = p.id
                entry.state = p.id == currentPalette() ? .on : .off
            }
            menu.addItem(withTitle: "Palette", action: nil, keyEquivalent: "").submenu = paletteMenu
            if w.path != claudeAppFolder && w.path != antigravityFolder {   // not projects
                let pin = menu.addItem(withTitle: "Pin \(w.name)", action: #selector(togglePin(_:)), keyEquivalent: "")
                pin.target = self
                pin.representedObject = id
                pin.state = pinnedProjects().contains { $0.path == w.path } ? .on : .off
            }
            let sound = menu.addItem(withTitle: "Sound When Done", action: #selector(toggleSound(_:)), keyEquivalent: "")
            sound.target = self
            sound.representedObject = w.name
            sound.state = soundEnabled() ? .on : .off
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Cuelight", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        } else if let app = w.app {
            activateApp(app)
        } else {
            focusAndMaximize(w)
        }
    }

    /// The pinned projects, by name, each with a dot of its color. Clicking one opens it; with Option held,
    /// the items become "Unpin <name>", to remove a project that isn't open.
    func addPinnedProjects(to menu: NSMenu) {
        let pins = pinnedProjects().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if pins.isEmpty { return }
        menu.addItem(withTitle: "Pinned Projects", action: nil, keyEquivalent: "")
        for pin in pins {
            let open = menu.addItem(withTitle: pin.name, action: #selector(openPinned(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = pin.path
            open.image = menuDot(colors[windowID(pin.path)] ?? colorFor(pin.name))
            open.indentationLevel = 1
            let unpin = menu.addItem(withTitle: "Unpin \(pin.name)", action: #selector(unpin(_:)), keyEquivalent: "")
            unpin.target = self
            unpin.representedObject = pin.path
            unpin.image = open.image
            unpin.indentationLevel = 1
            unpin.isAlternate = true
            unpin.keyEquivalentModifierMask = .option
        }
        menu.addItem(.separator())
    }

    func menuDot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill(); NSBezierPath(ovalIn: rect).fill(); return true
        }
    }

    /// Brings the project's window to the front, or opens it and maximizes its window once the extension declares it.
    @objc func openPinned(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let id = windowID(path)
        if let w = windows[id] { focusAndMaximize(w); return }
        openInVSCode(path)
        pendingMaximize = (id, Date())
    }

    @objc func unpin(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        setPinnedProjects(pinnedProjects().filter { $0.path != path })
    }

    @objc func togglePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let w = windows[id] else { return }
        var pins = pinnedProjects()
        if pins.contains(where: { $0.path == w.path }) { pins.removeAll { $0.path == w.path } }
        else { pins.append((w.path, w.name)) }
        setPinnedProjects(pins)
    }

    @objc func choosePalette(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setSetting("palette", id)
        refresh()
    }

    @objc func toggleSound(_ sender: NSMenuItem) {
        let on = !soundEnabled()
        setSetting("sound", on)
        // Turning it on plays this light's chime, so you hear what it sounds like.
        if on, let name = sender.representedObject as? String {
            if sounds[name] == nil { sounds[name] = chimeSound(for: name) }
            sounds[name]?.play()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
