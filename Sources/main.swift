import AppKit
import SwiftUI
import SQLite3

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
        case .claude: return ["Claude"]
        case .codex: return ["Codex", "OpenAI Codex"]
        case .antigravity: return ["Antigravity", "Google Antigravity"]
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

// MARK: - Harness Scanners

enum SessionScanner {
    static let activeWindowSeconds: TimeInterval = 6 * 3600 // Last 6 hours
    static let workingRecencySeconds: TimeInterval = 15

    static func scanAll() -> [AgentSession] {
        var results: [AgentSession] = []
        results.append(contentsOf: scanCodex())
        results.append(contentsOf: scanAntigravity())
        results.append(contentsOf: scanClaude())
        return results.sorted { a, b in
            if a.status != b.status { return a.status < b.status }
            return a.updatedAt > b.updatedAt
        }
    }

    // 1. Codex (~/.codex/state_5.sqlite)
    private static func scanCodex() -> [AgentSession] {
        let dbPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/state_5.sqlite").path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else { return [] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let cutoff = Int64(Date().timeIntervalSince1970 - activeWindowSeconds)
        let query = """
            SELECT id, title, cwd, updated_at, rollout_path
            FROM threads
            WHERE archived = 0 AND updated_at > ?
            ORDER BY updated_at DESC
            LIMIT 20;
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

            if let rolloutC = sqlite3_column_text(stmt, 4) {
                let rolloutPath = String(cString: rolloutC)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: rolloutPath),
                   let mtime = attrs[.modificationDate] as? Date, mtime > updatedAt {
                    updatedAt = mtime
                }
            }

            let project = URL(fileURLWithPath: cwd).lastPathComponent
            let cleanTitle = sanitizeTitle(rawTitle)
            let isWorking = now.timeIntervalSince(updatedAt) < workingRecencySeconds

            sessions.append(AgentSession(
                id: id,
                harness: .codex,
                project: project.isEmpty ? "Codex" : project,
                title: cleanTitle.isEmpty ? "Codex Session" : cleanTitle,
                status: isWorking ? .working : .waiting,
                updatedAt: updatedAt
            ))
        }
        return sessions
    }

    // 2. Antigravity (~/.gemini/antigravity/brain/<uuid>/.system_generated/logs/transcript.jsonl)
    private static func scanAntigravity() -> [AgentSession] {
        let brainDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain")
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: brainDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return [] }

        let now = Date()
        var sessions: [AgentSession] = []

        for dir in entries {
            let id = dir.lastPathComponent
            if id == "tempmediaStorage" { continue }
            let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: transcript.path),
                  let mtime = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(mtime) < activeWindowSeconds else { continue }

            let firstLine = readFirstLines(url: transcript, maxBytes: 4096)
            let lastLine = readLastLine(url: transcript, maxBytes: 8192)

            let title = extractAntigravityTitle(from: firstLine) ?? "Antigravity Session"
            let status = inferAntigravityStatus(lastLine: lastLine, mtime: mtime, now: now)

            sessions.append(AgentSession(
                id: id,
                harness: .antigravity,
                project: "Antigravity",
                title: title,
                status: status,
                updatedAt: mtime
            ))
        }
        return sessions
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

    // 3. Claude (~/.claude/projects/*/*.jsonl)
    private static func scanClaude() -> [AgentSession] {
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
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                      let mtime = attrs[.modificationDate] as? Date,
                      now.timeIntervalSince(mtime) < activeWindowSeconds else { continue }

                let id = file.deletingPathExtension().lastPathComponent
                let projName = projDir.lastPathComponent
                    .split(separator: "-")
                    .last
                    .map(String.init) ?? "Claude"

                let firstChunk = readFirstLines(url: file, maxBytes: 8192)
                let lastLine = readLastLine(url: file, maxBytes: 8192)
                let title = extractClaudeTitle(from: firstChunk) ?? "Claude Session"
                let status = inferClaudeStatus(lastLine: lastLine, mtime: mtime, now: now)

                sessions.append(AgentSession(
                    id: id,
                    harness: .claude,
                    project: projName,
                    title: title,
                    status: status,
                    updatedAt: mtime
                ))
            }
        }
        return sessions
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

    private let dismissedStore = DismissedStore()
    private var timer: Timer?

    var waitingCount: Int { sessions.filter { $0.status == .waiting }.count }
    var workingCount: Int { sessions.filter { $0.status == .working }.count }
    var isOverWipLimit: Bool { sessions.count > wipLimit }

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let all = SessionScanner.scanAll()
            DispatchQueue.main.async {
                self.sessions = all.filter { !self.dismissedStore.isDismissed($0) }
            }
        }
    }

    func markDone(_ session: AgentSession) {
        dismissedStore.markDone(session)
        sessions.removeAll { $0.dismissKey == session.dismissKey }
    }

    func resetDismissed() {
        dismissedStore.clearAll()
        refresh()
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

// MARK: - SwiftUI Widget View

struct WidgetView: View {
    @ObservedObject var vm: RadarViewModel
    var onTogglePin: (Bool) -> Void
    var onResize: (Bool) -> Void

    var body: some View {
        ZStack {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )

            VStack(spacing: 0) {
                headerBar
                if !vm.isCollapsed {
                    Divider().background(Color.white.opacity(0.08))
                    sessionList
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            // Active count badge
            HStack(spacing: 4) {
                Text("\(vm.sessions.count)")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(vm.isOverWipLimit ? Color(red: 1.0, green: 0.42, blue: 0.42) : .white)
                Text("ACTIVE")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.55))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(vm.isOverWipLimit ? Color.red.opacity(0.22) : Color.white.opacity(0.08))
            )

            // Waiting / Working signal pills
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Circle().fill(SessionStatus.waiting.dotColor).frame(width: 7, height: 7)
                    Text("\(vm.waitingCount)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.9))
                }
                HStack(spacing: 4) {
                    Circle().fill(SessionStatus.working.dotColor).frame(width: 7, height: 7)
                    Text("\(vm.workingCount)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.9))
                }
            }

            Spacer()

            // Restore dismissed button
            Button(action: { vm.resetDismissed() }) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
            }
            .buttonStyle(.plain)
            .help("Show dismissed sessions")

            // Pin always-on-top toggle
            Button(action: {
                vm.isAlwaysOnTop.toggle()
                onTogglePin(vm.isAlwaysOnTop)
            }) {
                Image(systemName: vm.isAlwaysOnTop ? "pin.fill" : "pin.slash")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(vm.isAlwaysOnTop ? .white.opacity(0.85) : .white.opacity(0.35))
            }
            .buttonStyle(.plain)
            .help(vm.isAlwaysOnTop ? "Pinned on top" : "Normal window level")

            // Collapse toggle
            Button(action: {
                vm.isCollapsed.toggle()
                onResize(vm.isCollapsed)
            }) {
                Image(systemName: vm.isCollapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.55))
            }
            .buttonStyle(.plain)
            .help(vm.isCollapsed ? "Expand" : "Collapse to pill")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(WindowDragArea())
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
                    LazyVStack(spacing: 6) {
                        ForEach(vm.sessions) { session in
                            SessionRow(
                                session: session,
                                isHovering: vm.hoveredKey == session.dismissKey,
                                onHoverChange: { hovering in
                                    vm.hoveredKey = hovering ? session.dismissKey : (vm.hoveredKey == session.dismissKey ? nil : vm.hoveredKey)
                                },
                                onFocus: { vm.focusApp(for: session.harness) },
                                onDone: { vm.markDone(session) }
                            )
                        }
                    }
                    .padding(10)
                }
            }
        }
    }
}

struct SessionRow: View {
    let session: AgentSession
    let isHovering: Bool
    let onHoverChange: (Bool) -> Void
    let onFocus: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Status light
            Circle()
                .fill(session.status.dotColor)
                .frame(width: 8, height: 8)
                .shadow(color: session.status.dotColor.opacity(0.6), radius: session.status == .waiting ? 4 : 2)

            // Harness badge
            Text(session.harness.badgeText)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(session.harness.color.opacity(0.85)))

            // Title + project/time
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(session.project)
                        .font(.system(size: 9.5))
                        .foregroundColor(.white.opacity(0.48))
                        .lineLimit(1)
                    Text("·")
                        .font(.system(size: 9.5))
                        .foregroundColor(.white.opacity(0.3))
                    Text(relativeTime(session.updatedAt))
                        .font(.system(size: 9.5))
                        .foregroundColor(.white.opacity(0.42))
                }
            }

            Spacer(minLength: 4)

            // Todo Done button
            Button(action: onDone) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(isHovering ? .white.opacity(0.85) : .white.opacity(0.35))
            }
            .buttonStyle(.plain)
            .help("Mark done (hide until next update)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    session.status == .waiting
                        ? Color(red: 0.98, green: 0.75, blue: 0.18).opacity(isHovering ? 0.16 : 0.09)
                        : Color.white.opacity(isHovering ? 0.10 : 0.05)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in onHoverChange(hovering) }
        .onTapGesture { onFocus() }
    }

    private func relativeTime(_ date: Date) -> String {
        let secs = Int(Date().timeIntervalSince(date))
        if secs < 60 { return "\(max(secs, 1))s" }
        let mins = secs / 60
        if mins < 60 { return "\(mins)m" }
        return "\(mins / 60)h"
    }
}

// MARK: - App Delegate & Floating Panel

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: FloatingPanel!
    private var vm = RadarViewModel()
    private var statusItem: NSStatusItem?

    private let expandedSize = NSSize(width: 310, height: 320)
    private let collapsedSize = NSSize(width: 240, height: 42)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.maxX - expandedSize.width - 20,
            y: screenFrame.maxY - expandedSize.height - 20
        )

        panel = FloatingPanel(
            contentRect: NSRect(origin: origin, size: expandedSize),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 240, height: 42)

        let rootView = WidgetView(
            vm: vm,
            onTogglePin: { [weak self] pinned in
                self?.panel.level = pinned ? .floating : .normal
            },
            onResize: { [weak self] collapsed in
                guard let self else { return }
                let oldFrame = self.panel.frame
                let targetSize = collapsed ? self.collapsedSize : self.expandedSize
                let newOrigin = NSPoint(
                    x: oldFrame.maxX - targetSize.width,
                    y: oldFrame.maxY - targetSize.height
                )
                self.panel.setFrame(NSRect(origin: newOrigin, size: targetSize), display: true, animate: true)
            }
        )

        panel.contentView = NSHostingView(rootView: rootView)
        panel.orderFrontRegardless()

        setupMenuBarItem()
    }

    private func setupMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.title = "◎"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Show / Focus Widget", action: #selector(showWidget), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit Tether", action: #selector(quitApp), keyEquivalent: "q"))
        statusItem?.menu = menu
    }

    @objc private func showWidget() {
        panel.orderFrontRegardless()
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
