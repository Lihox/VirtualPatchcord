// Root-сторож сессии «Виртуального патчкорда».
// Запускается GUI один раз через диалог администратора:
//   patchcord-helper --run --pid <GUI_PID> --uid <UID>
//   patchcord-helper --cleanup feth1 feth2 bridge0 [--route feth1]
// Принимает JSON-команды из FIFO, следит за GUI_PID и при его исчезновении (в т.ч. kill -9)
// разбирает все интерфейсы сессии и завершается.
import Foundation
import PatchCore

var stopRequested: Int32 = 0
func onSignal(_ s: Int32) { stopRequested = 1 }

let args = CommandLine.arguments
let statePath = SessionState.statePath
let logPath = SessionState.logPath
let journalPath = "/var/run/virtualpatchcord-physical.json"
struct RecoveryJournal: Codable { let boot: Int; let ifaces: SessionInterfaces }


func timestamp() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date())
}

var logHandle: FileHandle?
func logLine(_ s: String) {
    logHandle?.write(Data("[\(timestamp())] \(s)\n".utf8))
}

func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

guard geteuid() == 0 else { FileHandle.standardError.write(Data("Нужны права root\n".utf8)); exit(2) }

// Один root-журнал на все экземпляры; старый cleanup не должен обходить его.
let recoveryLock = open("/var/run/virtualpatchcord-physical.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
guard recoveryLock >= 0, flock(recoveryLock, LOCK_EX | LOCK_NB) == 0 else { exit(1) }

// MARK: очистка осиротевших интерфейсов
if let i = args.firstIndex(of: "--cleanup") {
    guard access(journalPath, F_OK) != 0 else {
        FileHandle.standardError.write(Data("Требуется восстановление Ethernet через helper\n".utf8)); exit(1)
    }
    var names = [String](), route: String?
    var j = i + 1
    while j < args.count {
        if args[j] == "--route", j + 1 < args.count { route = args[j + 1]; j += 2 } else { names.append(args[j]); j += 1 }
    }
    guard !names.isEmpty, names.allSatisfy(Cmd.isSessionIface), route.map(Cmd.isSessionIface) ?? true else {
        FileHandle.standardError.write(Data("Недопустимые имена интерфейсов\n".utf8)); exit(2)
    }
    SessionEngine.destroy(names: names, routeIface: route, runner: SystemRunner(), services: SCServiceManager())
    unlink(statePath)
    exit(0)
}

// MARK: сессия
guard args.contains("--run"), let pidStr = value(after: "--pid"), let guiPid = Int32(pidStr), guiPid > 1,
      let uidStr = value(after: "--uid"), let uid = UInt32(uidStr) else {
    FileHandle.standardError.write(Data("Использование: --run --pid N --uid N | --cleanup имена…\n".utf8)); exit(2)
}

setsid()
signal(SIGTERM, onSignal); signal(SIGINT, onSignal); signal(SIGHUP, onSignal)

let fifoPath = SessionState.fifoPath(uid: uid)
// Один сторож на пользователя: повторный запуск (двойной клик, медленный первый старт) тихо выходит.
let lockFd = open("/var/run/virtualpatchcord.\(uid).lock", O_CREAT | O_RDWR, 0o600)
guard lockFd >= 0, flock(lockFd, LOCK_EX | LOCK_NB) == 0 else { exit(0) }
// Файлы в /tmp и /var/run могли быть подложены кем угодно: удаляем и создаём заново.
for p in [statePath, logPath, fifoPath] { unlink(p) }
FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o644])
logHandle = FileHandle(forWritingAtPath: logPath)
mkfifo(fifoPath, 0o600)
chown(fifoPath, uid_t(uid), gid_t.max)
let fd = open(fifoPath, O_RDWR | O_NONBLOCK)
guard fd >= 0 else { logLine("Не удалось открыть канал управления"); exit(1) }

var state = SessionState(helperPid: getpid(), guiPid: guiPid, uid: uid)
func writeState() {
    guard let d = try? JSONEncoder().encode(state) else { return }
    try? d.write(to: URL(fileURLWithPath: statePath), options: .atomic)
    chmod(statePath, 0o644)
}

