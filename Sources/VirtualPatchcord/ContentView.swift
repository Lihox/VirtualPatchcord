import SwiftUI
import PatchCore

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HSplitView {
            SidebarView(model: model)
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
            Group {
                if let i = model.selectedIndex {
                    ProfileEditor(model: model, profile: $model.profiles[i])
                } else {
                    Text("Выберите профиль").foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(PatchTheme.text(13))
    }
}

struct SidebarView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            List(selection: $model.selected) {
                ForEach(model.profiles) { p in
                    HStack {
                        Circle().fill(model.applied?.id == p.id ? Color.green : Color.clear)
                            .overlay(Circle().stroke(Color.secondary.opacity(0.4)))
                            .frame(width: 9, height: 9)
                        VStack(alignment: .leading) {
                            Text(p.name).lineLimit(2)
                            Text("\(p.adapters.count) адаптера(ов)").font(PatchTheme.text(11)).foregroundStyle(.secondary)
                        }
                    }.tag(p.id)
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack {
                Button { model.newProfile() } label: { Label("Новый профиль", systemImage: "plus") }
                Spacer()
                Button { model.duplicateSelected() } label: { Image(systemName: "plus.square.on.square") }.help("Дублировать")
                Button { model.importProfile() } label: { Image(systemName: "square.and.arrow.down") }.help("Импорт профиля")
                Button { model.exportSelected() } label: { Image(systemName: "square.and.arrow.up") }.help("Экспорт профиля")
                Button(role: .destructive) { model.deleteSelected() } label: { Image(systemName: "trash") }.help("Удалить")
            }.buttonStyle(.borderless).padding(8)
        }
    }
}

struct ProfileEditor: View {
    @ObservedObject var model: AppModel
    @Binding var profile: Profile
    @State private var showLog = false

