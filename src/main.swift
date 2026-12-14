import AppKit
import SwiftUI
import SQLite3
import UniformTypeIdentifiers

// MARK: - Models

enum Harness: String, Codable, CaseIterable {
    case claude = "Claude"
    case codex = "Codex"
    case antigravity = "Antigravity"

    var badgeText: String {
        switch self {
        case .claude: return "CL"
        case .codex: return "CX"
        case .antigravity: return "AG"
        }
    }

    var color: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.25, green: 0.72, blue: 0.58)
        case .antigravity: return Color(red: 0.42, green: 0.56, blue: 0.96)
        }
    }

    var appNames: [String] {
        switch self {
        case .claude: return ["Claude", "Claude Magpie"]
        case .codex: return ["Codex", "OpenAI Codex", "ChatGPT"]
        case .antigravity: return ["Antigravity", "Google Antigravity"]
        }
    }

    var appPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch self {
        case .claude:
            return [
                "\(home)/Applications/Claude Magpie.app",
                "/Applications/Claude Magpie.app",
                "/Applications/Claude.app",
                "\(home)/Applications/Claude.app"
            ]
        case .codex:
            return [
                "/Applications/Codex.app",
                "\(home)/Applications/Codex.app",
                "/Applications/ChatGPT.app",
                "\(home)/Applications/ChatGPT.app"
            ]
        case .antigravity:
            return [
                "/Applications/Antigravity.app",
                "\(home)/Applications/Antigravity.app"
            ]
        }
    }

    private static var iconCache: [Harness: NSImage] = [:]

    var appIcon: NSImage? {
        if let cached = Harness.iconCache[self] {
            return cached
        }
        for path in appPaths where FileManager.default.fileExists(atPath: path) {
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 36, height: 36)
            Harness.iconCache[self] = img
            return img
        }
        return nil
    }
}

struct HarnessLogoView: View {
    let harness: Harness
    var size: CGFloat = 18

    var body: some View {
        if let nsImage = harness.appIcon {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            Text(harness.badgeText)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(harness.color.opacity(0.85)))
        }
    }
}

enum SessionStatus: Int, Comparable {
    case waiting = 0   // Needs attention (result ready / waiting for user)
    case working = 1   // Actively generating / running tools

    static func < (lhs: SessionStatus, rhs: SessionStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .waiting: return "Waiting"
        case .working: return "Working"
        }
    }

    var dotColor: Color {
        switch self {
        case .waiting: return Color(red: 0.98, green: 0.75, blue: 0.18)
        case .working: return Color(red: 0.22, green: 0.84, blue: 0.46)
        }
    }
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    let harness: Harness
    let project: String
    let title: String
    let lastQuery: String?
    let status: SessionStatus
    let updatedAt: Date

    var dismissKey: String {
        "\(harness.rawValue):\(id)"
    }
}

// MARK: - Dismissed Store (Todo persistence)

final class DismissedStore {
    private let fileURL: URL
    // Maps dismissKey -> dismissedAt (unix timestamp). If session updates after dismissedAt, it resurfaces.
    private var dismissed: [String: TimeInterval] = [:]

    init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tether")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("dismissed.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else { return }
        dismissed = dict
    }

    private func save() {
        if let data = try? JSONEncoder().encode(dismissed) {
            try? data.write(to: fileURL)
        }
    }

    func markDone(_ session: AgentSession) {
        dismissed[session.dismissKey] = Date().timeIntervalSince1970
        save()
    }

    func markAllDone(_ sessions: [AgentSession]) {
        let now = Date().timeIntervalSince1970
        for s in sessions {
            dismissed[s.dismissKey] = now
        }
        save()
    }

    func clearAll() {
        dismissed.removeAll()
        save()
    }

    func isDismissed(_ session: AgentSession) -> Bool {
        guard let dismissedAt = dismissed[session.dismissKey] else { return false }
        // Resurface automatically if the session had new activity after being marked done
        return session.updatedAt.timeIntervalSince1970 <= dismissedAt + 1.0
    }
}

// MARK: - Order Store (Stable list order + drag-and-drop persistence)

final class OrderStore {
    private let fileURL: URL
    private var order: [String] = []

    init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tether")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("order.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return }
        order = arr
    }

    private func save() {
        if let data = try? JSONEncoder().encode(order) {
            try? data.write(to: fileURL)
        }
    }

    func ordered(_ sessions: [AgentSession]) -> [AgentSession] {
        var indexMap: [String: Int] = [:]
        for (idx, key) in order.enumerated() {
            indexMap[key] = idx
        }

        // Preserve existing order; append any newly discovered sessions in stable creation/update order
        var known: [AgentSession] = []
        var newcomers: [AgentSession] = []
        for s in sessions {
            if indexMap[s.dismissKey] != nil {
                known.append(s)
            } else {
                newcomers.append(s)
            }
        }

        known.sort { (indexMap[$0.dismissKey] ?? Int.max) < (indexMap[$1.dismissKey] ?? Int.max) }
        newcomers.sort { $0.updatedAt > $1.updatedAt }

        let combined = newcomers + known
        if !newcomers.isEmpty {
            order.insert(contentsOf: newcomers.map { $0.dismissKey }, at: 0)
            save()
        }
        return combined
    }

    func allOrderedKeys() -> [String] {
        order
    }

    func saveOrder(from sessions: [AgentSession]) {
        let activeKeys = sessions.map { $0.dismissKey }
        let activeSet = Set(activeKeys)
        // Keep inactive historical keys at the end, put current visible order first
        let remaining = order.filter { !activeSet.contains($0) }
        order = activeKeys + remaining
        save()
    }
}

// MARK: - Starred Store (Pinned favorite sessions always on top)

final class StarredStore {
    private let fileURL: URL
    private var starred: Set<String> = []

    init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tether")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("starred.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return }
        starred = Set(arr)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Array(starred)) {
            try? data.write(to: fileURL)
        }
    }

    func isStarred(_ key: String) -> Bool {
        starred.contains(key)
    }

    func allKeys() -> Set<String> {
        starred
    }

    func toggle(_ key: String) {
        if starred.contains(key) {
            starred.remove(key)
        } else {
            starred.insert(key)
        }
        save()
    }
}

