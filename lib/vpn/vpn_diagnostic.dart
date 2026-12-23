import 'dart:io';

import 'package:flutter/services.dart';

/// Diagnostic records contain only app-defined categories and numeric error
/// codes. Never retain exception.toString(), native output, URLs or profiles.
class VpnDiagnostic {
  const VpnDiagnostic._(this.stage, this.code, this.summary,
      {this.systemCode,
      this.causeCode,
      this.termination,
      this.expectedHelperVersion,
      this.installedHelperVersion,
      this.bundledHelperVersion,
      this.coreVersion});

  final String stage;
  final String code;
  final String summary;
  final int? systemCode;
  final String? causeCode;
  final String? termination;
  final int? expectedHelperVersion;
  final int? installedHelperVersion;
  final int? bundledHelperVersion;
  final String? coreVersion;

  VpnDiagnostic withHelperVersions(
          {required int expected,
          int? installed,
          int? bundled,
          String? core}) =>
      VpnDiagnostic._(stage, code, summary,
          systemCode: systemCode,
          causeCode: causeCode,
          termination: termination,
          expectedHelperVersion: expected,
          installedHelperVersion: installed,
          bundledHelperVersion: bundled,
          coreVersion: core != null &&
                  RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}([.-][A-Za-z0-9]{1,16}){0,3}$')
                      .hasMatch(core)
              ? core
              : null);

  static const _reasons = <String, String>{
    'permission': 'Не получено разрешение VPN.',
    'unsupported': 'Режим VPN или правила не поддерживаются устройством.',
    'app_rules': 'Не удалось применить правила для приложений.',
    'proxy_port': 'Не удалось открыть локальный proxy-порт.',
    'address_in_use': 'Локальный порт уже занят.',
    'geodata': 'Не удалось подготовить базы GeoIP / GeoSite.',
    'revoked': 'Android отозвал разрешение VPN.',
    'lockdown_requires_tun': 'Постоянный VPN в Android требует режима TUN.',
    'service_destroyed': 'Служба Android VPN была остановлена системой.',
    'busy': 'Компонент VPN уже занят.',
    'cancelled': 'Запуск VPN отменён.',
    'missing_runtime': 'Компонент VPN не найден.',
    'start_failed': 'Не удалось запустить системный компонент VPN.',
    'install_bundle_stale':
        'В приложении устаревший системный компонент. Полностью пересоберите приложение (не Hot Restart).',
    'install_resource_missing':
        'В сборке отсутствуют необходимые файлы системного компонента VPN.',
    'install_cancelled': 'Обновление системного компонента отменено.',
    'install_denied':
        'Не предоставлено разрешение администратора на установку.',
    'install_owner_invalid': 'Не удалось определить владельца VPN-службы.',
    'install_copy_failed': 'Не удалось скопировать файлы VPN-службы.',
    'install_permissions_failed':
        'Не удалось подготовить права файлов VPN-службы.',
    'install_plist_invalid': 'Неверный файл регистрации VPN-службы.',
    'install_launch_failed':
        'launchd не смог запустить системный компонент VPN.',
    'install_script_failed': 'macOS не смогла выполнить установщик VPN-службы.',
    'install_version_mismatch':
        'Установленная версия системного компонента не соответствует версии клиента.',
    'install_status_timeout': 'Установленная VPN-служба не ответила.',
    'xray': 'Xray не смог запуститься или завершился с ошибкой.',
    'xray_config': 'Xray отклонил конфигурацию.',
    'xray_transport': 'Xray не смог подготовить транспорт.',
    'xray_dns': 'Не удалось настроить DNS.',
    'xray_library': 'Не удалось загрузить библиотеку Xray.',
    'xray_state': 'Xray не сообщил о готовности.',
    'xray_exit': 'Процесс Xray завершился.',
    'xray_permission': 'Xray не получил необходимое системное разрешение.',
    'xray_geodata': 'Xray не смог загрузить или найти записи в GeoIP/GeoSite.',
    'xray_config_json': 'Xray не смог разобрать JSON конфигурации.',
    'xray_balancer_settings_array':
        'routing.balancers[].strategy.settings: ожидается объект, получен массив.',
    'xray_config_dependency':
        'Xray не смог разрешить зависимости конфигурации (например, observatory для стратегии leastPing).',
    'xray_balancer_strategy':
        'Xray не смог разобрать настройки стратегии балансировки (routing.balancers[].strategy).',
    'xray_config_unsupported_field':
        'Xray отклонил неизвестное или устаревшее поле конфигурации.',
    'xray_config_inbound':
        'Xray не смог создать входящее подключение (inbounds).',
    'xray_config_outbound':
        'Xray не смог создать исходящее подключение (outbounds).',
    'xray_config_credentials':
        'Xray отклонил формат идентификатора или ключа в конфигурации.',
    'xray_protocol':
        'Xray не поддерживает указанный протокол или тип конфигурации.',
    'xray_route': 'Xray не смог создать правило маршрутизации или маршрут.',
    'xray_tun': 'Xray не смог создать или открыть интерфейс TUN.',
    'xray_bind': 'Xray не смог открыть локальный сокет.',
    'xray_missing_file': 'Xray не нашёл необходимый файл.',
    'xray_output_unclassified':
        'Xray вернул сообщение, но безопасно определить точную причину не удалось.',
    'xray_output_empty': 'Xray завершился без диагностического сообщения.',
    'tunnel_interface': 'Xray не создал VPN-интерфейс.',
    'service_unreachable': 'Не удалось связаться со службой VPN.',
    'service_response': 'VPN-служба вернула неверный ответ.',
    'service_failed': 'VPN-служба не смогла выполнить операцию.',
    'timeout': 'Не дождались ответа компонента VPN.',
    'filesystem': 'Не удалось подготовить файлы VPN.',
    'process': 'Не удалось запустить процесс VPN.',
    'profile': 'В профиле отсутствуют необходимые настройки VPN.',
    'unknown': 'Не удалось выполнить операцию VPN.',
  };
  static const _startupCauses = {
    'address_in_use',
    'xray_permission',
    'xray_geodata',
    'xray_config_json',
    'xray_balancer_settings_array',
    'xray_balancer_strategy',
    'xray_config_dependency',
    'xray_config_unsupported_field',
    'xray_config_inbound',
    'xray_config_outbound',
    'xray_config_credentials',
    'xray_protocol',
    'xray_transport',
    'xray_dns',
    'xray_route',
    'xray_tun',
    'xray_bind',
    'xray_missing_file',
    'xray_config',
    'xray_output_unclassified',
    'xray_output_empty',
  };
  static const _stages = {
    'connect',
    'disconnect',
    'prepare_config',
    'geodata',
    'install_service',
    'install_preflight',
    'install_authorize',
    'install_privileges',
    'install_owner',
    'install_resources',
    'install_copy',
    'install_permissions',
    'install_plist',
    'install_bootstrap',
    'install_kickstart',
    'install_verify',
    'service_start',
    'service_stop',
    'status',
    'native_start',
    'foreground',
    'initialize',
    'dns',
    'app_rules',
    'tun_interface',
    'xray_start',
    'proxy_ready',
    'xray_state',
    'process_start',
    'process_exit',
    'runtime',
  };

  /// Native text is inspected transiently for known error categories. Only a
  /// fixed description survives; even arbitrary malformed JSON cannot leak.
  static String classifyMessage(String? text) {
    final message = (text ?? '').toLowerCase();
    if (message.contains('address already in use') ||
        message.contains('порт уже занят')) {
      return 'address_in_use';
    }
    if (message.contains('failed to load config') ||
        message.contains('invalid config') ||
        message.contains('failed to build config') ||
        message.contains('failed to parse') ||
        message.contains('invalid or does not contain')) {
      return 'xray_config';
    }
    if (message.contains('xray exited') ||
        message.contains('xray завершился') ||
        message.contains('proxy остановлен')) {
      return 'xray_exit';
    }
    if (message.contains('tunnel interface') ||
        message.contains('vpn-интерфейс')) {
      return 'tunnel_interface';
    }
    if (message.contains('geoip') ||
        message.contains('geosite') ||
        message.contains('geodata')) {
      return 'geodata';
    }
    if (message.contains('dns')) return 'xray_dns';
    if (message.contains('outbounds') ||
        message.contains('профиле нет') ||
        message.contains('профиль отсутствует') ||
        message.contains('profile is missing')) {
      return 'profile';
    }
    if (message.contains('proxy-порт') ||
        message.contains('proxy port') ||
        message.contains('socks/http-порт')) {
      return 'proxy_port';
    }
    if (message.contains('отмен') || message.contains('cancelled')) {
      return 'cancelled';
    }
    if (message.contains('permission') || message.contains('разрешение')) {
      return 'permission';
    }
    if (message.contains('не найден') || message.contains('not found')) {
      return 'missing_runtime';
    }
    if (message.contains('вовремя') || message.contains('timeout')) {
      return 'timeout';
    }
    if (message.contains('неверный ответ')) return 'service_response';
    if (message.contains('связаться') ||
        message.contains('потеряна связь') ||
        message.contains('communicate')) {
      return 'service_unreachable';
    }
    if (message.contains('уже запущен') || message.contains('занят')) {
      return 'busy';
    }
    if (message.contains('недоступен') || message.contains('не поддержива')) {
      return 'unsupported';
    }
    if (message.contains('could not complete the operation') ||
        message.contains('служба отклонила команду')) {
      return 'service_failed';
    }
    if (message.contains('engine') || message.contains('xray')) return 'xray';
    return 'unknown';
  }

  factory VpnDiagnostic.fromCode(Object? code,
      {Object? stage, int? systemCode}) {
    final safeCode =
        code is String && _reasons.containsKey(code) ? code : 'unknown';
    final safeStage =
        stage is String && _stages.contains(stage) ? stage : 'runtime';
    return VpnDiagnostic._(safeStage, safeCode, _reasons[safeCode]!,
        systemCode: systemCode);
  }

  factory VpnDiagnostic.fromNativePayload(Map payload) {
    final base =
        VpnDiagnostic.fromCode(payload['code'], stage: payload['stage']);
    final cause = payload['cause'];
    final safeCause =
        cause is String && _startupCauses.contains(cause) ? cause : null;
    final status = payload['status'];
    final safeStatus =
        status is int && status >= -2147483648 && status <= 2147483647
            ? status
            : null;
    final termination = payload['termination'];
    final safeTermination = termination == 'exit'
        ? 'exit'
        : termination == 'signal'
            ? 'signal'
            : null;
    return VpnDiagnostic._(
        base.stage, base.code, _reasons[safeCause] ?? base.summary,
        causeCode: safeCause,
        systemCode: safeStatus,
        termination: safeTermination);
  }

  factory VpnDiagnostic.fromNativeMessage(String? message,
      {String stage = 'runtime'}) {
    final code = classifyMessage(message);
    final exitCode = int.tryParse(
        RegExp(r'^Xray exited during startup \(code (-?\d{1,10})\)\.')
                .firstMatch(message ?? '')
                ?.group(1) ??
            '');
    return VpnDiagnostic.fromCode(code, stage: stage, systemCode: exitCode);
  }

  factory VpnDiagnostic.fromError(Object error, {String stage = 'runtime'}) {
    final rawCode = switch (error) {
      PlatformException() => _reasons.containsKey(error.code)
          ? error.code
          : classifyMessage(error.message),
      ProcessException() => 'process',
      FileSystemException() => 'filesystem',
      SocketException() => 'service_unreachable',
      FormatException() => 'xray_config',
      _ => classifyMessage(error.toString()),
    };
    final detailStage = error is PlatformException && error.details is Map
        ? (error.details as Map)['stage']
        : null;
    final systemCode = switch (error) {
      ProcessException() => error.errorCode,
      FileSystemException() => error.osError?.errorCode,
      SocketException() => error.osError?.errorCode,
      _ => int.tryParse(
          RegExp(r'Xray exited during startup \(code (-?\d{1,10})\)\.')
                  .firstMatch(error.toString())
                  ?.group(1) ??
              ''),
    };
    return VpnDiagnostic.fromCode(rawCode,
        stage: detailStage ?? stage, systemCode: systemCode);
  }

  String get description => [
        summary,
        'Этап: $stage',
        'Код: $code${termination != null && systemCode != null ? ':$systemCode' : ''}',
        if (causeCode != null) 'Причина: $causeCode',
        if (termination == 'exit' && systemCode != null)
          'Код выхода Xray: $systemCode',
        if (termination == 'signal' && systemCode != null)
          'Сигнал завершения Xray: $systemCode',
        if (termination == null && systemCode != null)
          'Системный код: $systemCode',
        if (expectedHelperVersion != null)
          'VPN helper: установлен ${installedHelperVersion ?? '—'}, в сборке ${bundledHelperVersion ?? '—'}, требуется $expectedHelperVersion',
        if (coreVersion != null) 'Xray (в сборке): $coreVersion',
      ].join('\n');
}
