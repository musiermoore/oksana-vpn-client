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

### Android

Flutter 3.47.9 (версия CI), Android SDK 35/36, build-tools 36, NDK 28.2.13676358, CMake 3.22.1, JDK для Gradle 9.5 (например 25). Только при необходимости APK:

Из `app/`:

```sh
flutter run -d <android-device>
flutter build apk --debug
```

APK: `app/build/app/outputs/flutter-apk/app-debug.apk`. Gradle включает проверенные libXray и GeoIP/GeoSite. Release APK подпишите постоянным ключом вне Git. При переходе с debug-подписи на другой ключ Android может потребовать переустановку с потерей данных; не делайте это автоматически.

### Конфигурация сборки

Dart defines: `SUBSCRIPTION_ENDPOINT` (по умолчанию `/app` на connect.oksana1984.ru), `AUTH_API_BASE_URL` (по умолчанию `https://api.oksana1984.ru/api/v1`); `FREE_SUBSCRIPTION_FALLBACK` и `MAIN_SUBSCRIPTION_FALLBACK` — только доверенные HTTPS-адреса Oksana. Для обновлений `OKSANA_UPDATE_MANIFEST_URL` и `OKSANA_UPDATE_WINDOWS_SIGNER_SHA256`. Не помещайте токены или приватные ключи в defines, репозиторий, команды и отчёты.

## Обновления и релизы

Ручная проверка в настройках, автоматическая при запуске/возврате release-клиента (не чаще 12 часов). Без настроенного HTTPS-манифеста обновления не выполняются. Пользователь подтверждает установку; VPN должен быть подтверждённо отключён, без переходных состояний/восстановления. Android проверяет пакет, сертификат и версию APK перед штатной установкой. Windows проверяет подпись издателя, идентичность продукта и полную версию установщика. macOS проверяет DMG и предлагает ручную установку с обычным quarantine. Скрытого обновления и автоматического отключения VPN нет.

GitHub Actions **Build and release Oksana VPN** собирает отдельно Android universal или Windows x64, а macOS ARM64 собирается локально. Ручной запуск с `publish=false` только проверяет артефакт. Версия в `app/pubspec.yaml` — обычная `x.y.z`; номер сборки вычисляется автоматически. Android использует тег `vX.Y.Z`, Windows — `windows-vX.Y.Z`, локальный macOS — `macos-vX.Y.Z`. Только Android может стать GitHub Latest, остальные платформы публикуются независимо; текущая v0.2.1 совместима с прежним обновлением Android. Подробнее: [независимые релизы](independent-platform-releases.md), [настройка обновлений и подписи](app-updates.md).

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
```

Для новых функций выполнены целевые Flutter-тесты, проверка synthetic-конфигов `xray run -test`, компиляция Kotlin и проверки Swift. Это не заменяет тест на реально подключённом устройстве: signed upgrade, аппаратный Android, Windows/macOS UI и tray, реальные маршруты/DNS leaks, sleep/wake и recovery после падения требуют отдельных проверок. Не запускайте полный build или тестовый VPN без необходимости.

- [Архитектура](architecture.md)
- [macOS TUN](macos-tunnel.md)
- [Kill Switch](kill-switch.md)
- [System quick actions](system-quick-actions.md)
- [Релизы и обновления](app-updates.md)
- [Правила разработки](../AGENTS.md)
