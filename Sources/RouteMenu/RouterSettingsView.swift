import SwiftUI

@MainActor private final class RouterSettingsForm: ObservableObject {
    @Published var draft: RouterProfile
    @Published var finding = false
    @Published var message: String?
    @Published var failed = false
    @Published var advanced = false

    init(model: Workflow) {
        draft = model.profile
        message = draft.endpoint.host.isEmpty ? model.error : nil
    }
}

struct RouterSettingsView: View {
    @ObservedObject var model: Workflow
    @StateObject private var form: RouterSettingsForm

    init(model: Workflow) {
        self.model = model
        _form = StateObject(wrappedValue: RouterSettingsForm(model: model))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Настройки роутера").font(.title2.bold()).padding()
            Divider()
            Form {
                Section("Подключение по SSH") {
                    TextField("Хост или SSH-псевдоним", text: $form.draft.endpoint.host, prompt: Text("home-router"))
                    Text("Введите адрес роутера или псевдоним из ~/.ssh/config. Для записи «Host home-router» укажите home-router.")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    TextField("Пользователь", text: $form.draft.endpoint.user, prompt: Text("Из SSH config"))
                    TextField("Порт", text: $form.draft.endpoint.port, prompt: Text("Из SSH config"))
                    Text("Пустые поля используют пользователя и порт из настроек OpenSSH.").font(.caption).foregroundStyle(.secondary)
                    Text("При входе по паролю RouteMenu запросит его при подключении. Для входа по ключу OpenSSH использует SSH-агент или файл ключа. Путь к файлу можно задать через IdentityFile.").font(.callout)
                    Text("Перед первым входом подключитесь через SSH в Терминале и сверьте отпечаток ключа хоста. Так вы подтвердите подлинность роутера.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Службы и файлы") {
                    TextField("Каталог конфигурации", text: $form.draft.layout.etcDirectory)
                    Button {
                        form.finding = true
                        form.message = nil
                        Task {
                            defer { form.finding = false }
                            do {
                                form.draft.layout = try await model.discover(form.draft)
                                let found = [(form.draft.layout.kvasEnabled, "kvas"), (form.draft.layout.nfqwsEnabled, "nfqws")]
                                    .filter { $0.0 }.map { $0.1 }.joined(separator: ", ")
                                form.failed = false
                                form.message = found.isEmpty ? "Службы не найдены. Проверьте каталог или укажите пути вручную."
                                    : "Обнаружены службы: " + found + ". Проверьте пути перед сохранением."
                                form.advanced = true
                            } catch { form.failed = true; form.message = error.localizedDescription }
                        }
                    } label: { Label("Найти службы и файлы по SSH", systemImage: "magnifyingglass") }
                    .disabled(form.draft.endpoint.host.isEmpty)
                    Toggle("kvas", isOn: $form.draft.layout.kvasEnabled)
                    Toggle("nfqws", isOn: $form.draft.layout.nfqwsEnabled)
                    DisclosureGroup("Пути и параметры служб", isExpanded: $form.advanced) {
                        Text("Относительные пути отсчитываются от каталога конфигурации.").font(.caption).foregroundStyle(.secondary)
                        if form.draft.layout.kvasEnabled {
                            TextField("Список kvas", text: $form.draft.layout.kvasList)
                            TextField("Правила dnsmasq", text: $form.draft.layout.kvasGenerated)
                            TextField("Дополнительный конфиг DNS", text: $form.draft.layout.kvasDNSConfig)
                            TextField("Init-скрипт kvas", text: $form.draft.layout.kvasInit)
                            TextField("Init-скрипт dnsmasq", text: $form.draft.layout.dnsmasqInit)
                            TextField("Обновитель kvas (полный путь)", text: $form.draft.layout.kvasUpdate)
                            TextField("Набор ipset", text: $form.draft.layout.kvasIPSet)
                            TextField("Сервер DNS (адрес#порт)", text: $form.draft.layout.kvasDNSServer)
                        }
                        if form.draft.layout.nfqwsEnabled {
                            TextField("Каталог nfqws", text: $form.draft.layout.nfqwsDirectory)
                            TextField("Подкаталог включений", text: $form.draft.layout.includeDirectory)
                            TextField("Подкаталог исключений", text: $form.draft.layout.excludeDirectory)
                            TextField("Init-скрипт nfqws", text: $form.draft.layout.nfqwsInit)
                            TextField("PID-файл (полный путь)", text: $form.draft.layout.nfqwsPID)
                        }
                    }
                }
            }.formStyle(.grouped).disabled(form.finding)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if form.finding {
                    HStack { ProgressView().controlSize(.small); Text("Поиск по SSH…") }
                } else if let message = form.message {
                    Label(message, systemImage: form.failed ? "exclamationmark.triangle" : "info.circle")
                        .textSelection(.enabled).font(.callout)
                }
                HStack {
                    Spacer()
                    Button("Отмена") { model.showsSettings = false }.keyboardShortcut(.cancelAction)
                    Button("Сохранить и подключиться") {
                        do {
                            try model.configure(form.draft)
                            Task { await model.connect() }
                        } catch { form.failed = true; form.message = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                }.disabled(form.finding)
            }.padding()
        }.frame(width: 520, height: 525)
            .interactiveDismissDisabled(form.finding)
    }
}
