import AppKit
import Combine
import PatchCore
import UniformTypeIdentifiers

final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var profiles: [Profile] { didSet { try? store.save(profiles) } }
    @Published var selected: UUID?
    /// Профиль в том виде, как он сейчас применён к системе.
    @Published var applied: Profile?
    @Published var state: SessionState?
    @Published var stats: [String: IfStats] = [:]
    @Published var trafficActive = false
    @Published var log: [String] = []
    @Published var busy = false
    @Published var message: String?

    let daemon = SessionDaemonManager()
    private let store = ProfileStore()
    private var timer: Timer?
    private var logOffset: UInt64 = 0
    private var lastTotal: UInt64 = 0

    init() {
        let p = store.load()
        profiles = p
        selected = p.first?.id
    }

    var selectedIndex: Int? { profiles.firstIndex { $0.id == selected } }
    var isConnected: Bool { applied != nil && state?.status == "ready" }
    var helperAlive: Bool { daemon.helperAlive() }
    var isDirty: Bool { isConnected && applied != selectedIndex.map { profiles[$0] } }

    /// Системное имя адаптера №i в активной сессии.
    func ifaceName(_ i: Int) -> String? {
        guard isConnected, let c = state?.ifaces.clients, c.indices.contains(i) else { return nil }
        return c[i]
    }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let line = "[\(f.string(from: Date()))] GUI: \(s)"
        log.append(line)
        // Копия в файл, чтобы ошибки можно было прочитать без окна.
        let path = NSHomeDirectory() + "/Library/Logs/VirtualPatchcord.log"
        if let h = FileHandle(forWritingAtPath: path) ?? { FileManager.default.createFile(atPath: path, contents: nil); return FileHandle(forWritingAtPath: path) }() {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: Data((line + "\n").utf8)); try? h.close()
        }
    }

    // MARK: жизненный цикл

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        installSignalHandlers()
        checkOrphans()
    }

    private var signalSources = [DispatchSourceSignal]()
    /// SIGINT/SIGTERM/SIGHUP: сразу просим сторож всё разобрать и выходим без диалогов.
    private func installSignalHandlers() {
        for s in [SIGINT, SIGTERM, SIGHUP] {
            signal(s, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: s, queue: .global())
            src.setEventHandler { [daemon] in daemon.shutdown(); exit(0) }
            src.resume(); signalSources.append(src)
        }
    }

    private func checkOrphans() {
        guard let o = daemon.orphans() else { return }
        let a = NSAlert()
        a.messageText = "Найдены оставшиеся виртуальные адаптеры"
        a.informativeText = "От предыдущего запуска остались: \(o.all.joined(separator: ", ")). Удалить их? Потребуется пароль администратора."
        a.addButton(withTitle: "Удалить"); a.addButton(withTitle: "Оставить")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        note("Очистка осиротевших интерфейсов: \(o.all.joined(separator: ", "))")
        message = daemon.cleanup(o)
    }

    func handleQuit() -> NSApplication.TerminateReply {
        guard daemon.helperAlive() else { return .terminateNow }
        if !(isConnected == false) && !UserDefaults.standard.bool(forKey: "skipQuitConfirm") {
            let a = NSAlert()
            a.messageText = "Виртуальный патчкорд активен"
            a.informativeText = "Закрытие программы разомкнёт соединение и удалит виртуальные адаптеры. Завершить работу?"
            a.addButton(withTitle: "Завершить"); a.addButton(withTitle: "Отмена")
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Больше не спрашивать"
            let r = a.runModal()
            if r != .alertFirstButtonReturn { return .terminateCancel }
            if a.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: "skipQuitConfirm") }
        }
        DispatchQueue.global().async { [daemon] in
            daemon.shutdown()
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    // MARK: действия

    func connectOrApply() {
        guard let i = selectedIndex, !busy else { return }
        let p = profiles[i]
        guard Validation.issues(p).isEmpty else { message = "Исправьте ошибки в настройках адаптеров"; return }
        busy = true; message = nil
        note("Подключение виртуального патчкорда: \(p.name)")
        // Диалог пароля — из основного потока (NSAppleScript); ожидание и команды — в фоне.
        var launched = false
        if !daemon.helperAlive() {
            if let e = daemon.launchHelper() { busy = false; message = e; note("Ошибка: \(e)"); return }
            launched = true
        }
        DispatchQueue.global().async { [self] in
            let err = daemon.connect(p, launched: launched)
            DispatchQueue.main.async {
                self.busy = false
                if let err { self.message = err; self.note("Ошибка: \(err)") } else { self.applied = p; self.note("Патчкорд подключён") }
                self.tick()
            }
        }
    }

    func disconnect() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global().async { [self] in
            let err = daemon.disconnect()
            DispatchQueue.main.async {
                self.busy = false; self.applied = nil
                self.message = err
                self.note("Патчкорд разомкнут")
                self.tick()
            }
        }
    }

    // MARK: опрос (раз в 2 с, в фоне)

    func tick() {
        DispatchQueue.global().async { [self] in
            let st = SessionState.load()
            let all = InterfaceMonitor.read()
            let names = Set((st?.ifaces.clients ?? []))
            let mine = all.filter { names.contains($0.key) }
            let newLog = readLogTail()
            DispatchQueue.main.async {
                self.state = st
                self.stats = mine
                let total = mine.values.reduce(0) { $0 + $1.rxPackets + $1.txPackets }
                self.trafficActive = total != self.lastTotal; self.lastTotal = total
                self.log += newLog
                if self.log.count > 500 { self.log.removeFirst(self.log.count - 500) }
                if st == nil || st?.status != "ready", self.applied != nil, !self.busy { self.applied = nil }
            }
        }
    }

    private func readLogTail() -> [String] {
        guard let h = FileHandle(forReadingAtPath: SessionState.logPath) else { logOffset = 0; return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < logOffset { logOffset = 0 }
        try? h.seek(toOffset: logOffset)
        let data = (try? h.readToEnd()) ?? Data()
        logOffset = size
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { "Сторож \($0)" }
    }

    // MARK: профили

    func newProfile() {
        var p = Profile.presets[0].copy(named: "Новый профиль")
        p.adapters = p.adapters.map { var a = $0; a.label = "Узел"; return a }
        profiles.append(p); selected = p.id
    }

    func duplicateSelected() {
        guard let i = selectedIndex else { return }
        let c = profiles[i].copy(named: profiles[i].name + " (копия)")
        profiles.insert(c, at: i + 1); selected = c.id
    }

    func deleteSelected() {
        guard let i = selectedIndex, profiles.count > 1, profiles[i] != applied else { return }
        profiles.remove(at: i); selected = profiles[min(i, profiles.count - 1)].id
    }

    func exportSelected() {
        guard let i = selectedIndex else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = profiles[i].name + ".json"
        if panel.runModal() == .OK, let url = panel.url {
            do { try ProfileStore.export(profiles[i], to: url) } catch { message = "Экспорт не удался: \(error)" }
        }
    }

    func importProfile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do { let p = try ProfileStore.importProfile(from: url); profiles.append(p); selected = p.id }
            catch { message = "Импорт не удался: \(error)" }
        }
    }

    func copyToClipboard(_ s: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }
}