let serviceManager = SCServiceManager(log: logLine)
func saveJournal(_ ifaces: SessionInterfaces) throws {
    if ifaces.all.isEmpty && ifaces.physicalEthernet == nil {
        if unlink(journalPath) != 0 && errno != ENOENT { throw EngineError(description: "Не удалось удалить журнал") }
        return
    }
    let data = try JSONEncoder().encode(RecoveryJournal(boot: SessionState.bootTime(), ifaces: ifaces))
    try data.write(to: URL(fileURLWithPath: journalPath), options: .atomic)
    guard chmod(journalPath, 0o600) == 0 else { throw EngineError(description: "Не удалось защитить журнал") }
}
let engine = SessionEngine(runner: SystemRunner(), services: serviceManager, log: logLine, journal: saveJournal,
                           identity: OwnedInterface.read)
var journalStat = stat()
if lstat(journalPath, &journalStat) == 0 {
    guard (journalStat.st_mode & S_IFMT) == S_IFREG, journalStat.st_uid == 0,
          journalStat.st_mode & 0o077 == 0,
          let data = FileManager.default.contents(atPath: journalPath),
          let saved = try? JSONDecoder().decode(RecoveryJournal.self, from: data) else {
        logLine("Недостоверный журнал восстановления"); exit(1)
    }
    if saved.boot == SessionState.bootTime() {
        engine.restore(saved.ifaces)
        guard engine.teardown() else {
            logLine("Восстановление не завершено: принадлежность или очистка не подтверждена; журнал сохранён")
            exit(1)
        }
    } else {
        guard serviceManager.remove(ids: saved.ifaces.services), unlink(journalPath) == 0 else { exit(1) }
    }
} else if errno != ENOENT { exit(1) }
logLine("Сторож запущен (pid \(getpid())), слежу за GUI pid \(guiPid)")
writeState()

func handle(_ line: Data) {
    guard let req = try? JSONDecoder().decode(HelperRequest.self, from: line) else { logLine("Нераспознанная команда отклонена"); return }
    if let err = req.validationError() {
        state.status = "error"; state.message = err; state.seq = req.seq
        logLine("Запрос отклонён: \(err)"); writeState(); return
    }
    switch req.cmd {
    case .apply:
        logLine("Применяю профиль: \(req.adapters.count) адаптеров")
        do {
            try engine.apply(req)
            state.status = "ready"; state.message = ""
        } catch {
            state.status = "error"; state.message = "\(error)"
        }
    case .teardown:
        logLine("Разрываю патчкорд")
        if engine.teardown() { state.status = "idle"; state.message = "" }
        else { state.status = "error"; state.message = "Не удалось проверить очистку сессии" }
    case .detachEthernet:
        if engine.detachEthernet() { state.status = "ready"; state.message = "" }
        else { state.status = "error"; state.message = "Не удалось проверить отсоединение Ethernet" }
    case .shutdown:
        stopRequested = 1
    }
    state.seq = req.seq
    state.ifaces = engine.ifaces
    writeState()
}

var buffer = Data()
loop: while stopRequested == 0 {
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    if poll(&pfd, 1, 1000) > 0 {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &chunk, chunk.count)
        if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
        if buffer.count > 1_000_000 { buffer.removeAll() }
    }
    while let nl = buffer.firstIndex(of: 10) {
        let line = buffer[buffer.startIndex..<nl]
        let next = buffer.index(after: nl)
        handle(Data(line))
        buffer.removeSubrange(buffer.startIndex..<next)
        if stopRequested != 0 { break loop }
    }
    // shortcut: kill(pid, 0) не отличает повторное использование PID; для сессии в минуты-часы риск ничтожен.
    if kill(guiPid, 0) != 0 && errno == ESRCH {
        logLine("GUI (pid \(guiPid)) завершился — удаляю интерфейсы сессии")
        break
    }
}

let cleaned = engine.teardown()
if !cleaned { state.status = "error"; state.message = "Не удалось проверить очистку сессии"; state.ifaces = engine.ifaces; writeState() }
logLine(cleaned ? "Сторож завершён" : "Очистка не завершена")
close(fd)
unlink(fifoPath)
if cleaned { unlink(statePath) }
exit(cleaned ? 0 : 1)
