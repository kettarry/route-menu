import SwiftUI

struct ActiveRulesView: View {
    @ObservedObject var model: Workflow
    @ObservedObject var browser: RuleBrowser
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selection = model.removal {
                confirmation(selection)
            } else {
                if let message = model.rulesStatus {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary).font(.callout)
                }
                if let message = model.rulesError ?? (!model.online ? model.error : nil) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let snapshot = model.ruleSnapshot {
                    if model.rulesReadOnly {
                        Label(model.showsPreviousRules ? "Снимок до изменения · только просмотр" : "Сохранённый снимок · только просмотр",
                              systemImage: "clock")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    toolbar
                    results(snapshot)
                } else if model.busy == nil {
                    VStack(alignment: .leading, spacing: 10) {
                        if !model.online && model.error == nil {
                            Text("Подключитесь к роутеру, чтобы увидеть его правила.")
                                .foregroundStyle(.secondary)
                        }
                        Button(model.online && !model.rulesReadOnly ? "Загрузить правила" : "Подключиться") {
                            Task {
                                if model.online && !model.rulesReadOnly { await model.refreshRules() }
                                else { await model.connect() }
                            }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            if let busy = model.busy {
                HStack { ProgressView().controlSize(.small); Text(busy).font(.callout) }
            }
        }
        .onAppear { searching = true }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(browser.path == nil ? "Домен или имя списка" : "Поиск в списке", text: $browser.query)
                    .textFieldStyle(.plain).focused($searching).accessibilityLabel("Поиск правил")
                if !browser.query.isEmpty {
                    Button { browser.query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Очистить поиск")
                }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            Picker("Источник", selection: $browser.source) {
                ForEach(RuleSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
            Button {
                Task {
                    if model.online && !model.rulesReadOnly { await model.refreshRules() }
                    else { await model.connect() }
                }
            } label: {
                Label(model.online && !model.rulesReadOnly ? "Обновить" : "Подключиться",
                      systemImage: model.online && !model.rulesReadOnly ? "arrow.clockwise" : "link")
            }
        }
        .disabled(model.busy != nil)
    }

    @ViewBuilder private func results(_ snapshot: RouterSnapshot) -> some View {
        let request = browser.request(snapshot.revision)
        VStack(alignment: .leading, spacing: 8) {
            if request.listsSources {
                Text("Подключённые списки").font(.subheadline.weight(.semibold))
            } else if let file = browser.path {
                HStack(spacing: 5) {
                    Button { browser.open(nil) } label: { Label(browser.backTitle, systemImage: "chevron.left") }
                        .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                    Text(model.displayPath(file)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if let list = snapshot.activeLists.first(where: { $0.path == file }), list.canRemoveWhole {
                        Button("Удалить список…") { model.selectListForRemoval(list) }
                            .controlSize(.small).disabled(model.rulesReadOnly || model.busy != nil)
                    }
                }.font(.callout)
            }
            VStack(alignment: .leading, spacing: 8) {
                if let page = browser.result, page.request == request {
                    if page.total == 0 {
                        VStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                            Text(request.query.isEmpty ? "Список пуст" : "Совпадений нет").font(.headline)
                            Text(request.query.isEmpty ? "Выберите другой источник." : "Измените запрос или источник.")
                                .font(.callout).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        HStack(spacing: 10) {
                            Text(request.listsSources ? "Файл списка" : "Правило")
                            Spacer()
                            Text("Источник").frame(width: 65, alignment: .leading)
                            Text(request.listsSources ? "Записей" : "Строка").frame(width: 55, alignment: .trailing)
                            Color.clear.frame(width: 26, height: 1)
                        }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(6).background(Color.accentColor.opacity(0.08))
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(page.sources) { source in
                                    Button { browser.open(source.path) } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: source.path == "hosts.list" ? "network" : "list.bullet.indent")
                                                .foregroundStyle(.tint).frame(width: 20)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(model.displayPath(source.path)).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                                                Text(source.roleDescription).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Text(source.path == "hosts.list" ? "kvas" : "nfqws").frame(width: 65, alignment: .leading)
                                            Text(source.count.formatted()).frame(width: 55, alignment: .trailing).foregroundStyle(.secondary).monospacedDigit()
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).frame(width: 26)
                                        }.contentShape(Rectangle()).padding(.vertical, 7)
                                    }.buttonStyle(.plain).help(model.displayPath(source.path))
                                    Divider()
                                }
                                ForEach(page.rules) { rule in
                                    ruleRow(rule)
                                    Divider()
                                }
                            }.padding(.trailing, 5)
                        }.id(request)
                    }
                    HStack(spacing: 8) {
                        if page.total > 0 {
                            let start = page.number * RulePage.size + 1
                            Text(page.pageCount > 1
                                 ? "\(start)–\(min(start + RulePage.size - 1, page.total)) из \(page.total)"
                                 : (request.listsSources ? "Всего списков — \(page.total)" : "Найдено записей — \(page.total)"))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if page.pageCount > 1 {
                            Button { browser.page = page.number - 1 } label: { Image(systemName: "chevron.left") }
                                .disabled(page.number == 0).accessibilityLabel("Предыдущая страница")
                            Button { browser.page = page.number + 1 } label: { Image(systemName: "chevron.right") }
                                .disabled(page.number + 1 >= page.pageCount).accessibilityLabel("Следующая страница")
                        }
                        Spacer()
                    }.controlSize(.small)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.busy != nil)
        .task(id: request) {
            if let path = browser.path, !snapshot.activeLists.contains(where: { $0.path == path }) {
                browser.open(nil)
            } else {
                await browser.load(snapshot, for: request, layout: model.profile.layout)
            }
        }
    }

    private func ruleRow(_ rule: ActiveRule) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.pattern).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle).help(rule.pattern)
                if browser.path == nil {
                    Button { browser.open(rule.path) } label: {
                        Text("\(rule.roleDescription) · \(model.displayPath(rule.path))").lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.borderless).font(.caption).help("Открыть список \(model.displayPath(rule.path))")
                } else {
                    Text(rule.roleDescription).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(rule.path == "hosts.list" ? "kvas" : "nfqws").frame(width: 65, alignment: .leading)
            Text(rule.lineNumber.formatted()).monospacedDigit().frame(width: 55, alignment: .trailing)
            if rule.canRemove {
                Button { model.selectRule(rule) } label: { Image(systemName: "trash").frame(width: 26, height: 26) }
                    .buttonStyle(.borderless).disabled(model.rulesReadOnly).help("Удалить запись из \(model.displayPath(rule.path))")
                    .accessibilityLabel("Удалить \(rule.pattern) из \(model.displayPath(rule.path))")
            } else {
                Image(systemName: "eye").foregroundStyle(.secondary).frame(width: 26, height: 26)
                    .help("Для этого формата доступен просмотр").accessibilityLabel("Только просмотр")
            }
        }.padding(.vertical, 6)
    }

    @ViewBuilder private func confirmation(_ selection: RemovalSelection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch selection {
            case .rule(let rule):
                Text("Удалить правило?").font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    Text(rule.pattern).font(.title3.weight(.semibold)).textSelection(.enabled)
                    Text("\(rule.roleDescription) · строка \(rule.lineNumber)").font(.callout)
                    Text(model.displayPath(rule.path)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text(rule.path == "hosts.list" ? "RouteMenu удалит эту строку и обновит kvas."
                     : "RouteMenu удалит эту строку и перезапустит nfqws. Обработка трафика ненадолго прервётся.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if rule.autoLearned {
                    Text("nfqws может снова добавить этот домен в автоматический список.").font(.callout).foregroundStyle(.secondary)
                }
                actions(rule.path == "hosts.list" ? "Удалить и обновить kvas" : "Удалить и перезапустить nfqws")
            case .list(let list):
                Text("Удалить список целиком?").font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    Text(list.name).font(.title3.weight(.semibold))
                    Text("\(list.roleDescription) · записей в файле — \(list.count)").font(.callout)
                    Text(model.displayPath(list.path)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text("RouteMenu сохранит резервную копию, удалит файл со всеми его записями и перезапустит nfqws.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                actions("Удалить список и перезапустить nfqws")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(_ title: String) -> some View {
        HStack {
            Button("Отмена") { model.cancelRemoval() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button(title, role: .destructive) { Task { await model.removeSelection() } }
                .buttonStyle(.borderedProminent).tint(.red)
        }
    }
}