// MARK: - Accepted Store (Confirmed sessions vs Pending ghost sessions)

final class AcceptedStore {
    private let fileURL: URL
    private var accepted: Set<String> = []

    init(seedKeysIfMissing: [String] = []) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tether")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("accepted.json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            load()
        } else if !seedKeysIfMissing.isEmpty {
            accepted = Set(seedKeysIfMissing)
            save()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return }
        accepted = Set(arr)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Array(accepted)) {
            try? data.write(to: fileURL)
        }
    }

    func isAccepted(_ key: String) -> Bool {
        accepted.contains(key)
    }

    func accept(_ key: String) {
        accepted.insert(key)
        save()
    }
}

// MARK: - Harness Scanners

enum SessionScanner {
    static let activeWindowSeconds: TimeInterval = 12 * 3600 // Last 12 hours
    static let workingRecencySeconds: TimeInterval = 15

    private struct CachedFileInfo {
        let mtime: TimeInterval
        let lastLine: String
        let lastQuery: String?
        let fallbackTitle: String?
    }

    private static let cacheLock = NSLock()
    private static var fileCache: [String: CachedFileInfo] = [:]

    private static func cachedInfo(
        for url: URL,
        mtime: Date,
        extractQuery: (String) -> String?,
        extractFallbackTitle: ((String) -> String?)? = nil
    ) -> (lastLine: String, lastQuery: String?, fallbackTitle: String?) {
        let key = url.path
        let ts = mtime.timeIntervalSince1970

        cacheLock.lock()
        if let hit = fileCache[key], abs(hit.mtime - ts) < 0.001 {
            cacheLock.unlock()
            return (hit.lastLine, hit.lastQuery, hit.fallbackTitle)
        }
        cacheLock.unlock()

        let tail = readTailText(url: url, maxBytes: 65536)
        let lastLine = tail.split(separator: "\n").last.map(String.init) ?? ""
        var lastQuery = extractQuery(tail)
        // Long agent turns (large tool outputs/diffs) can push the last user message beyond 64KB.
        // Since this result is cached by mtime, a single 512KB fallback read has negligible overhead.
        if lastQuery == nil {
            let deeperTail = readTailText(url: url, maxBytes: 524288)
            lastQuery = extractQuery(deeperTail)
        }
        let fallbackTitle: String?
        if let extractFallbackTitle {
            let head = readFirstLines(url: url, maxBytes: 4096)
            fallbackTitle = extractFallbackTitle(head)
        } else {
            fallbackTitle = nil
        }

        cacheLock.lock()
        if fileCache.count > 200 { fileCache.removeAll() }
        fileCache[key] = CachedFileInfo(
            mtime: ts,
            lastLine: lastLine,
            lastQuery: lastQuery,
            fallbackTitle: fallbackTitle
        )
        cacheLock.unlock()
        return (lastLine, lastQuery, fallbackTitle)
    }

    static func scanAll(starredKeys: Set<String> = []) -> [AgentSession] {
        var results: [AgentSession] = []
        results.append(contentsOf: scanCodex(starredKeys: starredKeys))
        results.append(contentsOf: scanAntigravity(starredKeys: starredKeys))
        results.append(contentsOf: scanClaudeMagpie(starredKeys: starredKeys))
        results.append(contentsOf: scanClaude(starredKeys: starredKeys))
        return results.sorted { a, b in
            if a.status != b.status { return a.status < b.status }
            return a.updatedAt > b.updatedAt
        }
    }

    private static func isWithinWindow(_ date: Date, now: Date, key: String, starredKeys: Set<String>) -> Bool {
        if starredKeys.contains(key) { return true }
        return now.timeIntervalSince(date) < activeWindowSeconds
    }

    // 1. Codex (~/.codex/state_5.sqlite)
    private static func scanCodex(starredKeys: Set<String>) -> [AgentSession] {
        let dbPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/state_5.sqlite").path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else { return [] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        // Fetch recent threads plus a wider window when starred sessions exist so starred items never expire
        let cutoff = starredKeys.isEmpty ? Int64(Date().timeIntervalSince1970 - activeWindowSeconds) : 0
        let limit = starredKeys.isEmpty ? 20 : 100
        let query = """
            SELECT id, COALESCE(NULLIF(TRIM(name), ''), title), cwd, updated_at, rollout_path
            FROM threads
            WHERE archived = 0 AND updated_at > ?
            ORDER BY updated_at DESC
            LIMIT \(limit);
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cutoff)

        var sessions: [AgentSession] = []
        let now = Date()

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0),
                  let titleC = sqlite3_column_text(stmt, 1),
                  let cwdC = sqlite3_column_text(stmt, 2) else { continue }

            let id = String(cString: idC)
            let rawTitle = String(cString: titleC)
            let cwd = String(cString: cwdC)
            let updatedUnix = TimeInterval(sqlite3_column_int64(stmt, 3))
            var updatedAt = Date(timeIntervalSince1970: updatedUnix)

            var rolloutPath: String?
            if let rolloutC = sqlite3_column_text(stmt, 4) {
                let path = String(cString: rolloutC)
                rolloutPath = path
                if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                   let mtime = attrs[.modificationDate] as? Date {
                    // Use rollout transcript mtime so merely opening/viewing a thread doesn't bump activity
                    updatedAt = mtime
                }
            }
            let dismissKey = "\(Harness.codex.rawValue):\(id)"
            guard isWithinWindow(updatedAt, now: now, key: dismissKey, starredKeys: starredKeys) else { continue }

            let project = URL(fileURLWithPath: cwd).lastPathComponent
            let cleanTitle = sanitizeTitle(rawTitle)
            let status: SessionStatus
            let lastQuery: String?
            if let rolloutPath, FileManager.default.fileExists(atPath: rolloutPath) {
                let info = cachedInfo(
                    for: URL(fileURLWithPath: rolloutPath),
                    mtime: updatedAt,
                    extractQuery: { extractCodexLastQuery(fromTail: $0) }
                )
                status = inferCodexStatus(lastLine: info.lastLine, updatedAt: updatedAt, now: now)
                lastQuery = info.lastQuery
            } else {
                status = now.timeIntervalSince(updatedAt) < workingRecencySeconds ? .working : .waiting
                lastQuery = nil
            }

            sessions.append(AgentSession(
                id: id,
                harness: .codex,
                project: project.isEmpty ? "Codex" : project,
                title: cleanTitle.isEmpty ? "Codex Session" : cleanTitle,
                lastQuery: lastQuery,
                status: status,
                updatedAt: updatedAt
            ))
        }
        return sessions
    }

    private static func inferCodexStatus(lastLine: String, updatedAt: Date, now: Date) -> SessionStatus {
        if let data = lastLine.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (obj["type"] as? String) == "event_msg",
           let payload = obj["payload"] as? [String: Any],
           let eventType = payload["type"] as? String {
            if eventType == "task_complete" || eventType == "turn_aborted" {
                return .waiting
            }
            if eventType == "task_started" || eventType == "agent_reasoning" || eventType == "token_count" {
                return now.timeIntervalSince(updatedAt) < 90 ? .working : .waiting
            }
        }
        return now.timeIntervalSince(updatedAt) < workingRecencySeconds ? .working : .waiting
    }

    private static func extractCodexLastQuery(fromTail tail: String) -> String? {
        for line in tail.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "user_message",
                  let msg = payload["message"] as? String else { continue }
            let cleaned = sanitizeQuery(msg)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    // 2. Antigravity (~/.gemini/antigravity/conversation_summaries.db + brain/<uuid>/transcript.jsonl)
    private struct AntigravitySummary {
        let title: String
        let project: String
        let status: String
    }

    private static func loadAntigravitySummaries() -> [String: AntigravitySummary] {
        let dbPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db").path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [:] }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else { return [:] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let query = """
            SELECT conversation_id, title, workspace_uris, status
            FROM conversation_summaries
            WHERE killed = 0
            ORDER BY last_modified_time DESC
            LIMIT 100;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }

