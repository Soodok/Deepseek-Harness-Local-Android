import 'dart:async';

import 'package:dsh_native_chat/src/state/settings_controller.dart';
import 'package:dsh_native_chat/src/state/user_error_text.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('userErrorText', () {
    test('keeps the message of a StateError without the Dart prefix', () {
      expect(userErrorText(StateError('本机引擎尚未连接，请连接后重试')), '本机引擎尚未连接，请连接后重试');
    });

    test('strips exception type names, including a code in brackets', () {
      expect(userErrorText(const TransportException('连接已断开')), '连接已断开');
      expect(
        userErrorText(const DshRpcException('auth/expired', '登录已过期')),
        '登录已过期',
      );
      expect(userErrorText(Exception('磁盘已满')), '磁盘已满');
    });

    test('uses the platform message, then its code', () {
      expect(
        userErrorText(PlatformException(code: 'denied', message: '没有存储权限')),
        '没有存储权限',
      );
      expect(userErrorText(PlatformException(code: 'denied')), 'denied');
    });

    test('names a timeout and a malformed answer in plain words', () {
      expect(userErrorText(TimeoutException('x')), '请求超时，请稍后重试');
      expect(userErrorText(const FormatException('bad json')), '返回的数据格式不正确');
    });

    test('never returns an empty line', () {
      expect(userErrorText(Exception('')), '发生未知错误');
      expect(userErrorText(StateError('  ')), '发生未知错误');
    });

    test('leaves ordinary text alone', () {
      expect(userErrorText('网络不可用: 请检查 Wi-Fi'), '网络不可用: 请检查 Wi-Fi');
    });
  });

  group('settings errors', () {
    test('one cause behind both profile and usage is said once', () async {
      final controller = SettingsController(EngineUnavailableSettingsService());
      await controller.refresh();

      expect(controller.error, isNotNull);
      expect(controller.error, isNot(contains('Bad state')));
      expect(controller.error, isNot(contains('StateError')));
      expect(controller.error, '账号资料和用量暂不可用：本机引擎尚未连接，请连接后重试');
      controller.dispose();
    });
  });
}
