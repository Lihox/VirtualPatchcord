import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) { AppModel.shared.start() }
    // Закрытие главного окна = выход (с тем же предупреждением и автоочисткой).
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply { AppModel.shared.handleQuit() }
}

@main
struct VirtualPatchcordApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject var model = AppModel.shared

    var body: some Scene {
        WindowGroup("Виртуальный патчкорд") {
            ContentView(model: model).frame(minWidth: 900, minHeight: 640)
        }
        MenuBarExtra("Виртуальный патчкорд", systemImage: model.isConnected ? "cable.connector" : "cable.connector.horizontal") {
            MenuContent(model: model)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuContent: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Text(model.isConnected ? "Виртуальный патчкорд: подключён" : "Виртуальный патчкорд: разомкнут")
        if let p = model.applied { Text(p.name) }
        Divider()
        if model.isConnected {
            Button("Разомкнуть патчкорд") { model.disconnect() }
        } else {
            Button("Подключить виртуальный патчкорд") { model.connectOrApply() }
        }
        Button("Показать окно") { NSApp.activate(ignoringOtherApps: true); NSApp.windows.first?.makeKeyAndOrderFront(nil) }
        Divider()
        Button("Выход") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