        var map: [String: AntigravitySummary] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0) else { continue }
            let id = String(cString: idC)
            let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let urisRaw = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let status = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""

            var project = "Antigravity"
            if let data = urisRaw.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
               let first = arr.first,
               let url = URL(string: first) {
                let name = url.lastPathComponent
                if !name.isEmpty { project = name }
            }

            map[id] = AntigravitySummary(title: title, project: project, status: status)
        }
        return map
    }

    private static func scanAntigravity(starredKeys: Set<String>) -> [AgentSession] {
        let brainDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain")
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: brainDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return [] }

        let summaries = loadAntigravitySummaries()
        let now = Date()
        var sessions: [AgentSession] = []

        for dir in entries {
            let id = dir.lastPathComponent
            if id == "tempmediaStorage" { continue }
            let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            let dismissKey = "\(Harness.antigravity.rawValue):\(id)"
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: transcript.path),
                  let mtime = attrs[.modificationDate] as? Date,
                  isWithinWindow(mtime, now: now, key: dismissKey, starredKeys: starredKeys) else { continue }

            let summary = summaries[id]
            let dbTitle = sanitizeTitle(summary?.title ?? "")
            let info = cachedInfo(
                for: transcript,
                mtime: mtime,
                extractQuery: { extractAntigravityLastQuery(fromTail: $0) },
                extractFallbackTitle: dbTitle.isEmpty ? { extractAntigravityTitle(from: $0) } : nil
            )
            let title = !dbTitle.isEmpty ? dbTitle : (info.fallbackTitle ?? "Antigravity Session")

            let status: SessionStatus
            if summary?.status == "CASCADE_RUN_STATUS_RUNNING" {
                status = .working
            } else {
                status = inferAntigravityStatus(lastLine: info.lastLine, mtime: mtime, now: now)
            }

            sessions.append(AgentSession(
                id: id,
                harness: .antigravity,
                project: summary?.project ?? "Antigravity",
                title: title,
                lastQuery: info.lastQuery,
                status: status,
                updatedAt: mtime
            ))
        }
        return sessions
    }

    private static func extractAntigravityLastQuery(fromTail tail: String) -> String? {
        for line in tail.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "USER_INPUT",
                  let content = obj["content"] as? String else { continue }
            if let startRange = content.range(of: "<USER_REQUEST>"),
               let endRange = content.range(of: "</USER_REQUEST>") {
                let inner = String(content[startRange.upperBound..<endRange.lowerBound])
                let cleaned = sanitizeQuery(inner)
                if !cleaned.isEmpty { return cleaned }
            } else {
                let cleaned = sanitizeQuery(content)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    private static func extractAntigravityTitle(from chunk: String) -> String? {
        for line in chunk.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = obj["content"] as? String else { continue }
            if let startRange = content.range(of: "<USER_REQUEST>"),
               let endRange = content.range(of: "</USER_REQUEST>") {
                let inner = String(content[startRange.upperBound..<endRange.lowerBound])
                let cleaned = sanitizeTitle(inner)
                if !cleaned.isEmpty { return cleaned }
            } else {
                let cleaned = sanitizeTitle(content)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    private static func inferAntigravityStatus(lastLine: String, mtime: Date, now: Date) -> SessionStatus {
        if let data = lastLine.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let type = (obj["type"] as? String) ?? ""
            let status = (obj["status"] as? String) ?? ""
            if status != "DONE" && !status.isEmpty { return .working }
            if type == "USER_INPUT" || type.contains("TOOL") {
                return now.timeIntervalSince(mtime) < 120 ? .working : .waiting
            }
            if type == "PLANNER_RESPONSE" && status == "DONE" {
                return .waiting
            }
        }
        return now.timeIntervalSince(mtime) < workingRecencySeconds ? .working : .waiting
    }

    // 3. Claude Magpie (~/Library/Application Support/Claude-Magpie-3p/claude-code-sessions/*/*/local_*.json)
    private static func scanClaudeMagpie(starredKeys: Set<String>) -> [AgentSession] {
        let baseDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude-Magpie-3p/claude-code-sessions")
        guard let orgDirs = try? FileManager.default.contentsOfDirectory(
            at: baseDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }

        let now = Date()
        var sessions: [AgentSession] = []
        let projectsRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude-magpie-desktop/projects")

        for orgDir in orgDirs {
            guard let profileDirs = try? FileManager.default.contentsOfDirectory(
                at: orgDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }

            for profileDir in profileDirs {
                guard let files = try? FileManager.default.contentsOfDirectory(
                    at: profileDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
                ) else { continue }

                for file in files where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    let filenameId = file.deletingPathExtension().lastPathComponent
                    let filenameKey = "\(Harness.claude.rawValue):\(filenameId)"
                    guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                          let fileMtime = attrs[.modificationDate] as? Date,
                          (starredKeys.contains(filenameKey) || now.timeIntervalSince(fileMtime) < activeWindowSeconds * 2) else { continue }

                    guard let data = try? Data(contentsOf: file),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                    if (obj["isArchived"] as? Bool) == true { continue }

                    let sessionId = (obj["sessionId"] as? String) ?? file.deletingPathExtension().lastPathComponent
                    let cliSessionId = obj["cliSessionId"] as? String
                    let cwd = (obj["cwd"] as? String) ?? ""
                    let originCwd = (obj["originCwd"] as? String) ?? cwd
                    let rawTitle = (obj["title"] as? String) ?? ""

                    // Use lastTurnEdgeAt only (which updates strictly on real conversation turns,
                    // NOT on mere focus/view like fileMtime or lastActivityAt).
                    var updatedAt: Date? = nil
                    if let lastTurnMs = obj["lastTurnEdgeAt"] as? Double {
                        updatedAt = Date(timeIntervalSince1970: lastTurnMs / 1000.0)
                    }

                    var transcriptURL: URL?
                    if let cliId = cliSessionId, !cwd.isEmpty {
                        let encoded = cwd
                            .replacingOccurrences(of: "/", with: "-")
                            .replacingOccurrences(of: ".", with: "-")
                        let candidate = projectsRoot
                            .appendingPathComponent(encoded)
                            .appendingPathComponent("\(cliId).jsonl")
                        if FileManager.default.fileExists(atPath: candidate.path) {
                            transcriptURL = candidate
                            if updatedAt == nil,
                               let tAttrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
                               let tMtime = tAttrs[.modificationDate] as? Date {
                                updatedAt = tMtime
                            }
                        }
                    }

                    let dismissKey = "\(Harness.claude.rawValue):\(sessionId)"
                    guard let updatedAt, isWithinWindow(updatedAt, now: now, key: dismissKey, starredKeys: starredKeys) else { continue }

                    let project = URL(fileURLWithPath: originCwd).lastPathComponent
                    let cleanTitle = sanitizeTitle(rawTitle)
                    let status: SessionStatus
                    let lastQuery: String?
                    if let tURL = transcriptURL {
                        let info = cachedInfo(
                            for: tURL,
                            mtime: updatedAt,
                            extractQuery: { extractClaudeLastQuery(fromTail: $0) }
                        )
                        status = inferClaudeStatus(lastLine: info.lastLine, mtime: updatedAt, now: now)
                        lastQuery = info.lastQuery
                    } else {
                        status = now.timeIntervalSince(updatedAt) < workingRecencySeconds ? .working : .waiting
                        lastQuery = nil
                    }

                    sessions.append(AgentSession(
                        id: sessionId,
                        harness: .claude,
                        project: project.isEmpty ? "Claude" : project,
                        title: cleanTitle.isEmpty ? "Claude Session" : cleanTitle,
                        lastQuery: lastQuery,
                        status: status,
                        updatedAt: updatedAt
                    ))
                }
            }
        }
        return sessions
    }

    // 4. Claude CLI (~/.claude/projects/*/*.jsonl)
    private static func scanClaude(starredKeys: Set<String>) -> [AgentSession] {
        let projectsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
        guard let projectDirs = try? FileManager.default.contentsOfDirectory(
            at: projectsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }

        let now = Date()
        var sessions: [AgentSession] = []

        for projDir in projectDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: projDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            ) else { continue }

            for file in files where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                let dismissKey = "\(Harness.claude.rawValue):\(id)"
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                      let mtime = attrs[.modificationDate] as? Date,
                      isWithinWindow(mtime, now: now, key: dismissKey, starredKeys: starredKeys) else { continue }
                let projName = projDir.lastPathComponent
                    .split(separator: "-")
                    .last
                    .map(String.init) ?? "Claude"

                let info = cachedInfo(
                    for: file,
                    mtime: mtime,
                    extractQuery: { extractClaudeLastQuery(fromTail: $0) },
                    extractFallbackTitle: { extractClaudeTitle(from: $0) }
                )
                let title = info.fallbackTitle ?? "Claude Session"
                let status = inferClaudeStatus(lastLine: info.lastLine, mtime: mtime, now: now)

                sessions.append(AgentSession(
                    id: id,
                    harness: .claude,
                    project: projName,
                    title: title,
                    lastQuery: info.lastQuery,
                    status: status,
                    updatedAt: mtime
                ))
            }
        }
        return sessions
    }

    private static func extractClaudeLastQuery(fromTail tail: String) -> String? {
        for line in tail.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "user",
                  let msg = obj["message"] as? [String: Any] else { continue }
            if let str = msg["content"] as? String {
                let cleaned = sanitizeQuery(str)
                if !cleaned.isEmpty { return cleaned }
            } else if let arr = msg["content"] as? [[String: Any]] {
                for item in arr {
                    if (item["type"] as? String) == "text", let text = item["text"] as? String {
                        let cleaned = sanitizeQuery(text)
                        if !cleaned.isEmpty { return cleaned }
                    }
                }
            }
        }
        return nil
    }

    private static func extractClaudeTitle(from chunk: String) -> String? {
        for line in chunk.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "user",
                  let msg = obj["message"] as? [String: Any] else { continue }
            if let str = msg["content"] as? String {
                let cleaned = sanitizeTitle(str)
                if !cleaned.isEmpty { return cleaned }
            } else if let arr = msg["content"] as? [[String: Any]] {
                for item in arr {
                    if let text = item["text"] as? String {
                        let cleaned = sanitizeTitle(text)
                        if !cleaned.isEmpty { return cleaned }
                    }
                }
            }
        }
        return nil
    }

    private static func inferClaudeStatus(lastLine: String, mtime: Date, now: Date) -> SessionStatus {
        if let data = lastLine.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let type = (obj["type"] as? String) ?? ""
            if type == "user" || type == "progress" {
                return now.timeIntervalSince(mtime) < 120 ? .working : .waiting
            }
            if type == "assistant" {
                return now.timeIntervalSince(mtime) < 5 ? .working : .waiting
            }
        }
        return now.timeIntervalSince(mtime) < workingRecencySeconds ? .working : .waiting
    }

    // MARK: - Helpers

    private static func sanitizeTitle(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = singleLine.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if collapsed.count > 44 {
            return String(collapsed.prefix(44)) + "…"
        }
        return collapsed
    }

    private static func sanitizeQuery(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = singleLine.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if collapsed.count > 140 {
            return String(collapsed.prefix(140)) + "…"
        }
        return collapsed
    }

    private static func readTailText(url: URL, maxBytes: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let offset = size > maxBytes ? size - maxBytes : 0
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func readFirstLines(url: URL, maxBytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func readLastLine(url: URL, maxBytes: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let offset = size > maxBytes ? size - maxBytes : 0
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.split(separator: "\n").last.map(String.init) ?? ""
    }
}

// MARK: - ViewModel

@MainActor
final class RadarViewModel: ObservableObject {
    @Published var sessions: [AgentSession] = []
    @Published var isCollapsed: Bool = false
    @Published var isAlwaysOnTop: Bool = true
    @Published var wipLimit: Int = 3
    @Published var hoveredKey: String? = nil
    @Published var isHoveringDismiss: Bool = false
    @Published var isHoveringGrabber: Bool = false
    @Published var draggedKey: String? = nil
    @Published var starredVersion: Int = 0
    @Published var acceptedVersion: Int = 0

    private let dismissedStore = DismissedStore()
    private let orderStore = OrderStore()
    private let starredStore = StarredStore()
    private let acceptedStore: AcceptedStore
    private var timer: Timer?
    var onCountChanged: ((Int) -> Void)?

    var confirmedSessions: [AgentSession] { sessions.filter { isAccepted($0) } }
    var confirmedCount: Int { confirmedSessions.count }
    var waitingCount: Int { confirmedSessions.filter { $0.status == .waiting }.count }
    var workingCount: Int { confirmedSessions.filter { $0.status == .working }.count }
    var isOverWipLimit: Bool { confirmedCount > wipLimit }

    init() {
        self.acceptedStore = AcceptedStore(seedKeysIfMissing: orderStore.allOrderedKeys())
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func isAccepted(_ session: AgentSession) -> Bool {
        acceptedStore.isAccepted(session.dismissKey) || starredStore.isStarred(session.dismissKey)
    }

    func acceptSession(_ session: AgentSession) {
        acceptedStore.accept(session.dismissKey)
        acceptedVersion += 1
        onCountChanged?(confirmedCount)
    }

    private func applyOrdering(_ active: [AgentSession]) -> [AgentSession] {
        return orderStore.ordered(active)
    }

    func isStarred(_ session: AgentSession) -> Bool {
        starredStore.isStarred(session.dismissKey)
    }

    func toggleStar(_ session: AgentSession) {
        starredStore.toggle(session.dismissKey)
        starredVersion += 1
        sessions = applyOrdering(sessions)
        orderStore.saveOrder(from: sessions)
    }

    func refresh() {
        let starredKeys = starredStore.allKeys()
        DispatchQueue.global(qos: .utility).async {
            let all = SessionScanner.scanAll(starredKeys: starredKeys)
            DispatchQueue.main.async {
                let active = all.filter { !self.dismissedStore.isDismissed($0) }
                let ordered = self.applyOrdering(active)
                if self.sessions != ordered {
                    self.sessions = ordered
                    self.onCountChanged?(self.confirmedCount)
                }
            }
        }
    }

    func markDone(_ session: AgentSession) {
        dismissedStore.markDone(session)
        sessions.removeAll { $0.dismissKey == session.dismissKey }
        onCountChanged?(confirmedCount)
    }

    func clearAllActive() {
        dismissedStore.markAllDone(sessions)
        sessions.removeAll()
        onCountChanged?(0)
    }

    struct DisplaySession: Identifiable {
        let session: AgentSession
        let isSubSession: Bool
        var id: String { session.dismissKey }
    }

    struct SessionGroup: Identifiable {
        let id: String
        let title: String
        let isStarredGroup: Bool
        let items: [DisplaySession]
    }

    private static func subjectKey(for title: String) -> String? {
        let lower = title.lowercased()
        let patterns: [(String, String)] = [
            ("pr", #"\bpr[\s#_-]*(\d{2,})\b"#),
            ("issue", #"\bissue[\s#_-]*(\d{2,})\b"#),
            ("job", #"\bjob[\s#_-]*(\d{4,})\b"#),
            ("num", #"#(\d{2,})\b"#)
        ]
        for (prefix, pattern) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: lower) {
                return "\(prefix):\(lower[range])"
            }
        }
        return nil
    }

    private static func subjectTokens(for title: String) -> Set<String> {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "from", "this", "that", "pls", "please",
            "work", "review", "fix", "goal", "session", "help", "can", "you"
        ]
        let cleaned = title.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9\u4e00-\u9fff]+"#, with: " ", options: .regularExpression)
        let parts = cleaned.split(separator: " ").map(String.init)
        return Set(parts.filter { token in
            if stopWords.contains(token) { return false }
            let hasCJK = token.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            return hasCJK ? token.count >= 2 : token.count >= 3
        })
    }

    private static func sharesSubject(_ a: AgentSession, _ b: AgentSession) -> Bool {
        if let ka = subjectKey(for: a.title), let kb = subjectKey(for: b.title) {
            return ka == kb
        }
        let ta = subjectTokens(for: a.title)
        let tb = subjectTokens(for: b.title)
        guard !ta.isEmpty, !tb.isEmpty else { return false }
        if ta == tb { return true }
        let inter = ta.intersection(tb)
        if inter.count >= 2 {
            let minCount = min(ta.count, tb.count)
            return Double(inter.count) / Double(minCount) >= 0.6
        }
        return false
    }

    private func clusterBySubject(_ list: [AgentSession]) -> [DisplaySession] {
        // Order: starred first, then normal (preserving stable order within each)
        let starred = list.filter { starredStore.isStarred($0.dismissKey) }
        let normal = list.filter { !starredStore.isStarred($0.dismissKey) }
        let ordered = starred + normal

        var clusters: [[AgentSession]] = []
        for s in ordered {
            if let idx = clusters.firstIndex(where: { cluster in
                cluster.contains(where: { Self.sharesSubject($0, s) })
            }) {
                clusters[idx].append(s)
            } else {
                clusters.append([s])
            }
        }

        var result: [DisplaySession] = []
        for cluster in clusters {
            for (i, s) in cluster.enumerated() {
                result.append(DisplaySession(session: s, isSubSession: i > 0))
            }
        }
        return result
    }

    var groupedSessions: [SessionGroup] {
        var projectOrder: [String] = []
        var projectDisplay: [String: String] = [:]
        var buckets: [String: [AgentSession]] = [:]

        for s in sessions {
            let key = s.project.lowercased()
            if buckets[key] == nil {
                projectOrder.append(key)
                projectDisplay[key] = s.project
                buckets[key] = []
            }
            buckets[key]?.append(s)
        }

        var groups: [SessionGroup] = []
        for key in projectOrder {
            if let list = buckets[key], !list.isEmpty {
                groups.append(SessionGroup(
                    id: "proj:\(key)",
                    title: projectDisplay[key] ?? key,
                    isStarredGroup: false,
                    items: clusterBySubject(list)
                ))
            }
        }
        return groups
    }

    func moveSession(fromKey: String, toKey: String) {
        guard fromKey != toKey,
              starredStore.isStarred(fromKey) == starredStore.isStarred(toKey),
              let fromIndex = sessions.firstIndex(where: { $0.dismissKey == fromKey }),
              let toIndex = sessions.firstIndex(where: { $0.dismissKey == toKey }),
              sessions[fromIndex].project.lowercased() == sessions[toIndex].project.lowercased() else { return }
        let item = sessions.remove(at: fromIndex)
        sessions.insert(item, at: toIndex)
        orderStore.saveOrder(from: sessions)
    }

    func resetDismissed() {
        dismissedStore.clearAll()
        refresh()
    }

    func openSession(_ session: AgentSession) {
        focusApp(for: session.harness)

        let urlString: String?
        switch session.harness {
        case .codex:
            urlString = "codex://threads/\(session.id)"
        case .claude:
            urlString = nil
        case .antigravity:
            urlString = nil
        }

        if let urlString, let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    func focusApp(for harness: Harness) {
        for appName in harness.appNames {
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                ($0.localizedName ?? "").localizedCaseInsensitiveContains(appName)
            }) {
                running.activate()
                return
            }
        }
        // Fallback: open by name
        if let first = harness.appNames.first {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", first]
            try? proc.run()
        }
    }
}

// MARK: - Visual Effect (Frosted Glass)

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DraggableNSView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DraggableNSView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

struct PopoverResizeHandle: NSViewRepresentable {
    var onDragDeltaY: (CGFloat) -> Void
    var onDragEnded: () -> Void

    func makeNSView(context: Context) -> ResizeNSView {
        let v = ResizeNSView()
        v.onDragDeltaY = onDragDeltaY
        v.onDragEnded = onDragEnded
        return v
    }

    func updateNSView(_ nsView: ResizeNSView, context: Context) {
        nsView.onDragDeltaY = onDragDeltaY
        nsView.onDragEnded = onDragEnded
    }

    final class ResizeNSView: NSView {
        var onDragDeltaY: ((CGFloat) -> Void)?
        var onDragEnded: (() -> Void)?
        private var lastScreenY: CGFloat?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.resizeUpDown.set()
        }

        override func mouseEntered(with event: NSEvent) {
            NSCursor.resizeUpDown.set()
        }

        override func mouseExited(with event: NSEvent) {
            NSCursor.arrow.set()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeUpDown)
        }

        override func mouseDown(with event: NSEvent) {
            lastScreenY = NSEvent.mouseLocation.y
        }

        override func mouseDragged(with event: NSEvent) {
            let currentY = NSEvent.mouseLocation.y
            if let prevY = lastScreenY {
                // Dragging downward decreases screen Y, which should increase popover height
                let deltaHeight = prevY - currentY
                if abs(deltaHeight) > 0.5 {
                    onDragDeltaY?(deltaHeight)
                    lastScreenY = currentY
                }
            } else {
                lastScreenY = currentY
            }
        }

        override func mouseUp(with event: NSEvent) {
            lastScreenY = nil
            onDragEnded?()
        }
    }
}

