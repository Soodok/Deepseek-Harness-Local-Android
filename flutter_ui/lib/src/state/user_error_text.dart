import 'dart:async';

import 'package:flutter/services.dart';

/// The words a person should read for [error].
///
/// `toString()` on a Dart error leads with its type (`Bad state: `,
/// `TransportException: `, `DshRpcException(auth/expired): `). That prefix is
/// for logs: on screen it reads as a crash and buries the one sentence that
/// says what to do. This keeps the sentence and drops the type.
String userErrorText(Object error) {
  final text = switch (error) {
    StateError(:final message) => message,
    ArgumentError(:final message) => '${message ?? ''}',
    PlatformException(:final message, :final code) => message ?? code,
    TimeoutException() => '请求超时，请稍后重试',
    FormatException() => '返回的数据格式不正确',
    _ => error.toString().replaceFirst(_typePrefix, ''),
  }.trim();
  return text.isEmpty ? '发生未知错误' : text;
}

/// `Name: `, `NameError: `, `NameException(code): ` at the very start.
///
/// Only an identifier ending in Error or Exception counts, so ordinary text
/// with a colon ("网络不可用: 请检查 Wi-Fi") is left as it is.
final _typePrefix = RegExp(
  r'^(?:[A-Za-z_]\w*)?(?:Error|Exception)(?:\([^)]*\))?:\s*',
);
