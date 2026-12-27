# Разработка Oksana VPN Client

Flutter-проект находится в `app/`. Нативные каталоги `app/android`, `app/macos`, `app/windows` должны лежать рядом с `app/pubspec.yaml`: это стандарт Flutter, отдельный вложенный `platforms/` не поддерживается без нестандартной сборки.

Из корня репозитория:

```sh
cd app
flutter pub get
flutter devices
```

### macOS (Apple Silicon)

Установите Flutter 3.47.9 (версия CI), Xcode и Homebrew Xray с geodata (`brew install xray`).

Из `app/`:

```sh
flutter run -d macos
```

После переноса старые локальные сборки и кэши в `build/` не удаляются. Новые Flutter-сборки создаются в `app/build/`; готовые release-образы и установщики сохраняются в корневом `build/release/`. `--package-only` сначала ищет новую сборку в `app/build/`, а при её отсутствии может упаковать прежнюю `build/macos/.../Oksana VPN Client.app` после проверки версии.

Для Sparkle-enabled релизов `OKSANA_BUILD_UPDATE_DMG=1 bash scripts/build-macos.sh` также создаёт проверенные `macos-download.json` и подписанный `macos-appcast.xml` в `build/release/`. Для подписи используется отдельный ключ в локальной Keychain; сборку на другом Mac без этого ключа не выдавайте за автоматически обновляемый релиз. Подробнее: [публикация платформенных релизов](independent-platform-releases.md#sparkle-publication-from-the-mac).

Результат сборки: `app/build/macos/Build/Products/Release/Oksana VPN Client.app` (для release; `Debug` для dev). При установке новой версии не оставляйте рядом старую `oksana_vpn_desktop.app` или `Oksana VPN.app`: Bundle ID не изменился, и две копии могут конфликтовать при открытии входа через Telegram.

Xcode включает Xray, geodata и helper в приложение. Для нестандартных расположений задайте `XRAY_EXECUTABLE` и `XRAY_ASSET_DIR`; для локального proxy runtime также доступен Dart define `XRAY_EXECUTABLE`. Helper API сейчас v4, с проверяемым манифестом пакета. После изменения Swift/helper нужен полный перезапуск сборки, не Hot Reload. При необходимости клиент предложит штатное системное обновление helper. Не заменяйте установленный root helper вручную.

Из корня репозитория:

```sh
bash scripts/build-macos.sh
OKSANA_BUILD_UPDATE_DMG=1 bash scripts/build-macos.sh
# Если Release .app уже собран, повторно собрать только DMG:
bash scripts/build-macos.sh --package-only
```

Приватная ad-hoc сборка не нотарифицирована и требует отдельного доверия к дистрибутиву; для публичной установки нужна нормальная подписанная/нотарифицированная сборка. Для доверенного локального файла, если это необходимо, получатель может снять quarantine вручную, указав фактический путь к `.app`. Перед выходом отключите VPN: LaunchDaemon и туннель могут остаться активными после закрытия UI. [Архитектура macOS TUN](macos-tunnel.md).

### Windows x64

Установите Flutter, Visual Studio 2022 с **Desktop development with C++** и **C++ ATL for x64/x86**, включите Developer Mode для symlinks. VS Code сам по себе этих инструментов не содержит.

Из корня репозитория:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\run-windows.ps1
.\scripts\build-windows.ps1 -Architecture x64
.\scripts\build-windows.ps1 -Architecture x64 -Installer
```

Скрипты получают и проверяют Xray/Wintun; Flutter ищется в PATH, `FLUTTER_ROOT` или `../flutter`. Результаты релиза в `build/release/` (ZIP; EXE через Inno Setup 6). Для обновлений требуется подпись установщика. Если CMake сообщает о несовместимом предыдущем генераторе, `flutter clean` один раз; обычные проверки не требуют очистки. TUN использует отдельный фиксированный helper с UAC; перед выходом из приложения отключите VPN. Telegram callback открывает `oksanavpn://` через зарегистрированный пользовательский обработчик.

Локальные тестовые ревизии для Windows можно собирать в отдельной рабочей копии с проверенным runtime и сохранять целую portable-сборку в отдельном каталоге с номером локальной ревизии. Не перезаписывайте ранее предоставленные сборки, не меняйте официальный номер версии и не публикуйте такие ревизии без отдельного запроса. Для запуска другой сборки сначала отключите VPN и завершите старый экземпляр через «Выход» в трее: повторный запуск открывает уже работающее окно.

### Android

Flutter 3.47.9 (версия CI), Android SDK 35/36, build-tools 36, NDK 28.2.13676358, CMake 3.22.1, JDK для Gradle 9.5 (например 25). Только при необходимости APK:

Из `app/`:

```sh
flutter run -d <android-device>
flutter build apk --debug
```

APK: `app/build/app/outputs/flutter-apk/app-debug.apk`. Gradle включает проверенные libXray и GeoIP/GeoSite. Release APK подпишите постоянным ключом вне Git. При переходе с debug-подписи на другой ключ Android может потребовать переустановку с потерей данных; не делайте это автоматически.

Для проверки обновлений Android укажите при сборке `--dart-define=OKSANA_UPDATE_MANIFEST_URL=https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/platforms.json`. Отладочная сборка без этого параметра не проверяет канал Android. Для установки следующего официального APK поверх текущего требуется совпадение подписей. Для выпуска используйте штатный процесс GitHub Actions с постоянным ключом. Не распространяйте локальный тестовый APK как официальный.

### Конфигурация сборки

Dart defines: `SUBSCRIPTION_ENDPOINT` (по умолчанию `/app` на connect.oksana1984.ru), `AUTH_API_BASE_URL` (по умолчанию `https://api.oksana1984.ru/api/v1`); `FREE_SUBSCRIPTION_FALLBACK` и `MAIN_SUBSCRIPTION_FALLBACK` — только доверенные HTTPS-адреса Oksana. Для обновлений `OKSANA_UPDATE_MANIFEST_URL` и `OKSANA_UPDATE_WINDOWS_SIGNER_SHA256`. Не помещайте токены или приватные ключи в defines, репозиторий, команды и отчёты.

## Обновления и релизы

Ручная проверка в настройках, автоматическая при запуске/возврате release-клиента (не чаще 12 часов). Без настроенного HTTPS-манифеста обновления не выполняются. Пользователь подтверждает установку; VPN должен быть подтверждённо отключён, без переходных состояний/восстановления. Android проверяет пакет, сертификат и версию APK перед штатной установкой. Windows проверяет подпись издателя, идентичность продукта и полную версию установщика. macOS проверяет DMG и предлагает ручную установку с обычным quarantine. Скрытого обновления и автоматического отключения VPN нет.

GitHub Actions **Build and release Oksana VPN** собирает отдельно Android universal или Windows x64, а macOS ARM64 собирается локально. Ручной запуск с `publish=false` только проверяет артефакт. Версия в `app/pubspec.yaml` — обычная `x.y.z`; номер сборки вычисляется автоматически. Платформы используют `android-vX.Y.Z`, `windows-vX.Y.Z`, `macos-vX.Y.Z`; общий `vX.Y.Z` автоматически становится Latest для самой свежей опубликованной версии и содержит ссылки на актуальные установщики. Подробнее: [независимые релизы](independent-platform-releases.md), [настройка обновлений и подписи](app-updates.md).

## Проверки и архитектура

Запускайте только тесты затронутой функциональности, например:

Из `app/`:

```sh
flutter test --no-pub test/connection_policy_test.dart test/free_subscription_test.dart
flutter test --no-pub test/subscription_cache_integration_test.dart test/subscription_profile_cache_test.dart
flutter test --no-pub test/profile_import_test.dart test/profile_import_integration_test.dart
flutter test --no-pub test/profile_ping_settings_test.dart test/global_dns_settings_screen_test.dart
flutter test --no-pub test/app_update_service_test.dart test/app_update_checker_test.dart
flutter test --no-pub test/kill_switch_settings_screen_test.dart test/system_quick_actions_test.dart
flutter test --no-pub test/android_xray_configuration_test.dart test/application_routing_screen_test.dart test/android_vpn_background_test.dart
flutter test --no-pub test/connected_subscription_management_test.dart test/profile_subscription_card_test.dart
flutter test --no-pub test/xray_core_version_service_test.dart test/settings_capabilities_test.dart test/discard_changes_dialog_test.dart
flutter test --no-pub test/windows_app_proxy_configuration_test.dart test/windows_application_proxy_screen_test.dart
flutter test --no-pub test/brand_header_test.dart test/connection_check_dialog_test.dart test/discard_changes_dialog_test.dart
flutter test --no-pub test/deferred_connection_settings_test.dart test/application_routing_screen_test.dart test/windows_application_proxy_screen_test.dart
flutter test --no-pub test/android_quick_connect_test.dart test/android_quick_connect_home_test.dart test/android_vpn_background_test.dart
```

Для новых функций выполнены целевые Flutter-тесты, проверка synthetic-конфигов `xray run -test`, компиляция Kotlin и проверки Swift. Это не заменяет тест на реально подключённом устройстве: signed upgrade, аппаратный Android, Windows/macOS UI и tray, реальные маршруты/DNS leaks, sleep/wake и recovery после падения требуют отдельных проверок. Не запускайте полный build или тестовый VPN без необходимости.

Дополнительные проверки производительности и асинхронных каналов:

```sh
flutter test --no-pub test/application_catalog_test.dart test/android_quick_connect_home_test.dart test/windows_tun_queue_test.dart test/settings_page_route_test.dart
flutter test --no-pub --dart-define=OKSANA_LIGHT_ANDROID_PAGES=true test/settings_page_route_test.dart
flutter analyze --no-pub --no-fatal-infos
# Из каталога app/android:
./gradlew :app:testDebugUnitTest
# Из app/ после конфигурации Windows:
cmake --build build/windows/x64 --config Release --target oksana_worker_fixture oksana_catalog_fixture
```

Фикстура worker проверяет задержки IPC, обрыв и тайм-аут, доставку ответа через окно и безопасное завершение без реального helper. Android-тест XrayGeodata проверяет обновление и неполную пару, произвольные смешанные базы и очистку сеанса. Для количественных замеров используйте отдельное тестовое приложение/AVD и синтетический профиль. Подробный результат и ограничения: [performance-validation.md](performance-validation.md).

Для изолированной проверки Windows-каталога после конфигурации CMake соберите необязательную цель `oksana_catalog_fixture` (она исключена из сборки и установки приложения): `cmake --build build/windows/x64 --config Release --target oksana_catalog_fixture`, затем `build/windows/x64/tests/Release/oksana_catalog_fixture.exe` из `app/` (замените путь на фактический CMake build directory). Тест проверяет обнаружение собственного процесса, PNG-иконку системного EXE и отклонение сетевого/не-EXE пути; не печатает список приложений и не запускает VPN. Flutter-тест конфигурации вызывает включённый в сборочную среду Xray только в режиме `run -test` на синтетических данных. Реальный трафик Windows per-app, ошибки распознавания процесса, программы после обновления и взаимодействие с DNS требуют отдельного теста на устройстве.

- [Архитектура](architecture.md)
- [macOS TUN](macos-tunnel.md)
- [Kill Switch](kill-switch.md)
- [System quick actions](system-quick-actions.md)
- [Релизы и обновления](app-updates.md)
- [Правила разработки](../AGENTS.md)

Проверки общего заголовка охватывают светлую и тёмную темы, масштабы 100/125/150/200%, размеры и полупрозрачные пиксели сглаженных границ исходного логотипа. Тест диалога IP проверяет одинаковые кнопки, отмену без вызова и подтверждение через имитацию сервиса; проверка приложения Windows включает выравнивание галочек и фильтрацию без изменения маршрутов.

Тест отложенных настроек использует синтетический runtime: сохранение режима, DNS, маршрутизации, SOCKS, политики и адреса проверки не останавливает сеанс; проверка IP и восстановление используют применённые параметры; после ручного переключения питания применяются сохранённые значения. Возврат к исходным настройкам убирает предупреждение, тема меняется сразу. Тесты прокси по приложениям проверяют только реальные отличия конечного режима и списка, в том числе отмену действий и перестановку порядка выбранных.

Проверки Android-плитки используют fake MethodChannel/EventChannel и выбранную синтетическую конфигурацию: подготовка не запускает VPN, просроченный кандидат отклонён, отмена выигрывает гонку подготовки; подтверждённый идентификатор связывает активный сеанс с применёнными параметрами. Компиляция Kotlin и merged manifest проверяют обработчик удержания. 25 декабря 2026 г. Android universal debug 0.2.1, local.1 проверен на изолированном Android 14 API 34 AVD с WHPX и выключенной сетью: запуск гостевого интерфейса, Xray 26.11.9, три режима Per-app Proxy (пустой allowlist не сохраняется; возврат к исходному режиму без диалога), импорт локального синтетического JSON, успешный запуск блокирующего локального Proxy, сохранение TUN без разрыва, короткий тап плитки stop/start TUN без открытия Activity, удержание открывает приложение и сохраняет активное подключение, Back на главном экране сохраняет фоновый TUN, обновление и удаление неактивной подписки без разрыва, отмена удаления активной. Первый синтетический VLESS-профиль получил xray_config; проверка жизненного цикла выполнена с блокирующим конфигом без реального VPN-сервера. Аварий приложения не обнаружено. Реальная передача трафика, другие OS и OEM/ColorOS требуют отдельной проверки на устройстве.


### Проверка меню и автозапуска

В `app/` выполните `flutter test --no-pub test/server_menu_test.dart test/startup_tile_test.dart test/settings_capabilities_test.dart test/android_quick_connect_home_test.dart test/free_subscription_test.dart`. Синтетические профили и подменное хранилище позволяют проверять перестановку, задержки загрузки, работу отдельного источника и отсутствие неявного подключения. Шаг измеряется между центрами однострочных названий. При одинаковом размере окна, масштабе 100% и DPR 1 ожидается около 30 логических пикселей на Windows и macOS, 48 на Android без уменьшения сенсорных целей. Для увеличенного текста проверяйте рост строк; для сенсорной панели — отдельные области кнопок не менее 48 × 48.

После `flutter build windows --debug --no-pub` из `app/` выполните `cmake --build build/windows/x64 --config Debug --target oksana_startup_fixture` и `build/windows/x64/tests/Debug/oksana_startup_fixture.exe`. Тест использует реестр в памяти, включая отказ записи, системный запрет, конфликт владельца, перенос и путь с пробелами и кириллицей. Для проверки реального входа используйте отдельную Windows VM с тестовым пользователем. Включите автозапуск, выберите «Выход» в трее и войдите в систему заново. Должно открыться одно окно без подключения VPN. Проверьте отключение средствами Windows, возврат к настройкам, выключение регистрации, следующий вход и удаление тестовой установки. Закрытие крестиком скрывает окно и не перезапускает процесс.

## Подготовка 0.2.2

Общее Flutter-изменение распространяется на Android, Windows и macOS. Android-каталог приложений теперь поддерживает иконки, множественный выбор, поиск и фильтр выбранных; первое добавление плитки сразу обновляет её состояние. UI восстанавливаемого фонового сеанса не приписывает ему неподтверждённый профиль ни на одной платформе. Linux не является целевой платформой.

macOS TUN показывает метаданные установленного ядра из фиксированного системного пути, если доступен обычный файл; это не подтверждает идентичность процесса с текущим сеансом. Маршрутизация по процессам macOS остаётся отключена до успешной проверки на Mac: нужно проверить версию Darwin-ядра, каталог приложений/исполняемых файлов и реальные правила TUN. Сборку и подпись macOS выполнить на Apple Silicon с Xcode.

Версия в pubspec: 0.2.2; вычисляемый release build number: 2003. Результат полного Flutter test на Windows после финальных исправлений: 166 успешно, 1 пропущен. Анализ Flutter: нет ошибок и предупреждений, остаются информационные замечания форматирования. Семь тестов release-скриптов прошли. Финальный APK 0.2.2 проверен в изолированном Android 14 API 34 без сети: запуск, гостевой экран, три режима, реальные иконки Calendar/Chrome, множественный выбор и фильтр выбранных, возврат исходной конфигурации без предупреждения, первоначально добавленная плитка доступна с надписью «Открыть VPN», журнал crash пуст. Реальный трафик VPN не проверялся. Собраны локальный Windows x64 Release (portable, версия EXE 0.2.2+2003) и Android universal debug (versionCode 2003, три ABI, проверена debug-подпись). Для публикации использовать только штатный процесс подписи, см. independent-platform-releases.md; локальные debug APK и неподписанные portable-сборки предназначены для разработки, не для production update feed. Описания релизов находятся в docs/releases/. Исторический релиз 0.2.2 предшествовал новой схеме тегов; при новых релизах все платформенные и общий теги версии должны соответствовать одному проверенному коммиту main. Публикация платформ независима.

Windows idle helper and tray regression: from `app/` with CMake configured, run:

```powershell
cmake --build build/windows/x64 --config Release --target oksana_helper_update_fixture oksana_tray_exit_fixture
.\build\windows\x64\tests\Release\oksana_helper_update_fixture.exe
.\build\windows\x64\tests\Release\oksana_tray_exit_fixture.exe
flutter test --no-pub test/windows_update_handoff_test.dart test/app_update_service_test.dart test/app_update_checker_test.dart
```

The fixtures use synthetic handles, a private pipe, temporary processes and a message-only window. Check disconnect/reuse, a delayed exit after acknowledgement, denial, busy/foreign servers, timeouts, double Quit, a racing connect, updater handoff and replacement of a locked temporary helper. For a test installation, verify setup and removal refuse a locked client before copying or deleting any files. Keep the system VPN and real installation out of these tests.

Для macOS 13+ проверьте `SMAppService.mainApp` на отдельной тестовой учётной записи: включение/выключение, ручное изменение системного объекта входа, запуск одного окна после входа без VPN. macOS 12 должна показывать недоступность. Не считайте Dart-тест доказательством реального запуска macOS.
