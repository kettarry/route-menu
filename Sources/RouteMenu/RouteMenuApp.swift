import SwiftUI

struct RoutePanel: View {
    @ObservedObject var model: Workflow
    @StateObject private var ruleBrowser = RuleBrowser()
    @FocusState private var editing: Bool
    @Environment(\.colorScheme) private var scheme
    private var tint: Color { scheme == .dark ? Color(red: 0.60, green: 0.77, blue: 1) : Color(red: 0.13, green: 0.34, blue: 0.68) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text("RouteMenu")
                    Image(systemName: "chevron.right").font(.caption2)
                    Text(model.section.rawValue)
                }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 30).frame(height: 52)
                Divider()
                if model.section == .add {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Состояние роутера").font(.headline).accessibilityAddTraits(.isHeader)
                                Spacer()
                                if model.online, let time = model.measuredAt {
                                    Text("Обновлено в " + time.formatted(date: .omitted, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            RouterDashboard(model: model)
                            if !model.targets.isEmpty {
                                Text("Проверка ссылки").font(.headline).padding(.top, 4)
                                VStack(alignment: .leading, spacing: 12) { addContent }
                                    .padding(16).routeCard()
                            } else {
                                if let busy = model.busy {
                                    HStack { ProgressView().controlSize(.small); Text(busy) }
                                } else if let error = model.error {
                                    warning(error)
                                }
                                Button("Настроить службы…") { model.showsSettings = true }
                                    .disabled(model.busy != nil)
                            }
                        }.padding(.horizontal, 30).padding(.vertical, 22)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        ActiveRulesView(model: model, browser: ruleBrowser)
                            .padding(16).routeCard()
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 30).padding(.vertical, 22)
                }
                Divider()
                HStack {
                    Image(systemName: "clock")
                    Text(model.rulesReadAt.map { "Снимок правил · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "Снимок правил ещё не прочитан")
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 30).frame(height: 35)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(scheme == .dark ? Color(red: 0.08, green: 0.13, blue: 0.22) : Color(red: 0.97, green: 0.98, blue: 1))
        }.tint(tint)
        .sheet(isPresented: $model.showsSettings) { RouterSettingsView(model: model) }
        .onAppear { editing = model.section == .add }
        .onChange(of: model.section) { editing = $0 == .add }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 36, height: 36)
                Text("RouteMenu").font(.title2.bold())
            }.padding(.leading, 7).padding(.top, 54).padding(.bottom, 25)
            ForEach(PanelSection.allCases, id: \.self) { section in
                Button {
                    Task { await model.selectSection(section) }
                } label: {
                    HStack {
                        Image(systemName: section == .add ? "house" : "list.bullet.rectangle").frame(width: 20)
                        Text(section.rawValue).fontWeight(.semibold)
                        Spacer()
                    }.padding(.horizontal, 12).frame(height: 37)
                        .background(model.section == section ? Color.white.opacity(0.15) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.busy != nil)
                    .accessibilityAddTraits(model.section == section ? .isSelected : [])
            }
            Spacer()
            Divider().overlay(.white.opacity(0.25))
            Button("Настройки роутера…") { model.showsSettings = true }
                .buttonStyle(.plain).disabled(model.busy != nil)
            Text(model.profile.endpoint.host.isEmpty ? "Роутер не настроен" : model.profile.endpoint.label).font(.body.monospaced().bold()).padding(.top, 10)
            Label(model.online ? "SSH подключён" : "SSH отключён",
                  systemImage: model.online ? "link" : "link.badge.plus")
                .font(.caption)
            Button(model.online ? "Подключиться заново…" : "Подключиться") {
                Task { await model.connect(force: model.online) }
            }.controlSize(.small).disabled(model.busy != nil)
                .environment(\.colorScheme, .dark).padding(.top, 3)
        }.padding(.horizontal, 14).padding(.bottom, 20).frame(width: 198)
            .foregroundStyle(.white).background(Color(red: 0.10, green: 0.18, blue: 0.31))
    }

    @ViewBuilder private var addContent: some View {
        Text("Ссылка или домен").font(.callout.weight(.semibold))
        HStack {
            TextField("Например, media.example.org", text: $model.input)
                .textFieldStyle(.roundedBorder).focused($editing)
                .accessibilityLabel("Ссылка или домен")
                .onSubmit { if model.online { Task { await model.inspect() } } }
            Button("Вставить") {
                if let value = NSPasteboard.general.string(forType: .string) { model.input = value }
            }
            if model.online {
                Button("Проверить") { Task { await model.inspect() } }
                    .buttonStyle(.borderedProminent).disabled(model.input.isEmpty)
            } else {
                Button("Подключиться") { Task { await model.connect() } }.buttonStyle(.borderedProminent)
            }
        }.controlSize(.large).disabled(model.busy != nil)
        if let busy = model.busy {
            HStack { ProgressView().controlSize(.small); Text(busy).font(.callout) }
        } else {
            if let error = model.error { warning(error) }
            if model.catalogFailed {
                HStack {
                    Button("Повторить поиск") { Task { await model.continueLookup() } }
                    Button("Только этот домен") { model.manual() }
                }
            } else {
                switch model.step {
                case .input: EmptyView()
                case .existing:
                    Divider()
                    warning("Для \(model.host) уже действуют или сохранены правила.")
                    ScrollView { VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.hits, id: \.self) { Text($0).font(.callout) }
                    }.frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: min(CGFloat(model.hits.count) * 24 + 4, 105))
                    HStack {
                        Button("Оставить как есть") { model.input = ""; model.resetResult() }
                        Spacer()
                        Button("Выбрать правила…") { Task { await model.continueLookup() } }.buttonStyle(.borderedProminent)
                    }
                case .results: results
                case .saved:
                    Label(model.saved, systemImage: "checkmark.circle.fill").foregroundStyle(tint)
                    Button("Проверить другую ссылку") { model.input = ""; editing = true }
                }
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label { Text(text).font(.callout).textSelection(.enabled) } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var results: some View {
        Divider()
        Group {
            VStack(alignment: .leading, spacing: 10) {
                if model.matches.isEmpty {
                    Text(model.notice?.contains("по вашему выбору") == true ? "Один домен" : "Совпадений по доменам в каталоге нет").font(.headline)
                    Text(model.host).font(.callout.monospaced())
                } else {
                    Picker("Набор v2fly", selection: $model.serviceID) {
                        ForEach(model.matches) { match in Text("\(match.id) · \(match.rules.count)").tag(match.id) }
                        Divider()
                        Text("Только \(model.host)").tag("")
                    }
                    if let p = model.preview, !model.serviceID.isEmpty {
                        Text("Других доменных имён в наборе: \(p.extraHosts).").font(.callout)
                    }
                }
                if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                Text("Куда добавить").font(.subheadline.weight(.semibold))
                Picker("Куда добавить", selection: $model.target) {
                    ForEach(model.targets, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if model.target == .kvas {
                    Toggle("Применять wildcard также к точным именам", isOn: $model.wildcard)
                    if model.preview?.additions.isEmpty == false {
                        Text("Маска kvas на этом роутере может совпасть и с частью другого имени. Например, *music.test также охватит notmusic.test.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let p = model.preview, p.widened > 0, !model.serviceID.isEmpty {
                        Text("Точных правил, которые получат маску: \(p.widened).").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(model.displayPath(model.target.destination(group: model.serviceID.isEmpty ? nil : model.serviceID)))
                    .font(.caption.monospaced()).textSelection(.enabled)
                if let p = model.preview {
                    if p.willRestart {
                        Text("Для подключения нового списка nfqws кратко перезапустится.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(p.warnings, id: \.self) { warning($0) }
                    if !p.skipped.isEmpty {
                        warning("Точных правил, которые kvas не сможет представить: \(p.skipped.count). \(p.skipped.prefix(3).map(\.host).joined(separator: ", "))")
                    }
                    DisclosureGroup("Будет добавлено правил: \(p.additions.count)", isExpanded: $model.expanded) {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(p.additions, id: \.self) { rule in
                                Text((rule.exact ? "= " : "∗ ") + rule.host).font(.caption.monospaced())
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                    if model.expanded { Text(model.target == .kvas ? "∗ маска установленного kvas" : "∗ домен с поддоменами     = точное имя").font(.caption2).foregroundStyle(.secondary) }
                    if p.additions.isEmpty && p.skipped.isEmpty { Text("Список уже покрывает выбранные правила.").font(.callout) }
                } else {
                    ProgressView("Сопоставление правил…").controlSize(.small)
                }
            }.padding(.trailing, 4).frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack {
            Button("Отмена") {
                model.cancelLinkPreview()
                editing = true
            }
            Spacer()
            Button("Добавить · \(model.preview?.additions.count ?? 0)") {
                Task { await model.save() }
            }.buttonStyle(.borderedProminent).disabled(!model.online || model.preview?.additions.isEmpty != false)
        }
    }
}
