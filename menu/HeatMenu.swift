import AppKit
import Charts
import ServiceManagement
import SwiftUI
import UserNotifications

// MARK: - data from `heat status --json`

struct Snapshot: Decodable {
    struct Policy: Decodable {
        let hot_c: Double
        let cool_c: Double
        let sleep_c: Double
        let cool_hold: Int
        let sleep_ticks: Int
    }
    let cpu: Double?
    let max: Double?
    let cluster: Double?
    let hotspot: Double?
    let core_n: Int?
    let valid_n: Int?
    let agents: [String]
    let lowpowermode: Int?
    let lp_owned: Bool
    let policy: Policy
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static var support: URL { home.appendingPathComponent("Library/Application Support/heat") }
    static var cli: URL { support.appendingPathComponent("heat") }
    static var log: URL { home.appendingPathComponent("Library/Logs/heat/temperature.csv") }
}

enum Shell {
    @discardableResult
    static func run(_ args: [String]) -> (out: String, code: Int32) {
        guard let exe = args.first else { return ("", -1) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = Array(args.dropFirst())
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (error.localizedDescription, -1) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                process.terminationStatus)
    }
}

struct Sample: Identifiable {
    let id = UUID()
    let time: Date
    let cpu: Double
}

final class HeatModel: ObservableObject {
    static let shared = HeatModel()
    @Published private(set) var snap: Snapshot?
    @Published private(set) var history: [Sample] = []
    @Published private(set) var error: String?

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private var stream: Process?
    private var readHandle: FileHandle?
    private var buffer = Data()
    private var restartWork: DispatchWorkItem?
    private var lastState: (lowpower: Int, owned: Bool)?
    private let ioQueue = DispatchQueue(label: "com.themuuln.heat.watch")

    private init() {
        refresh()
    }

    /// Restarts the long-lived `heat watch --json` stream (called on panel open and after actions).
    func refresh() {
        loadHistory()
        stopStream()
        startStream()
    }

    func stop() {
        stopStream()
    }

    private func stopStream() {
        restartWork?.cancel()
        restartWork = nil
        readHandle?.readabilityHandler = nil
        readHandle = nil
        guard let old = stream else { return }
        stream = nil
        old.terminationHandler = nil
        old.terminate()
    }

    private func startStream() {
        guard stream == nil else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Paths.cli.path)
        process.arguments = ["watch", "--json", "--interval", "10"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        ioQueue.sync { buffer.removeAll() }

        let handle = pipe.fileHandleForReading
        readHandle = handle
        handle.readabilityHandler = { [weak self] source in
            let data = source.availableData
            guard !data.isEmpty, let self else { return }
            self.ioQueue.async { self.ingest(data) }
        }

        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.stream === finished else { return }
                self.readHandle?.readabilityHandler = nil
                self.readHandle = nil
                self.stream = nil
                self.scheduleRestart()
            }
        }

        stream = process
        do {
            try process.run()
        } catch {
            stream = nil
            readHandle?.readabilityHandler = nil
            readHandle = nil
            self.error = "heat CLI not installed at \(Paths.cli.path)"
            scheduleRestart()
        }
    }

    private func scheduleRestart() {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startStream() }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// Parses newline-delimited JSON; unknown keys such as `ts` are ignored by Decodable.
    private func ingest(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty,
                  let decoded = try? JSONDecoder().decode(Snapshot.self, from: line) else { continue }
            DispatchQueue.main.async { [weak self] in self?.apply(decoded) }
        }
    }

    private func apply(_ decoded: Snapshot) {
        error = nil
        snap = decoded
        loadHistory()
        notifyStateChange(decoded)
    }

    var degrees: String {
        guard let cpu = snap?.cpu else { return "—" }
        return String(format: "%.0f°", cpu)
    }

    var severity: Color {
        guard let snap, let cpu = snap.cpu else { return .secondary }
        if cpu >= snap.policy.hot_c { return .red }
        if cpu >= snap.policy.hot_c - 10 { return .orange }
        return .green
    }

    func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notifyStateChange(_ snap: Snapshot) {
        let state = (snap.lowpowermode ?? 0, snap.lp_owned)
        defer { lastState = state }
        guard let previous = lastState,
              state.0 != previous.0 || state.1 != previous.1 else { return }
        let cpu = Int(snap.cpu ?? 0)
        if state.0 == 1 && previous.0 == 0 {
            notify("Heat throttle engaged", "CPU \(cpu)°C — low power mode is on.")
        } else if state.0 == 0 && previous.0 == 1 {
            notify("Heat throttle released", "CPU \(cpu)°C — low power mode is off.")
        }
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    private func loadHistory() {
        guard let fh = try? FileHandle(forReadingFrom: Paths.log) else {
            history = []
            return
        }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let tail = min(size, 128 * 1024)
        guard tail > 0 else { history = []; return }
        try? fh.seek(toOffset: size - tail)
        let text = String(decoding: (try? fh.readToEnd()) ?? Data(), as: UTF8.self)
        let cutoff = Date().addingTimeInterval(-1800)
        var samples: [Sample] = []
        for line in text.split(separator: "\n").suffix(300) {
            let fields = line.split(separator: ",")
            guard fields.count >= 2, let cpu = Double(fields[1]),
                  let date = Self.stamp.date(from: String(fields[0])) else { continue }
            if date >= cutoff { samples.append(Sample(time: date, cpu: cpu)) }
        }
        history = samples
    }
}

enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

enum Actions {
    static func setLowPowerMode(_ on: Bool) {
        Shell.run(["/usr/bin/sudo", "-n", "/usr/bin/pmset", "-a", "lowpowermode", on ? "1" : "0"])
        HeatModel.shared.refresh()
    }

    static func guardTick() {
        Shell.run([Paths.cli.path, "guard"])
        HeatModel.shared.refresh()
    }

    static func openLog() {
        NSWorkspace.shared.open(Paths.log)
    }

    static func terminate() {
        NSApp.terminate(nil)
    }
}

// MARK: - views

struct TempChart: View {
    let samples: [Sample]
    let hot: Double
    let sleep: Double
    @State private var selection: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        Chart {
            ForEach(samples) { sample in
                AreaMark(x: .value("time", sample.time), y: .value("cpu", sample.cpu))
                    .foregroundStyle(
                        LinearGradient(colors: [.orange.opacity(0.20), .clear],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .interpolationMethod(.catmullRom)
                LineMark(x: .value("time", sample.time), y: .value("cpu", sample.cpu))
                    .foregroundStyle(.orange.opacity(0.9))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.catmullRom)
            }
            RuleMark(y: .value("throttle", hot))
                .foregroundStyle(.red.opacity(0.35))
                .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [4, 4]))
            RuleMark(y: .value("sleep", sleep))
                .foregroundStyle(.red.opacity(0.2))
                .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [2, 5]))
            if let selection {
                RuleMark(x: .value("selected", selection))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 45...100)
        .chartXSelection(value: $selection)
        .frame(height: 56)
        .overlay(alignment: .topLeading) {
            if let selected {
                Text("\(Self.clock.string(from: selected.time)) · \(Int(selected.cpu))°")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: .capsule)
                    .padding(.top, 2)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: samples.count)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU temperature, last 30 minutes")
        .accessibilityValue(chartSummary)
    }

    private var selected: Sample? {
        guard let selection else { return nil }
        return samples.min { abs($0.time.timeIntervalSince(selection)) < abs($1.time.timeIntervalSince(selection)) }
    }

    private var chartSummary: String {
        guard let low = samples.map(\.cpu).min(), let high = samples.map(\.cpu).max() else {
            return "no data"
        }
        return "\(Int(low)) to \(Int(high)) degrees Celsius"
    }
}

struct ShortcutRow: View {
    let title: String
    let key: Character
    let shortcut: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13))
                Spacer(minLength: 8)
                Text(shortcut)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
            .background(hover ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(key), modifiers: [.command])
        .onHover { hover = $0 }
    }
}

