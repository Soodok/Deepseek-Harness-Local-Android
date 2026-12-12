import 'package:dsh_native_chat/src/transport/native_settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// account/watch items are AccountView values, not {type, state} envelopes.
///
/// beta.192-.194 shipped a client that required the envelope, so the very
/// first watch item threw Invalid account update and every DeepSeek sign-in
/// ended at "登录未完成：返回的数据格式不正确". The engine's own contract
/// (account/watch result type = AccountView) is what this test pins.
void main() {
  const view = <String, Object>{
    'status': 'signed-out',
    'attempt': <String, Object>{'id': 'a1', 'phase': 'waiting-browser'},
    'links': <String, Object>{
      'usageUrl': 'https://platform.deepseek.com/usage',
      'topUpUrl': 'https://platform.deepseek.com/top_up',
    },
  };

  test('a watch item is the AccountView itself', () {
    expect(accountUpdateState(view)['status'], 'signed-out');
  });

  test('an enveloped item is still understood', () {
    expect(
      accountUpdateState(<String, Object>{
        'type': 'snapshot',
        'state': view,
      })['status'],
      'signed-out',
    );
  });

  test('an unrelated map is a protocol error, not an empty account', () {
    expect(
      () => accountUpdateState(<String, Object>{
        'type': 'progress',
        'percent': 10,
      }),
      throwsFormatException,
    );
  });
}
