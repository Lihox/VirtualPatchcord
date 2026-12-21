import SwiftUI

private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Виртуальный патчкорд"

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var mainWindow: NSWindow?
    private var aboutWindow: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        PatchTheme.registerFonts()
        showMainWindow()
        AppModel.shared.start()
    }

    // Закрытие главного окна = выход (с тем же предупреждением и автоочисткой).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === mainWindow {
            NSApp.terminate(nil)
            return false
        }
        return true
    }

    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply { AppModel.shared.handleQuit() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func showMainWindow() {
        if mainWindow == nil {
            let window = makeWindow(title: appName, resizable: true) {
                ContentView(model: AppModel.shared).frame(minWidth: 900, minHeight: 608)
            }
            window.contentMinSize = NSSize(width: 900, height: 640)
            window.setContentSize(NSSize(width: 1100, height: 760))
            window.delegate = self
            window.center()
            mainWindow = window
        }
        present(mainWindow)
    }

    func showAbout() {
        if aboutWindow == nil {
            aboutWindow = makeWindow(title: "О программе", resizable: false) { AboutView() }
            aboutWindow?.center()
        }
        present(aboutWindow)
    }

    private func makeWindow<Content: View>(title: String, resizable: Bool, @ViewBuilder content: () -> Content) -> NSWindow {
        let host = NSHostingController(rootView: VStack(spacing: 0) {
            PatchTitleBar(title: title)
            content()
        }.patchWindowBackground().ignoresSafeArea(.container, edges: .top))
        if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
        let window = NSWindow(contentViewController: host)
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        window.styleMask = style
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct AboutView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            Text(appName).font(PatchTheme.display(24)).lineLimit(1).minimumScaleFactor(0.65)
            Text("by Dj LIHOX").font(PatchTheme.display(14)).foregroundStyle(PatchTheme.gradient)
            Text("Версия \(version)").font(PatchTheme.text(12)).foregroundStyle(.secondary)
            Text("Виртуальная сеть для светового пульта, визуализатора и других приложений на одном Mac.")
                .padding(.top, 6)
            Text("Соединяет от двух до пяти ролей. В профиль можно добавить выделенный проводной Ethernet.")
                .foregroundStyle(.secondary)
            Divider().padding(.vertical, 4)
            Text("Идея и автор: Dj LIHOX").font(PatchTheme.text(12))
            Text("Шрифты Onest и Unbounded распространяются по лицензии SIL Open Font License.")
                .font(PatchTheme.text(11)).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .font(PatchTheme.text(13))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .frame(width: 380)
    }
}

@main
struct VirtualPatchcordApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra(appName, systemImage: model.isConnected ? "cable.connector" : "cable.connector.horizontal") {
            MenuContent(model: model, showMainWindow: delegate.showMainWindow, showAbout: delegate.showAbout)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("О программе \(appName)") { delegate.showAbout() }
            }
        }
    }
}

struct MenuContent: View {
    @ObservedObject var model: AppModel
    let showMainWindow: () -> Void
    let showAbout: () -> Void
    var body: some View {
        Text(model.isConnected ? "Виртуальный патчкорд: подключён" : "Виртуальный патчкорд: разомкнут")
        if let p = model.applied { Text(p.name) }
        Divider()
        if model.isConnected {
            Button("Разомкнуть патчкорд") { model.disconnect() }
        } else {
            Button("Подключить виртуальный патчкорд") { model.connectOrApply() }
        }
        Button("Показать окно", action: showMainWindow)
        Button("О программе", action: showAbout)
        Divider()
        Button("Выход") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