// MARK: - SwiftUI Widget View

struct WidgetView: View {
    @ObservedObject var vm: RadarViewModel
    var onClose: () -> Void
    var onQuit: () -> Void
    var onResizeDeltaY: (CGFloat) -> Void
    var onResizeEnded: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.08))
            sessionList
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(vm.isHoveringGrabber ? 0.50 : 0.24))
                    .frame(width: 44, height: 4)
                PopoverResizeHandle(
                    onDragDeltaY: onResizeDeltaY,
                    onDragEnded: onResizeEnded
                )
            }
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .contentShape(Rectangle())
            .onHover { hovering in vm.isHoveringGrabber = hovering }

            Divider().background(Color.white.opacity(0.08))

            Button(action: onClose) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Dismiss")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(.white.opacity(vm.isHoveringDismiss ? 0.96 : 0.65))
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color.white.opacity(vm.isHoveringDismiss ? 0.10 : 0.0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in vm.isHoveringDismiss = hovering }
            .help("Close panel")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            // Active count badge
            HStack(spacing: 5) {
                Text("\(vm.confirmedCount)")
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    .foregroundColor(vm.isOverWipLimit ? Color(red: 1.0, green: 0.42, blue: 0.42) : .white)
                Text("ACTIVE")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule().fill(vm.isOverWipLimit ? Color.red.opacity(0.22) : Color.white.opacity(0.08))
            )

            // Waiting / Working signal pills
            HStack(spacing: 9) {
                HStack(spacing: 4) {
                    Circle().fill(SessionStatus.waiting.dotColor).frame(width: 8, height: 8)
                    Text("\(vm.waitingCount)")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                }
                HStack(spacing: 4) {
                    Circle().fill(SessionStatus.working.dotColor).frame(width: 8, height: 8)
                    Text("\(vm.workingCount)")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 4)

            // Manual refresh button
            Button(action: { vm.refresh() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh now")

            // Clear all active button
            Button(action: { vm.clearAllActive() }) {
                Image(systemName: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(vm.sessions.isEmpty ? 0.22 : 0.6))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.sessions.isEmpty)
            .help("Clear all active sessions")

            // Restore dismissed button
            Button(action: { vm.resetDismissed() }) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Restore dismissed sessions")

            // Close popover button
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close panel")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var sessionList: some View {
        Group {
            if vm.sessions.isEmpty {
                VStack(spacing: 4) {
                    Text("All clear")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                    Text("No active agent sessions")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(vm.groupedSessions) { group in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    if group.isStarredGroup {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 9))
                                            .foregroundColor(Color(red: 0.99, green: 0.80, blue: 0.24))
                                    }
                                    Text(group.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.70))
                                        .lineLimit(1)
                                    Text("\(group.items.count)")
                                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                        .foregroundColor(.white.opacity(0.45))
                                    Spacer()
                                }
                                .padding(.horizontal, 4)

                                ForEach(group.items) { item in
                                    let session = item.session
                                    HStack(spacing: 0) {
                                        if item.isSubSession {
                                            Rectangle()
                                                .fill(Color.white.opacity(0.18))
                                                .frame(width: 2)
                                                .padding(.leading, 8)
                                                .padding(.trailing, 10)
                                                .padding(.vertical, 4)
                                        }
                                        SessionRow(
                                            session: session,
                                            isPending: !vm.isAccepted(session),
                                            isStarred: vm.isStarred(session),
                                            isHovering: vm.hoveredKey == session.dismissKey,
                                            isDragging: vm.draggedKey == session.dismissKey,
                                            onHoverChange: { hovering in
                                                vm.hoveredKey = hovering ? session.dismissKey : (vm.hoveredKey == session.dismissKey ? nil : vm.hoveredKey)
                                            },
                                            onFocus: {
                                                vm.openSession(session)
                                            },
                                            onAccept: { vm.acceptSession(session) },
                                            onToggleStar: { vm.toggleStar(session) },
                                            onDone: { vm.markDone(session) }
                                        )
                                    }
                                    .onDrag({
                                        vm.draggedKey = session.dismissKey
                                        return NSItemProvider(object: session.dismissKey as NSString)
                                    }, preview: {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(session.status.dotColor)
                                                .frame(width: 7, height: 7)
                                            HarnessLogoView(harness: session.harness, size: 15)
                                            Text(session.title)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(Color(white: 0.14))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                                                )
                                        )
                                    })
                                    .onDrop(
                                        of: [UTType.plainText],
                                        delegate: SessionDropDelegate(
                                            targetKey: session.dismissKey,
                                            vm: vm
                                        )
                                    )
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }
        }
    }
}

