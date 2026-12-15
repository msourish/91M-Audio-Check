import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

let appTitle = "91M Audio Check"

func timecode(_ n: Double) -> String {
    let ms = Int((max(0, n) * 1000).rounded())
    return String(format: "%02d:%02d.%03d", ms/60000, (ms/1000)%60, ms%1000)
}
func peakLabel(_ m: AudioMetrics?) -> String {
    guard let metric = m else { return "—" }
    guard let db = metric.peakDB else { return metric.silent ? "−∞" : "—" }
    return String(format: "%.1f", db).replacingOccurrences(of: "-", with: "−")
}
struct Stem: Codable {
    let name: String
    let notes: [String]
    let sampleRate, bits, channels, frames: Int?
    let encoding, sha256: String?
    var measurements: AudioMetrics?
    var duration: String {
        guard let frames, let rate = sampleRate, rate > 0 else { return "—" }
        return timecode(Double(frames)/Double(rate))
    }
    var rate: String {
        guard let hz = sampleRate else { return "—" }
        return String(format: "%g kHz", Double(hz)/1000)
    }
    var depth: String {
        guard let bits else { return "—" }
        return "\(bits)-bit " + (encoding ?? "")
    }
    var layout: String {
        switch channels { case 1: return "Mono"; case 2: return "Stereo"; case .some(let c): return "\(c) ch"; default: return "—" }
    }
    var flag: String? {
        guard let metric = measurements else { return sha256 != nil ? "Meter unavailable" : nil }
        if metric.invalidSamples > 0 { return "Non-finite samples" }
        if metric.silent { return "Silent" }
        if metric.clippedSamples > 0 { return "Full scale" }
        return nil
    }
}
struct Report: Codable {
    let status, title, message: String
    let count, studioCount, credentialCount, markerCount: Int
    let editorRemoved, labelsRemoved: Int?
    let output, source: String?
    let warnings: [String]?
    let reused: Bool?
    var entries: [Stem]
    var copied: Bool { status == "ok" && !(output ?? "").isEmpty }
    var single: Bool { status == "checked" }
    var review: Bool { !copied && !single }
    var needsAttention: Bool { review || !(warnings ?? []).isEmpty || entries.contains(where: { $0.flag != nil }) }
    var verdict: String {
        if review { return "Review needed" }
        if !(warnings ?? []).isEmpty { return "Check format" }
        if needsAttention { return "Check levels" }
        if single { return "Inspected" }
        return reused == true ? "Reverified" : "Verified"
    }
    var displayName: String { title.hasSuffix(".zip") ? String(title.dropLast(4)) : title }
    var destination: URL? {
        guard copied, let output, output.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: output, isDirectory: true)
    }
    var original: URL? {
        guard let source, source.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: source)
    }
    var fileSummary: String {
        let rates = Set(entries.compactMap(\.sampleRate))
        let depths = Set(entries.compactMap(\.bits))
        var p = ["\(count) " + (count == 1 ? "WAV" : "WAVs")]
        if let first = entries.first, !rates.isEmpty {
            p.append(rates.count == 1 ? first.rate : "Mixed rates")
            if !depths.isEmpty { p.append(depths.count == 1 ? first.depth : "Mixed depths") }
        }
        return p.joined(separator: "   ·   ")
    }
    var meterWarnings: [String] {
        var result = warnings ?? []
        let full = entries.filter { $0.measurements?.clippedSamples ?? 0 > 0 }.count
        let invalid = entries.filter { $0.measurements?.invalidSamples ?? 0 > 0 }.count
        let silent = entries.filter { $0.measurements?.silent == true }.count
        let missing = entries.filter { $0.flag == "Meter unavailable" }.count
        if invalid > 0 { result.append("Non-finite samples in \(invalid) of \(count) files.") }
        if full > 0 { result.append("\(full) of \(count) files reach 0 dBFS or higher.") }
        if silent > 0 { result.append("Silent files: \(silent).") }
        if missing > 0 { result.append("Sample metering unavailable for \(missing) of \(count) files.") }
        return result
    }
}
struct Check: Identifiable, Codable {
    let id: UUID
    let date: Date
    let report: Report
    var text: String {
        let r = report
        var lines = [appTitle, r.title, date.formatted(date:.long, time:.standard), "", r.fileSummary, r.message]
        if let dest = r.destination { lines += ["Resolve copies   " + dest.lastPathComponent] }
        lines += ["", "Original WAV metadata", "Studio notes   \(r.studioCount)     •     Possible AI labels   \(r.markerCount)     •     C2PA   \(r.credentialCount)"]
        lines += r.meterWarnings
        for e in r.entries {
            lines += ["", e.name]
            if e.sampleRate != nil { lines += ["\(e.rate)   ·   \(e.depth)   ·   \(e.layout)   ·   \(e.duration)"] }
            if let m = e.measurements {
                lines += ["Sample peak   \(peakLabel(m)) dBFS    •    Samples at or above full scale   \(m.clippedSamples)    •    Invalid samples   \(m.invalidSamples)"]
                if m.silent { lines.append("Digital silence") }
            }
            if let hash = e.sha256 { lines += ["Audio SHA-256   \(hash)"] }
            lines += e.notes
        }
        lines += ["", "Peak values are sample peaks. A full-scale reading alone does not establish audible distortion.",
                  "Metadata checks do not authenticate signatures, identify authorship or detect watermarks in audio."]
        return lines.joined(separator: "\n")
    }
}
struct ProgressInfo {
    var name: String
    var done: Int
    var total: Int
    var metering = false
    var phase: String { metering ? "Measuring audio" : (total > 1 ? "Verifying stems" : "Reading export") }
}
private struct Event: Decodable {
    let event: String
    var message: String? = nil
    var result: Report? = nil
    var done: Int? = nil
    var total: Int? = nil
}

