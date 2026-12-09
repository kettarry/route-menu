import SwiftUI

extension View {
    func routeCard() -> some View {
        self.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.25)))
    }
}

struct RouterDashboard: View {
    @ObservedObject var model: Workflow
    private var sample: RouterHealth? { model.online ? model.health : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    metric("Загрузка CPU", percent: sample?.cpuPercent)
                    Divider()
                    metric("Занято RAM", percent: memoryPercent, detail: memoryText)
                    Divider()
                    VStack(alignment: .leading, spacing: 5) {
                        caption("Интернет с роутера")
                        Label(internetText, systemImage: "globe").font(.title3.bold())
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15)
                        .help("Доступность внешних адресов по ICMP с самого роутера.")
                }.fixedSize(horizontal: false, vertical: true)
            }.routeCard()
            if model.profile.layout.kvasEnabled || model.profile.layout.nfqwsEnabled {
                Text("Службы").font(.subheadline.weight(.semibold)).padding(.top, 8)
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 0) {
                    if model.profile.layout.kvasEnabled { serviceRow(.kvas) }
                    if model.profile.layout.kvasEnabled && model.profile.layout.nfqwsEnabled {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                    if model.profile.layout.nfqwsEnabled { serviceRow(.nfqws) }
                }.padding(.horizontal, 15).frame(maxWidth: .infinity).routeCard()
            }
            if let error = model.healthError {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).textSelection(.enabled)
            }
            if let message = model.restartMessage {
                Text(message).font(.callout).textSelection(.enabled)
            }
        }
        .alert("Перезапустить " + (model.restartConfirmation?.rawValue ?? "") + "?",
               isPresented: Binding(get: { model.restartConfirmation != nil }, set: { if !$0 { model.restartConfirmation = nil } }),
               presenting: model.restartConfirmation) { service in
            Button("Отмена", role: .cancel) {}
            Button("Перезапустить") { Task { await model.restart(service) } }
        } message: { service in
            Text(service == .kvas
                 ? "kvas повторно применит сетевые правила. Доступ в интернет и SSH могут ненадолго прерваться."
                 : "Обработка трафика службой nfqws может ненадолго прерваться.")
        }
    }

    private var memoryPercent: Int? {
        guard let used = sample?.usedMemoryKiB, let total = sample?.totalMemoryKiB, total > 0 else { return nil }
        return Int((100 * Double(used) / Double(total)).rounded())
    }

    private var memoryText: String? {
        guard let used = sample?.usedMemoryKiB, let total = sample?.totalMemoryKiB else { return nil }
        return "\(used / 1024) из \(total / 1024) МиБ"
    }

    private var internetText: String {
        switch sample?.internet {
        case .reachable: return "Доступен"
        case .unreachable: return "Нет ответа"
        default: return "Нет данных"
        }
    }

    private func caption(_ title: String) -> some View {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
    }

    private func metric(_ title: String, percent: Int?, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            caption(title)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(percent.map { "\($0) %" } ?? "—").font(.title2.bold())
                    Spacer(minLength: 4)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(percent.map { "\($0) %" } ?? "—").font(.headline)
                    if let detail { Text(detail).font(.caption2) }
                }
            }.monospacedDigit()
            GeometryReader { proxy in
                Capsule().fill(Color.secondary.opacity(0.14))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.tint).frame(width: proxy.size.width * CGFloat(percent ?? 0) / 100)
                    }
            }.frame(height: 4).accessibilityHidden(true)
        }.padding(.horizontal, 15).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private func serviceRow(_ service: RouterService) -> some View {
        let status: String
        if model.restarting == service { status = "Перезапуск…" }
        else {
            switch sample?.status(service) {
            case .running: status = "Работает"
            case .stopped: status = "Остановлен"
            default: status = "Нет данных"
            }
        }
        return GridRow {
            Text(service.rawValue).font(.body.monospaced().weight(.medium))
                .frame(minWidth: 75, alignment: .leading)
            HStack(spacing: 7) {
                Circle().fill(sample?.status(service) == .running ? Color.green : Color.secondary)
                    .frame(width: 7, height: 7).accessibilityHidden(true)
                Text(status)
            }.font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Перезапустить…") { model.restartConfirmation = service }
                .controlSize(.regular).accessibilityLabel("Перезапустить " + service.rawValue)
                .disabled(!model.online || model.busy != nil)
        }.padding(.vertical, 8)
    }
}
