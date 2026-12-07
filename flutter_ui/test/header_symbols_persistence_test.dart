import 'dart:io';

import 'package:dsh_native_chat/main.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

void _mock(Future<Object?> Function(MethodCall call) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, handler);
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );
}

HeaderCardsScope _scope(WidgetTester tester) =>
    tester.widget<HeaderCardsScope>(find.byType(HeaderCardsScope));

void main() {
  testWidgets('the symbol choice is stored and survives a fresh app', (
    tester,
  ) async {
    final values = <String, Object?>{
      'mode': 'light',
      'mood': 'mist',
      'headerSymbols': true,
    };
    final writes = <Object?>[];
    _mock((call) async {
      if (call.method == 'readAppearance')
        return Map<String, Object?>.of(values);
      if (call.method == 'writeHeaderSymbols') {
        final symbols = (call.arguments as Map)['symbols'];
        writes.add(symbols);
        values['headerSymbols'] = symbols;
        return true;
      }
      return null;
    });
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_scope(tester).symbols, isTrue);
    _scope(tester).onChanged(false);
    await tester.pump();
    expect(writes, [false]);
    expect(_scope(tester).symbols, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_scope(tester).symbols, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed write restores what the host kept', (tester) async {
    _mock((call) async {
      if (call.method == 'readAppearance') return {'headerSymbols': false};
      if (call.method == 'writeHeaderSymbols') return false;
      return null;
    });
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    _scope(tester).onChanged(true);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_scope(tester).symbols, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Source contract only: real SharedPreferences execution needs Android validation.
  test('the host reads and commits the symbol choice', () {
    final source = File(
      '../app/src/main/java/app/dsh/mobile/NativeChatActivity.kt',
    ).readAsStringSync();
    final read = source.substring(
      source.indexOf('"readAppearance" ->'),
      source.indexOf('"writeSessionSidebar" ->'),
    );
    expect(
      read,
      contains('"headerSymbols" to prefs.getBoolean("headerSymbols", false)'),
    );
    final start = source.indexOf('"writeHeaderSymbols" ->');
    expect(start, greaterThanOrEqualTo(0));
    final write = source.substring(
      start,
      source.indexOf('}\n                    }', start),
    );
    expect(write, contains('putBoolean("headerSymbols", symbols).commit()'));
    expect(
      write,
      contains('prefs.getBoolean("headerSymbols", !symbols) == symbols'),
    );
  });

  testWidgets('the card layout is stored and survives a fresh app', (
    tester,
  ) async {
    const saved = HeaderLayout(
      ids: ['settings', 'prompt:p1'],
      prompts: [HeaderPrompt(id: 'p1', title: '总结', text: '总结这段对话')],
    );
    final values = <String, Object?>{'headerCards': saved.encode()};
    final writes = <Object?>[];
    _mock((call) async {
      if (call.method == 'readAppearance') {
        return Map<String, Object?>.of(values);
      }
      if (call.method == 'writeHeaderCards') {
        final json = (call.arguments as Map)['json'];
        writes.add(json);
        values['headerCards'] = json;
        return true;
      }
      return null;
    });
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_scope(tester).layout, saved);
    const next = HeaderLayout(ids: ['runtime']);
    _scope(tester).onLayoutChanged(next);
    await tester.pump();
    expect(writes, [next.encode()]);
    expect(_scope(tester).layout, next);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_scope(tester).layout, next);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed layout write restores what the host kept', (
    tester,
  ) async {
    const kept = HeaderLayout(ids: ['settings']);
    _mock((call) async {
      if (call.method == 'readAppearance') {
        return {'headerCards': kept.encode()};
      }
      if (call.method == 'writeHeaderCards') return false;
      return null;
    });
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    _scope(tester).onLayoutChanged(const HeaderLayout(ids: ['runtime']));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_scope(tester).layout, kept);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Source contract only: real SharedPreferences execution needs Android validation.
  test('the host reads and commits the card layout', () {
    final source = File(
      '../app/src/main/java/app/dsh/mobile/NativeChatActivity.kt',
    ).readAsStringSync();
    final read = source.substring(
      source.indexOf('"readAppearance" ->'),
      source.indexOf('"writeSessionSidebar" ->'),
    );
    expect(
      read,
      contains('"headerCards" to prefs.getString("headerCards", null)'),
    );
    final start = source.indexOf('"writeHeaderCards" ->');
    expect(start, greaterThanOrEqualTo(0));
    final write = source.substring(
      start,
      source.indexOf('}\n                    }', start),
    );
    expect(write, contains('json.length > 65536'));
    expect(write, contains('putString("headerCards", json).commit()'));
    expect(write, contains('prefs.getString("headerCards", null) == json'));
  });
}