    var issues: [UUID: [String]] { Validation.issues(profile) }
    var live: Bool { model.applied?.id == profile.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                ethernetPanel.padding([.horizontal, .top])
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12)], spacing: 12) {
                    ForEach(Array($profile.adapters.enumerated()), id: \.element.id) { i, $a in
                        AdapterCard(model: model, adapter: $a, index: i, iface: live ? model.ifaceName(i) : nil,
                                    stats: live ? model.ifaceName(i).flatMap { model.stats[$0] } : nil,
                                    errors: issues[a.id] ?? [],
                                    onAutofill: { profile.autofillIPs(after: i) })
                    }
                }.padding()
                Toggle("Привязать мультикаст sACN (239.255.0.0/16) к адаптеру №1", isOn: $profile.bindMulticastToFirst)
                    .padding(.horizontal)
            }
            Divider()
            DisclosureGroup("Журнал команд и событий сторожа", isExpanded: $showLog) {
                ScrollViewReader { r in
                    ScrollView {
                        Text(model.log.joined(separator: "\n")).font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).id("end")
                    }.frame(height: 160).onChange(of: model.log.count) { _ in r.scrollTo("end", anchor: .bottom) }
                }
            }.padding(8)
        }
    }

    @ViewBuilder private var ethernetPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Физический Ethernet", systemImage: "cable.connector")
                .font(PatchTheme.display(12))
            VStack(alignment: .leading, spacing: 8) {
                if live, let port = model.state?.ifaces.physicalEthernet {
                    Label("\(port.name) (\(port.bsdName))", systemImage: "network")
                    Text(ethernetLinkText(port))
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Отсоединить Ethernet", role: .destructive) { model.detachEthernet() }
                        .disabled(model.busy)
                } else {
                    Toggle("Подключить физический Ethernet", isOn: Binding(
                        get: { profile.physicalEthernetEnabled == true },
                        set: {
                            profile.physicalEthernetEnabled = $0
                            model.selectedEthernet = nil
                            if $0 { model.checkEthernetPorts() }
                        }
                    )).disabled(live)
                    if live, profile.physicalEthernetEnabled == true {
                        Text("Повторное подключение Ethernet доступно при следующем запуске.")
                            .font(PatchTheme.text(11)).foregroundStyle(.secondary)
                    }
                    if !live, profile.physicalEthernetEnabled == true {
                        Picker("Проводной порт", selection: Binding(
                            get: { model.selectedEthernet?.registryID },
                            set: { id in
                                model.selectedEthernet = model.ethernetPorts.first { $0.registryID == id }
                                if id != nil { model.checkEthernetPorts() }
                            }
                        )) {
                            Text("Выберите адаптер").tag(nil as UInt64?)
                            ForEach(model.ethernetPorts) { port in
                                let availability = model.ethernetRejections[port.id] == nil ? "" : " · Недоступен"
                                Text("\(port.name) (\(port.bsdName)) · \(ethernetLinkText(port))\(availability)")
                                    .tag(Optional(port.registryID))
                            }
                        }
                        Button("Проверить доступность портов") { model.checkEthernetPorts() }
                        if let port = model.selectedEthernet, let reason = model.ethernetRejections[port.id] {
                            Label(reason, systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if model.ethernetPorts.isEmpty {
                            Label("Проводной адаптер не найден", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                        }
                        Text("L2-трафик будет виден в подключённом сегменте. Выбор подтверждается при запуске.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .patchCard()
        .disabled(model.busy || (model.isConnected && !live))
    }

    private func ethernetLinkText(_ port: PhysicalEthernet) -> String {
        guard model.ethernetPorts.contains(where: { $0.id == port.id }) else { return "Устройство отключено" }
        switch model.ethernetLinks[port.id] {
        case .active: return "Кабель подключён"
        case .inactive: return "Нет линка"
        case .unknown, nil: return "Линк неизвестен"
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Название профиля", text: $profile.name).textFieldStyle(.roundedBorder).font(PatchTheme.display(14))
                Picker("Адаптеров", selection: Binding(get: { profile.adapters.count }, set: { profile.setCount($0) })) {
                    ForEach(2...5, id: \.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented).frame(width: 220).disabled(live)
                    .help(live ? "Разомкните патчкорд, чтобы изменить число адаптеров" : "Число адаптеров")
            }
            TopologyView(profile: profile, live: live, ifaces: (0..<profile.adapters.count).map { live ? model.ifaceName($0) : nil },
                         traffic: model.trafficActive, bridged: live ? model.state?.ifaces.bridge != nil : profile.physicalEthernetEnabled == true)
            HStack {
                actionButtons
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                PatchStatus(title: live ? "Подключён" : "Разомкнут",
                            systemImage: live ? "checkmark.circle" : "cable.connector")
            }
            if let m = model.message {
                Label(m, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).font(PatchTheme.text(12))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding()
    }

    @ViewBuilder var actionButtons: some View {
        let blocked = !issues.isEmpty || model.busy || (model.isConnected && !live)
        if live && model.isDirty {
            Button("Применить изменения") { model.connectOrApply() }.buttonStyle(PatchPrimaryButtonStyle()).disabled(blocked)
            Button("Разомкнуть патчкорд") { model.disconnect() }
        } else if live {
            Button(role: .destructive) { model.disconnect() } label: {
                Label("Разомкнуть патчкорд", systemImage: "stop.circle")
            }.buttonStyle(.bordered).disabled(model.busy)
        } else {
            Button("Подключить виртуальный патчкорд") { model.connectOrApply() }.buttonStyle(PatchPrimaryButtonStyle()).disabled(blocked)
            if model.isConnected { Text("Активен другой профиль").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Схема: 2 порта соединены напрямую, 3–5 — общей шиной (разветвитель).
struct TopologyView: View {
    let profile: Profile
    let live: Bool
    let ifaces: [String?]
    let traffic: Bool
    let bridged: Bool

    var body: some View {
        let n = profile.adapters.count
        let color: Color = live ? (traffic ? .green : .blue) : .gray
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(0..<n, id: \.self) { i in
                    VStack(spacing: 2) {
                        Text(profile.adapters[i].label.isEmpty ? "Узел \(i + 1)" : profile.adapters[i].label)
                            .font(.callout.bold()).lineLimit(1)
                        Text(ifaces[i] ?? "feth (авто)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        Text(profile.adapters[i].ip).font(.caption2).foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 6, height: 16)
                    }
                    .padding(8).frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 1.5))
                }
            }
            ZStack {
                Capsule().fill(color).frame(height: 6)
                if n > 2 || bridged {
                    Text("L2-хаб (bridge)").font(.caption2).padding(.horizontal, 6).background(Color(nsColor: .windowBackgroundColor))
                }
            }.animation(.easeInOut(duration: 0.4), value: traffic)
        }
    }
}

struct AdapterCard: View {
    @ObservedObject var model: AppModel
    @Binding var adapter: AdapterConfig
    let index: Int
    let iface: String?
    let stats: IfStats?
    let errors: [String]
    let onAutofill: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("№\(index + 1)").font(PatchTheme.display(12))
                TextField("Роль (например, GrandMA2 (Wine))", text: $adapter.label).textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("→").foregroundStyle(.secondary)
                Text(iface ?? "feth (авто)").font(.system(.body, design: .monospaced).bold())
                Spacer()
                if let iface {
                    Button("Копировать \(iface)") { model.copyToClipboard(iface) }
                }
                Button("Копировать IP") { model.copyToClipboard(adapter.ip) }
            }.buttonStyle(.bordered).controlSize(.small)
            field("IPv4") {
                TextField("2.0.0.1", text: $adapter.ip).textFieldStyle(.roundedBorder)
                Button("По порядку") { onAutofill() }.help("Заполнить следующие адаптеры по порядку")
            }
            field("Маска") {
                TextField("255.0.0.0 или /8", text: $adapter.mask).textFieldStyle(.roundedBorder)
                Menu("/") { ForEach([8, 16, 24], id: \.self) { p in
                    Button("/\(p)") { adapter.mask = Validation.normalizeMask("\(p)") ?? adapter.mask }
                } }.frame(width: 50)
            }
            field("Broadcast") {
                if adapter.manualBroadcast {
                    TextField("broadcast", text: $adapter.broadcast).textFieldStyle(.roundedBorder)
                } else {
                    Text(adapter.effectiveBroadcast.isEmpty ? "—" : adapter.effectiveBroadcast).frame(maxWidth: .infinity, alignment: .leading)
                }
                Toggle("вручную", isOn: Binding(get: { adapter.manualBroadcast }, set: { on in
                    if on && adapter.broadcast.isEmpty { adapter.broadcast = adapter.effectiveBroadcast }
                    adapter.manualBroadcast = on
                })).toggleStyle(.checkbox)
            }
            field("MTU") {
                TextField("1500", value: $adapter.mtu, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 90)
                Spacer()
            }
            field("MAC") {
                TextField("авто", text: $adapter.mac).textFieldStyle(.roundedBorder)
                Button { adapter.mac = Validation.randomMAC() } label: { Image(systemName: "dice") }.help("Сгенерировать локальный MAC")
            }
            if let s = stats {
                Divider()
                HStack {
                    Circle().fill(s.running ? Color.green : Color.red).frame(width: 8, height: 8)
                    Text(s.running ? "active" : "inactive").font(.caption)
                    Spacer()
                    Text("RX \(s.rxPackets) пак. / \(bytes(s.rxBytes))   TX \(s.txPackets) пак. / \(bytes(s.txBytes))")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            ForEach(errors, id: \.self) {
                Label($0, systemImage: "exclamationmark.triangle").font(PatchTheme.text(11)).foregroundStyle(.red)
            }
        }
        .patchCard()
    }

    func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack { Text(title).frame(width: 70, alignment: .leading).foregroundStyle(.secondary); content() }
    }

    func bytes(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .binary) }
}
