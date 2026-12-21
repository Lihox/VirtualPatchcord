import Foundation
import PatchCore

/// GUI-сторона привилегированной сессии: один раз просит пароль, запускает root-сторож
/// и дальше общается с ним через FIFO без повторных запросов.
final class SessionDaemonManager {
    let uid = getuid()

    /// Для root-процесса kill(pid, 0) от обычного пользователя даёт EPERM: это «жив», а не «мёртв».
    static func pidAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
    var seq = 0
    var fifo: String { SessionState.fifoPath(uid: uid) }

    var helperURL: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("patchcord-helper")
    }

    /// Сторож жив и принадлежит именно этому GUI-процессу.
    func helperAlive() -> Bool {
        guard let s = SessionState.load(), s.guiPid == getpid(), Self.pidAlive(s.helperPid) else { return false }
        return FileManager.default.fileExists(atPath: fifo)
    }

    /// Диалог администратора (Touch ID / пароль). nil — успех, иначе текст ошибки.
    func runAdmin(command: String, prompt: String) -> String? {
        var err: NSDictionary?
        NSAppleScript(source: Admin.appleScript(command: command, prompt: prompt))?.executeAndReturnError(&err)
        guard let e = err else { return nil }
        if (e[NSAppleScript.errorNumber] as? Int) == -128 { return "Отменено: пароль администратора не введён" }
        return (e[NSAppleScript.errorMessage] as? String) ?? "Не удалось получить права администратора"
    }

    func launchHelper() -> String? {
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else { return "Не найден patchcord-helper в бандле приложения" }
        let cmd = Admin.launchCommand(helper: helperURL.path, guiPid: getpid(), uid: uid)
        return runAdmin(command: cmd, prompt: "Виртуальный патчкорд создаёт виртуальные сетевые адаптеры.")
    }

    func waitFor(timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.1) }
        return cond()
    }

    func waitUntilReadyToListen() -> String? {
        // Первый запуск неподписанного helper'а от root может занять заметное время (проверка системой).
        if waitFor(timeout: 40, { helperAlive() }) { return nil }
        let out = (try? String(contentsOfFile: "/tmp/virtualpatchcord_launch.log", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "Сторож не запустился" + (out.isEmpty ? " (вывода нет)" : ": " + String(out.suffix(200)))
    }

    /// Отправляет команду и ждёт, пока сторож подтвердит её номером seq.
    func send(_ make: (Int) -> HelperRequest) -> String? {
        seq += 1
        let req = make(seq)
        guard var data = try? JSONEncoder().encode(req) else { return "Ошибка кодирования команды" }
        data.append(10)
        let fd = open(fifo, O_WRONLY | O_NONBLOCK)
        guard fd >= 0 else { return "Канал управления недоступен" }
        let n = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        close(fd)
        guard n == data.count else { return "Не удалось передать команду сторожу" }
        if req.cmd == .shutdown { return nil }
        guard waitFor(timeout: 20, { (SessionState.load()?.seq ?? 0) >= req.seq }) else { return "Сторож не ответил за 20 секунд" }
        if let s = SessionState.load(), s.status == "error" { return s.message }
        return nil
    }

    /// `launched`: сторож только что запущен из основного потока (диалог пароля), осталось дождаться его.
    func connect(_ p: Profile, launched: Bool, physicalEthernet: PhysicalEthernet? = nil) -> String? {
        if launched || !helperAlive() {
            if !launched, let e = launchHelper() { return e }
            if let e = waitUntilReadyToListen() { return e }
        }
        return send { HelperRequest(apply: p, seq: $0, physicalEthernet: physicalEthernet) }
    }

    func disconnect() -> String? { send { HelperRequest(cmd: .teardown, seq: $0) } }
    func detachEthernet() -> String? { send { HelperRequest(cmd: .detachEthernet, seq: $0) } }

    /// Штатное завершение: сторож разбирает интерфейсы и сам выходит.
    func shutdown() {
        guard helperAlive(), let pid = SessionState.load()?.helperPid else { return }
        _ = send { HelperRequest(cmd: .shutdown, seq: $0) }
        _ = waitFor(timeout: 6) { !Self.pidAlive(pid) }
    }

    // MARK: осиротевшие интерфейсы

    /// Интерфейсы из state-файла прошлого запуска, которые всё ещё есть в системе.
    func orphans() -> SessionInterfaces? {
        guard let s = SessionState.load(), s.boot == SessionState.bootTime(),
              s.guiPid != getpid(), !Self.pidAlive(s.helperPid) else { return nil }
        let existing = Set(InterfaceMonitor.read().keys)
        var i = s.ifaces
        i.clients = i.clients.filter(existing.contains); i.ports = i.ports.filter(existing.contains)
        i.bridge = i.bridge.flatMap { existing.contains($0) ? $0 : nil }
        return i.all.isEmpty ? nil : i
    }

    func cleanup(_ i: SessionInterfaces) -> String? {
        guard let cmd = Admin.cleanupCommand(helper: helperURL.path, ifaces: i.all, routeIface: i.multicastRouteIface) else {
            return "Недопустимые имена интерфейсов в state-файле"
        }
        return runAdmin(command: cmd, prompt: "Виртуальный патчкорд удаляет оставшиеся виртуальные адаптеры.")
    }
}