// Keep all pipe I/O, WAV metering and format decoding off the main thread.
private final class Worker {
    private let process = Process()
    private var control: FileHandle?
    var active = true
    func stop() {
        active = false
        try? control?.close()
        control = nil
        if process.isRunning { process.terminate() }
    }
    func send(_ action: String) throws {
        guard let control, process.isRunning else { throw CocoaError(.fileWriteUnknown) }
        try control.write(contentsOf: Data((action + "\n").utf8))
    }
    func run(root: URL, selected: URL?, receive: @escaping (Event) -> Void) throws {
        guard let script = Bundle.main.url(forResource: "watch", withExtension: "py") else { throw CocoaError(.fileNoSuchFile) }
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        process.arguments = ["-I","-B","-u",script.path,root.path] + (selected.map { ["--check",$0.path] } ?? ["--control"])
        if selected == nil {
            let pipe = Pipe()
            process.standardInput = pipe
            control = pipe.fileHandleForWriting
        } else { process.standardInput = FileHandle.nullDevice }
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let reader = stdout.fileHandleForReading
        try process.run()
        let deliver: (Event) -> Void = { [weak self] event in
            DispatchQueue.main.async { [weak self] in if self?.active == true { receive(event) } }
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { try? reader.close() }
            var bytes = [UInt8](repeating:0, count:32768)
            var pending = Data()
            let decoder = JSONDecoder()
            do {
                while true {
                    let n = bytes.withUnsafeMutableBytes { Darwin.read(reader.fileDescriptor, $0.baseAddress!, $0.count) }
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { break }
                    pending.append(contentsOf: bytes.prefix(n))
                    while let end = pending.firstIndex(of:10) {
                        var event = try decoder.decode(Event.self, from: pending[..<end])
                        pending.removeSubrange(...end)
                        if var r = event.result, r.copied || r.single || (selected != nil && r.count == 1 && r.entries.first?.sha256 != nil && ["wav","wave","bwf"].contains(selected?.pathExtension.lowercased() ?? "")) {
                            for i in r.entries.indices {
                                let name = r.entries[i].name
                                let url = r.copied ? r.destination?.appendingPathComponent(name) : r.original
                                if let url, (name as NSString).lastPathComponent == name, !name.hasPrefix("."),
                                   (try? url.resourceValues(forKeys:[.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true {
                                    deliver(Event(event:"metering", message:name, done:i, total:r.entries.count))
                                    r.entries[i].measurements = Meter.measure(url)
                                }
                            }
                            event.result = r
                        }
                        deliver(event)
                    }
                    if pending.count > 4 * 1024 * 1024 { throw CocoaError(.fileReadCorruptFile) }
                }
            } catch { if process.isRunning { process.terminate() } }
            deliver(Event(event:"closed"))
        }
    }
}

enum MonitorState: String {
    case starting = "Connecting"
    case watching = "Watching"
    case paused = "Paused"
    case offline = "Drive offline"
    case error = "Stopped"
}
final class Session: ObservableObject {
    @Published var folder: URL
    @Published var state = MonitorState.starting
    @Published var history: [Check] = []
    @Published var selected: UUID?
    @Published var progress: ProgressInfo?
    @Published var notice: String?
    @Published var copied = false
    weak var window: NSWindow?
    var updateMenu: (() -> Void)?
    private var watcher: Worker?
    private var manual: Worker?
    private var pending: URL?
    private var resumeAuto = false
    var manualRunning: Bool { pending != nil || manual != nil }
    private let storageQueue = DispatchQueue(label:"studio.91m.audio.history",qos:.utility)
    private let historyURL = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent(appTitle,isDirectory:true).appendingPathComponent("Recent.plist")
    var current: Check? { history.first { $0.id == selected } }
    var busy: Bool { progress != nil || pending != nil || manual != nil }
    init() {
        if let custom = UserDefaults.standard.string(forKey:"WatchPath"), !custom.isEmpty {
            folder = URL(fileURLWithPath:(custom as NSString).expandingTildeInPath,isDirectory:true)
        } else {
            let fm = FileManager.default
            let music = fm.urls(for:.musicDirectory, in:.userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory:true)
            folder = music.appendingPathComponent(appTitle, isDirectory:true)
            do {
                try fm.createDirectory(at:folder, withIntermediateDirectories:true)
                UserDefaults.standard.set(folder.path, forKey:"WatchPath")
            } catch {
                notice = "Choose a writable folder to start watching for new exports."
            }
        }
        if let data = try? Data(contentsOf:historyURL), data.count < 24*1024*1024,
           let entries = try? PropertyListDecoder().decode([Check].self, from:data) { history = Array(entries.prefix(12)) }
    }
    private func saveHistory() {
        let records = history, url = historyURL
        storageQueue.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at:url.deletingLastPathComponent(), withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                let data = try encoder.encode(records)
                try data.write(to:url,options:.atomic)
            } catch {
                DispatchQueue.main.async { [weak self] in self?.notice = "Couldn’t save check history. The audio files are untouched." }
            }
        }
    }
    func remove(_ id: UUID) {
        if selected == id { selected = nil }
        history.removeAll { $0.id == id }
        saveHistory()
        updateMenu?()
    }
    func shutdown() {
        watcher?.stop()
        manual?.stop()
        storageQueue.sync {}
    }
    func start() {
        watcher?.stop()
        let task = Worker()
        watcher = task
        state = .starting
        notice = nil
        do {
            try task.run(root:folder,selected:nil) { [weak self] ev in self?.handle(ev, manual:false) }
        } catch { fail() }
        updateMenu?()
    }
    private func fail() {
        watcher?.stop()
        watcher = nil
        state = .error
        if manual == nil { progress = nil }
        pending = nil
        resumeAuto = false
        notice = "The folder monitor stopped. Retry or choose another folder."
        updateMenu?()
    }
    private func command(_ value: String) {
        do {
            guard let watcher else { throw CocoaError(.fileNoSuchFile) }
            state = .starting
            try watcher.send(value)
        } catch { fail() }
        updateMenu?()
    }
    func toggle() {
        guard !busy else { return }
        switch state {
        case .watching: command("pause")
        case .paused: command("resume")
        case .error, .offline: start()
        case .starting: break
        }
    }
    func inspect(_ url: URL) {
        guard !busy, state != .starting else { notice = "Wait for the current check to finish, then try again."; return }
        guard url.isFileURL else { notice = "Choose a local file or folder."; return }
        notice = nil
        pending = url
        progress = ProgressInfo(name:url.lastPathComponent,done:0,total:0)
        resumeAuto = state == .watching
        if resumeAuto { command("pause") } else { runManual() }
    }
    private func runManual() {
        guard let url = pending else { return }
        pending = nil
        let task = Worker()
        manual = task
        do {
            try task.run(root:folder,selected:url) { [weak self] ev in self?.handle(ev, manual:true) }
        } catch { endManual(failed:true) }
        updateMenu?()
    }
    private func endManual(failed: Bool) {
        manual?.stop()
        manual = nil
        progress = nil
        if failed { notice = "Check interrupted. Confirm the source is available and try again." }
        if resumeAuto { resumeAuto = false; command("resume") }
        updateMenu?()
    }
    private func handle(_ event: Event, manual isManual: Bool) {
        switch event.event {
        case "ready":
            if state == .offline { notice = nil }
            state = .watching
        case "offline":
            state = .offline
            if manual == nil && pending == nil { progress = nil }
            notice = event.message ?? "Connect the drive to resume watching."
        case "paused":
            state = .paused
            if pending != nil { runManual() }
        case "processing","metering":
            progress = ProgressInfo(name:event.message ?? "Reading files…", done:event.done ?? 0, total:event.total ?? 0, metering:event.event == "metering")
        case "report":
            guard let r = event.result else { break }
            let item = Check(id:UUID(),date:Date(),report:r)
            history.removeAll { record in
                if let out = r.destination { return record.report.destination == out }
                return record.report.original == r.original && record.report.status == r.status && r.original != nil
            }
            history.insert(item,at:0)
            history = Array(history.prefix(12))
            selected = item.id
            copied = false
            saveHistory()
            progress = nil
            if isManual { endManual(failed:false) }
        case "notice":
            notice = event.message ?? "This item needs review."
            progress = nil
        case "closed","error":
            if isManual { endManual(failed:true) } else { fail() }
        default: break
        }
        updateMenu?()
    }

    func choose(folderOnly: Bool) {
        guard !busy, let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = !folderOnly
        panel.allowsMultipleSelection = false
        if !folderOnly {
            panel.allowedContentTypes = [.folder, .zip, .wav] + ["wave","bwf","bw64","rf64"].compactMap { UTType(filenameExtension:$0) }
        }
        panel.prompt = folderOnly ? "Watch folder" : "Check"
        panel.message = folderOnly ? "New multitracks in this folder will be checked automatically." : "Choose a Studio ZIP or stem folder to prepare copies. Select one WAV for read-only inspection."
        if FileManager.default.fileExists(atPath:folder.path) { panel.directoryURL = folder }
        panel.beginSheetModal(for:window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard !self.busy else { self.notice = "The monitor started a check. Try again after it finishes."; return }
            if folderOnly {
                let next = url.resolvingSymlinksInPath()
                guard next.lastPathComponent != "FOI Resolve" else { self.notice = "Choose the input folder that contains FOI Resolve."; return }
                self.folder = next
                UserDefaults.standard.set(next.path,forKey:"WatchPath")
                self.start()
            } else { self.inspect(url) }
        }
    }
    func openOutput() {
        let target = folder.appendingPathComponent("FOI Resolve", isDirectory:true)
        if FileManager.default.fileExists(atPath:target.path) { open(target) }
        else { notice = "The first verified multitrack will create FOI Resolve in the watch folder." }
    }
    func open(_ url: URL?) {
        guard let url, url.isFileURL, FileManager.default.fileExists(atPath:url.path) else {
            notice = "Folder or file unavailable. Check the drive or the original location."
            return
        }
        if url.hasDirectoryPath {
            if !NSWorkspace.shared.open(url) { notice = "Couldn’t open this folder in Finder." }
        } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    func copyReport(_ record: Check) {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(record.text,forType:.string)
        DispatchQueue.main.asyncAfter(deadline:.now()+2) { [weak self] in self?.copied = false }
    }
    func export(_ record: Check) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = String(record.report.displayName.prefix(80)).replacingOccurrences(of:"/",with:"-") + " - Audio Check.txt"
        panel.directoryURL = folder
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try record.text.write(to:url,atomically:true, encoding:.utf8) }
            catch { self?.notice = "Couldn’t save the report. Choose another folder." }
        }
    }
}