struct DashboardView: View {
    @ObservedObject private var model = HeatModel.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let snap = model.snap {
                TempChart(samples: model.history,
                          hot: snap.policy.hot_c,
                          sleep: snap.policy.sleep_c)
            }
            meta
            agents
            footer
        }
        .padding(14)
        .frame(width: 384)
        .background(reduceTransparency
                    ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                    : AnyShapeStyle(.regularMaterial),
                    in: .rect(cornerRadius: 16))
        .onAppear { model.refresh() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle().fill(model.severity).frame(width: 5, height: 5)
                    Text("CPU")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(temp)
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("°C")
                        .font(.system(size: 17, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                if let snap = model.snap {
                    Text("hottest core \(Int(snap.max ?? 0))° · mean of \(snap.core_n ?? 0) sensors")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("CPU temperature")
            .accessibilityValue("\(temp) degrees Celsius, \(model.snap?.lowpowermode == 1 ? "throttled" : "nominal")")
            Spacer(minLength: 12)
            badge
        }
    }

    private var badge: some View {
        let on = model.snap?.lowpowermode == 1
        return HStack(spacing: 5) {
            Circle()
                .fill(on ? Color.orange : Color.green)
                .frame(width: 5, height: 5)
            Text(on ? "throttled" : "nominal")
                .font(.system(size: 11, weight: .medium))
                .tracking(0.5)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(on ? Color.orange.opacity(0.14) : Color.primary.opacity(0.06), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(on ? "Throttled" : "Nominal")
    }

    private var meta: some View {
        HStack(spacing: 14) {
            if let snap = model.snap {
                dotStat("hotspot", "\(Int(snap.hotspot ?? 0))°", .orange)
                dotStat("cluster", "\(Int(snap.cluster ?? 0))°", .secondary)
                Text("\(snap.core_n ?? 0) core sensors")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }

    private var agents: some View {
        HStack(spacing: 6) {
            if let list = model.snap?.agents, !list.isEmpty {
                ForEach(Array(list.prefix(4)), id: \.self) { name in
                    HStack(spacing: 5) {
                        Circle().fill(Color.green).frame(width: 5, height: 5)
                        Text(name).font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: .capsule)
                }
                if list.count > 4 {
                    Text("+\(list.count - 4)")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            } else {
                HStack(spacing: 5) {
                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 5, height: 5)
                    Text("no agent running")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let snap = model.snap {
                Text("≥\(Int(snap.policy.hot_c))° throttle · ≥\(Int(snap.policy.sleep_c))° sleep · release ≤\(Int(snap.policy.cool_c))° for \(snap.policy.cool_hold / 60) min")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Toggle(isOn: Binding(get: { LoginItem.enabled },
                                 set: { loginError = LoginItem.set($0) })) {
                Text("Launch at login")
                    .font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            if let loginError {
                Text(loginError)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
            }
            Divider()
            VStack(spacing: 0) {
                ShortcutRow(title: "Run guard tick", key: "g", shortcut: "⌘ G") { Actions.guardTick() }
                ShortcutRow(title: "Throttle now", key: "t", shortcut: "⌘ T") { Actions.setLowPowerMode(true) }
                ShortcutRow(title: "Restore low power mode", key: "r", shortcut: "⌘ R") { Actions.setLowPowerMode(false) }
                ShortcutRow(title: "Open temperature log", key: "l", shortcut: "⌘ L") { Actions.openLog() }
                ShortcutRow(title: "Quit Heat", key: "q", shortcut: "⌘ Q") { Actions.terminate() }
            }
        }
    }

    private func dotStat(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color.opacity(0.8)).frame(width: 5, height: 5).accessibilityHidden(true)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var temp: String {
        guard let cpu = model.snap?.cpu else { return "—" }
        return String(format: "%.0f", cpu)
    }
}

// MARK: - app

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        HeatModel.shared.requestNotifications()
    }

    func applicationWillTerminate(_ notification: Notification) {
        HeatModel.shared.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
            case "throttle": Actions.setLowPowerMode(true)
            case "restore": Actions.setLowPowerMode(false)
            case "guard": Actions.guardTick()
            case "log": Actions.openLog()
            case "login-on":
                if let message = LoginItem.set(true) { NSLog("heat: login item on failed: %@", message) }
            case "login-off":
                if let message = LoginItem.set(false) { NSLog("heat: login item off failed: %@", message) }
            default: break
            }
        }
    }
}

@main
struct HeatMenuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = HeatModel.shared

    var body: some Scene {
        MenuBarExtra {
            DashboardView()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "thermometer.medium")
                Text(model.degrees)
            }
        }
        .menuBarExtraStyle(.window)
    }
}