struct SessionDropDelegate: DropDelegate {
    let targetKey: String
    let vm: RadarViewModel

    func dropEntered(info: DropInfo) {
        guard let sourceKey = vm.draggedKey, sourceKey != targetKey else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            vm.moveSession(fromKey: sourceKey, toKey: targetKey)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        vm.draggedKey = nil
        return true
    }
}

struct SessionRow: View {
    let session: AgentSession
    let isPending: Bool
    let isStarred: Bool
    let isHovering: Bool
    let isDragging: Bool
    let onHoverChange: (Bool) -> Void
    let onFocus: () -> Void
    let onAccept: () -> Void
    let onToggleStar: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            // Status light
            Circle()
                .fill(isPending ? Color.white.opacity(0.35) : session.status.dotColor)
                .frame(width: 9, height: 9)
                .shadow(color: isPending ? .clear : session.status.dotColor.opacity(0.6), radius: session.status == .waiting ? 4 : 2)

            // Harness app logo
            HarnessLogoView(harness: session.harness, size: 22)
                .opacity(isPending ? 0.6 : 1.0)

            // Title + latest query + project/time (Button ensures reliable single-click even with .onDrag)
            Button(action: onFocus) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if isPending {
                            Text("NEW")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundColor(.white.opacity(0.78))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.white.opacity(0.16)))
                        }
                        Text(session.title)
                            .font(.system(size: 15.5, weight: isPending ? .medium : .semibold))
                            .foregroundColor(.white.opacity(isPending ? 0.72 : 1.0))
                            .lineLimit(1)
                    }
                    if let query = session.lastQuery, !query.isEmpty, query != session.title {
                        Text(query)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundColor(.white.opacity(isPending ? 0.56 : 0.94))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        Text(session.project)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(isPending ? 0.45 : 0.62))
                            .lineLimit(1)
                        Text("·")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.38))
                        Text(relativeTime(session.updatedAt))
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(isPending ? 0.42 : 0.56))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isPending {
                // Confirm into Tether list
                Button(action: onAccept) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Color(red: 0.22, green: 0.84, blue: 0.46).opacity(isHovering ? 1.0 : 0.85))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add session to Tether")

                // Dismiss pending session
                Button(action: onDone) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundColor(isHovering ? .white.opacity(0.78) : .white.opacity(0.38))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Ignore session")
            } else {
                // Star button (pin favorite session to top)
                Button(action: onToggleStar) {
                    Image(systemName: isStarred ? "star.fill" : "star")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundColor(
                            isStarred
                                ? Color(red: 0.99, green: 0.80, blue: 0.24)
                                : (isHovering ? .white.opacity(0.68) : .white.opacity(0.24))
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isStarred ? "Unstar session" : "Star session (keep on top)")

                // Todo Done button
                Button(action: onDone) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundColor(isHovering ? .white.opacity(0.88) : .white.opacity(0.38))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Mark done (hide until next update)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isPending
                        ? Color.white.opacity(isHovering ? 0.06 : 0.025)
                        : (session.status == .waiting
                            ? Color(red: 0.98, green: 0.75, blue: 0.18).opacity(isHovering ? 0.16 : 0.09)
                            : Color.white.opacity(isHovering ? 0.10 : 0.05))
                )
        )
        .opacity(isDragging ? 0.12 : 1.0)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDragging
                        ? Color.white.opacity(0.28)
                        : (isPending
                            ? Color.white.opacity(isHovering ? 0.34 : 0.20)
                            : (isStarred ? Color(red: 0.99, green: 0.80, blue: 0.24).opacity(0.32) : Color.clear)),
                    style: (isDragging || isPending)
                        ? StrokeStyle(lineWidth: 1, dash: [4, 3])
                        : StrokeStyle(lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in onHoverChange(hovering) }
    }

    private func relativeTime(_ date: Date) -> String {
        let secs = Int(Date().timeIntervalSince(date))
        if secs < 60 { return "\(max(secs, 1))s" }
        let mins = secs / 60
        if mins < 60 { return "\(mins)m" }
        return "\(mins / 60)h"
    }
}

