# RouteMenu

[![CI](https://github.com/kettarry/route-menu/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/kettarry/route-menu/actions/workflows/ci.yml)
[![Последний выпуск](https://img.shields.io/github/v/release/kettarry/route-menu?label=release)](https://github.com/kettarry/route-menu/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue)

RouteMenu управляет доменными списками kvas и nfqws на роутере с Entware через SSH. Введите ссылку, чтобы узнать, какие правила уже действуют для домена. Можно добавить отдельный домен или набор доменов сервиса. Перед записью RouteMenu показывает изменения и сохраняет резервную копию затронутых файлов на роутере.

**[Скачать RouteMenu для macOS](https://github.com/kettarry/route-menu/releases/latest)** · Apple Silicon · macOS 13 или новее

![Главное окно RouteMenu с показателями роутера, состоянием служб и полем проверки ссылки](docs/screenshots/dashboard.png)

## Установка и первое подключение

1. Скачайте ZIP-архив RouteMenu из последнего выпуска, распакуйте и перенесите `RouteMenu.app` в папку «Программы». Сборка подписана ad hoc и не прошла нотариализацию Apple. Если macOS блокирует первый запуск, сверьтесь с [инструкцией Apple](https://support.apple.com/ru-ru/102445).
2. Проверьте вход на роутер через SSH в Терминале и сверьте отпечаток ключа хоста.
3. Откройте RouteMenu, укажите хост или SSH-псевдоним и нажмите «Найти службы и файлы по SSH». Проверьте найденные пути и выберите «Сохранить и подключиться».

Достаточно одной из двух служб. Для записи через kvas нужен генератор dnsmasq/ipset, для nfqws — файловые hostlist с каталогами групп. Права SSH-пользователя, поддерживаемые операции и восстановление после ошибки описаны в [руководстве](docs/usage.md).

## Действующие правила

В разделе «Правила» можно открыть доменный список или найти домен сразу во всех списках.

![Раздел «Правила» со списками доменных правил на роутере](docs/screenshots/rules.png)

## Обновления

Начиная с 0.3.0, RouteMenu проверяет стабильные выпуски раз в сутки, пока приложение работает. Чтобы запустить проверку сразу, выберите «Проверить обновления…» в меню RouteMenu. Там же можно отключить автоматические проверки. При наличии новой версии Sparkle предложит установить её и перезапустить приложение. Подлинность ленты и архива проверяется по встроенному открытому ключу.

Для перехода с 0.2.0 или более ранней версии завершите RouteMenu и один раз замените приложение вручную. Идентификатор приложения сохранён для совместимости с прежними настройками.

## Сборка и тесты

На Mac с Apple Silicon и Xcode 15 или новее либо соответствующими Command Line Tools выполните:

```sh
git clone https://github.com/kettarry/route-menu.git
cd route-menu
Scripts/build-app.sh
open dist/RouteMenu.app
```

Скрипт загружает Sparkle, проверяет SHA-256 и собирает приложение для arm64. Для локальной проверки тестов, сборки и подписи с Command Line Tools выполните `make check-macos`, с полным Xcode — `make check-macos TEST_COMMAND="swift test"`. На GitHub общий CI проверяет workflows, историю на наличие секретов и синтаксис shell-скриптов. Тесты операций записи и восстановления используют временные файлы и имитацию служб.

[Подготовка выпуска](docs/releasing.md) · [История версий](CHANGELOG.md) · [Сообщить об ошибке](https://github.com/kettarry/route-menu/issues)
