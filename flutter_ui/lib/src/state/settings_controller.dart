import 'dart:async';

import 'package:flutter/foundation.dart';

import '../model/settings_model.dart';
import 'user_error_text.dart';

abstract interface class SettingsService {
  bool get isDemo;
  Future<AccountProfile?> loadProfile();
  Future<UsageHistory> loadUsage();
  Future<void> signIn();
  Future<void> signOut();
  Future<void> close();
}

/// An unavailable native engine must never impersonate a preview account.
class EngineUnavailableSettingsService implements SettingsService {
  @override
  bool get isDemo => false;
  StateError get _offline => StateError('本机引擎尚未连接，请连接后重试');
  @override
  Future<AccountProfile?> loadProfile() => Future.error(_offline);
  @override
  Future<UsageHistory> loadUsage() => Future.error(_offline);
  @override
  Future<void> signIn() => Future.error(_offline);
  @override
  Future<void> signOut() => Future.error(_offline);
  @override
  Future<void> close() async {}
}

abstract interface class ModelProviderSettings {
  Future<ProviderSettingsSnapshot?> loadModelProviders();
  Future<void> addModelProvider(
    ProviderSettingsSnapshot snapshot,
    ModelProviderProfile profile,
  );
  Future<void> updateModelProvider(
    ProviderSettingsSnapshot snapshot,
    ModelProviderProfile profile,
  );
  Future<void> removeModelProvider(
    ProviderSettingsSnapshot snapshot,
    String route,
  );
  Future<List<String>> discoverProviderModels({
    required String baseUrl,
    required String api,
    String? apiKey,
    String? provider,
  });
  Future<void> setModelProviderKey(String reference, String value);
}

typedef OfficialKeyStatus = ({bool configured, bool stored, bool writable});

abstract interface class OfficialKeySettings {
  bool get supportsOfficialProviders;
  Future<bool> officialAccountConfigured();
  Future<OfficialKeyStatus> officialKeyStatus();
  Future<OfficialKeyStatus> saveOfficialKey(String key);
  Future<OfficialKeyStatus> removeOfficialKey();
}

abstract interface class AccountUsageLink {
  Future<Uri> usagePage();
}

abstract interface class CancelableSignIn {
  Future<void> cancelSignIn();
}

class SettingsController extends ChangeNotifier {
  SettingsController(
    this.service, {
    AccountProfile? initialProfile,
    UsageHistory? initialUsage,
  }) : profile = initialProfile,
       usage = initialUsage;
  final SettingsService service;
  AccountProfile? profile;
  UsageHistory? usage;
  String? error;
  bool loading = false, busy = false;
  bool _disposed = false;
  int _epoch = 0;
  bool get isDemo => service.isDemo;
  bool _current(int epoch) => !_disposed && _epoch == epoch;

  Future<void> refresh() async {
    if (_disposed || busy) return;
    final epoch = ++_epoch;
    loading = true;
    error = null;
    notifyListeners();
    await _load(epoch);
  }

  Future<void> refreshProfile() async {
    if (_disposed || busy || loading) return;
    final epoch = ++_epoch;
    loading = true;
    error = null;
    notifyListeners();
    await _readProfile(epoch);
    if (!_current(epoch)) return;
    loading = false;
    notifyListeners();
  }

  Future<void> _readProfile(int epoch) async {
    Object? profileError;
    try {
      final next = await service.loadProfile();
      if (_current(epoch)) profile = next;
    } catch (e) {
      profileError = e;
    }
    if (!_current(epoch)) return;
    error = _loadError(profileError, null);
    notifyListeners();
  }

  Future<void> _load(int epoch) async {
    Object? profileError, usageError;
    await Future.wait([
      (() async {
        try {
          final next = await service.loadProfile();
          if (_current(epoch)) profile = next;
        } catch (e) {
          profileError = e;
        }
      })(),
      (() async {
        try {
          final next = await service.loadUsage();
          if (_current(epoch)) usage = next;
        } catch (e) {
          if (_current(epoch)) usage = null;
          usageError = e;
        }
      })(),
    ]);
    if (!_current(epoch)) return;
    loading = false;
    error = _loadError(profileError, usageError);
    notifyListeners();
  }

  /// One line per distinct cause: with the engine offline both reads fail for
  /// the same reason, and saying it twice only doubles the alarm.
  static String? _loadError(Object? profileError, Object? usageError) {
    final profile = profileError == null ? null : userErrorText(profileError);
    final usage = usageError == null ? null : userErrorText(usageError);
    if (profile != null && profile == usage) {
      return '账号资料和用量暂不可用：' + profile;
    }
    final lines = [
      if (profile != null) '账号资料暂不可用：' + profile,
      if (usage != null) '用量暂不可用：' + usage,
    ];
    return lines.isEmpty ? null : lines.join('\n');
  }

  Future<void> signIn() async {
    if (_disposed || busy) return;
    final epoch = ++_epoch;
    busy = true;
    loading = false;
    error = null;
    notifyListeners();
    try {
      await service.signIn();
      if (_current(epoch)) await _load(epoch);
    } catch (e) {
      if (_current(epoch)) error = '登录未完成：' + userErrorText(e);
    } finally {
      if (_current(epoch)) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> cancelSignIn() async {
    if (_disposed || !busy || service is! CancelableSignIn) return;
    final epoch = ++_epoch;
    loading = false;
    try {
      await (service as CancelableSignIn).cancelSignIn();
    } catch (_) {
      /* The next refresh reconciles the host state. */
    } finally {
      if (_current(epoch)) {
        await _readProfile(epoch);
      }
      if (_current(epoch)) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> signOut() async {
    if (_disposed || busy) return;
    final epoch = ++_epoch;
    busy = true;
    loading = false;
    error = null;
    notifyListeners();
    try {
      await service.signOut();
      if (_current(epoch)) {
        profile = null;
        usage = null;
      }
    } catch (e) {
      if (_current(epoch)) error = '退出失败：' + userErrorText(e);
    } finally {
      if (_current(epoch)) {
        busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    unawaited(service.close());
    super.dispose();
  }
}