// MARK: - App Delegate & Menu Bar Popover

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var popover: NSPopover!
    private var vm = RadarViewModel()
    private var statusItem: NSStatusItem?
    private let popoverWidth: CGFloat = 420
    private var popoverHeight: CGFloat = 520

    private var heightFileURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tether")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("popover.json")
    }

    private func loadPopoverHeight() -> CGFloat {
        guard let data = try? Data(contentsOf: heightFileURL),
              let saved = try? JSONDecoder().decode(Double.self, from: data) else { return 520 }
        return min(max(CGFloat(saved), 240), 900)
    }

    private func savePopoverHeight() {
        if let data = try? JSONEncoder().encode(Double(popoverHeight)) {
            try? data.write(to: heightFileURL)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        popoverHeight = loadPopoverHeight()
        popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.contentSize = NSSize(width: popoverWidth, height: popoverHeight)

        let rootView = WidgetView(
            vm: vm,
            onClose: { [weak self] in
                self?.closePopover()
            },
            onQuit: {
                NSApp.terminate(nil)
            },
            onResizeDeltaY: { [weak self] delta in
                guard let self else { return }
                let maxH = (NSScreen.main?.visibleFrame.height ?? 900) * 0.85
                let nextH = min(max(self.popoverHeight + delta, 240), maxH)
                if abs(nextH - self.popoverHeight) > 0.5 {
                    self.popoverHeight = nextH
                    self.popover.contentSize = NSSize(width: self.popoverWidth, height: nextH)
                }
            },
            onResizeEnded: { [weak self] in
                self?.savePopoverHeight()
            }
        )
        popover.contentViewController = NSHostingController(rootView: rootView)

        setupMenuBarItem()
        vm.onCountChanged = { [weak self] count in
            self?.updateStatusItemTitle(count: count)
        }
        updateStatusItemTitle(count: vm.confirmedCount)
    }

    private func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 17, height: 17)
        let image = NSImage(size: size, flipped: false) { rect in
            let center = NSPoint(x: rect.midX - 0.6, y: rect.midY + 0.5)
            let r: CGFloat = 6.1

            NSColor.black.setStroke()

            // Outer yarn ball circle
            let circleRect = NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            let circle = NSBezierPath(ovalIn: circleRect)
            circle.lineWidth = 1.35
            circle.stroke()

            // Intertwined yarn strands clipped inside the circle
            NSGraphicsContext.saveGraphicsState()
            circle.addClip()

            let strands: [(NSPoint, NSPoint, NSPoint)] = [
                (NSPoint(x: center.x - r, y: center.y + 1.8), NSPoint(x: center.x + r, y: center.y + 3.2), NSPoint(x: center.x, y: center.y - 2.2)),
                (NSPoint(x: center.x - r, y: center.y - 2.6), NSPoint(x: center.x + r, y: center.y - 0.8), NSPoint(x: center.x + 0.5, y: center.y - 5.5)),
                (NSPoint(x: center.x - 2.2, y: center.y + r), NSPoint(x: center.x + 3.6, y: center.y - r), NSPoint(x: center.x - 3.0, y: center.y - 1.5)),
                (NSPoint(x: center.x + 2.4, y: center.y + r), NSPoint(x: center.x - 3.4, y: center.y - r), NSPoint(x: center.x + 3.4, y: center.y - 0.5))
            ]

            for (p0, p1, ctrl) in strands {
                let path = NSBezierPath()
                path.lineWidth = 1.15
                path.lineCapStyle = .round
                path.move(to: p0)
                path.curve(to: p1, controlPoint1: ctrl, controlPoint2: ctrl)
                path.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()

            // Trailing loose thread tail at bottom-right
            let tail = NSBezierPath()
            tail.lineWidth = 1.3
            tail.lineCapStyle = .round
            tail.move(to: NSPoint(x: center.x + 3.8, y: center.y - 4.7))
            tail.curve(
                to: NSPoint(x: rect.maxX - 1.0, y: rect.minY + 1.6),
                controlPoint1: NSPoint(x: center.x + 5.6, y: center.y - 6.8),
                controlPoint2: NSPoint(x: rect.maxX - 2.6, y: rect.minY + 1.2)
            )
            tail.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }

    private func updateStatusItemTitle(count: Int) {
        statusItem?.button?.image = makeMenuBarIcon()
        statusItem?.button?.imagePosition = .imageLeading
        statusItem?.button?.title = count > 0 ? " \(count)" : ""
    }

    private func setupMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }
        button.image = makeMenuBarIcon()
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(handleStatusBarClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "Refresh", action: #selector(refreshNow), keyEquivalent: "r"))
            menu.addItem(NSMenuItem.separator())
            menu.addItem(NSMenuItem(title: "Quit Tether", action: #selector(quitApp), keyEquivalent: "q"))
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            closePopover()
        } else {
            vm.refresh()
            NSApp.activate()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            if let win = popover.contentViewController?.view.window {
                win.level = .floating
                win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                win.makeKey()
            }
        }
    }

    private func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    @objc private func refreshNow() {
        vm.refresh()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
