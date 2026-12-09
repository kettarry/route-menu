# Выпуск RouteMenu

1. Обновите `CFBundleShortVersionString` в `Packaging/Info.plist` и увеличьте целый номер `CFBundleVersion`. Sparkle сравнивает номера сборок. Опишите изменения в `CHANGELOG.md` и дождитесь прохождения CI.
2. На Mac с Apple Silicon выполните локальную проверку `make check-macos` (с полным Xcode — `make check-macos TEST_COMMAND="swift test"`), затем запустите `Scripts/build-release.sh` из чистого checkout коммита выпуска. Скрипт соберёт приложение для Apple Silicon, проверит подпись пакета, упакует его в ZIP и проверит обе подписи Ed25519 и требование arm64 в ленте Sparkle. Файлы появятся в `dist/releases/v<версия>/`.
3. Проверьте запуск распакованного приложения. Начиная со второго публичного выпуска проверьте переход с предыдущей сборки на тестовом Mac и сохранение настроек после перезапуска.
4. Создайте черновик GitHub Release с тегом `v<версия>` на проверенном коммите. Добавьте описание из changelog и два файла одной сборки — ZIP и `appcast.xml`. После загрузки обоих файлов опубликуйте стабильный выпуск как Latest. URL архива в ленте включает тег. Клиенты получают ленту из `releases/latest/download/appcast.xml`.

Закрытый ключ Sparkle находится в Связке ключей издателя под учётной записью `io.gitlab.f0wk3s.routemenu`. Скрипт сверяет открытую часть с `SUPublicEDKey` приложения. Для переноса выпуска на другой Mac восстановите тот же ключ из защищённой резервной копии. [Документация Sparkle](https://sparkle-project.org/documentation/publishing/)
