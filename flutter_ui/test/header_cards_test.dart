import 'dart:convert';

import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> _ids(List<HeaderCard> cards) => [for (final c in cards) c.id];

List<HeaderCard> _build(
  HeaderLayout layout, {
  bool canStartNew = true,
  bool canOpenWeb = true,
  int subagents = 0,
}) => buildHeaderCards(
  layout: layout,
  host: HostInfo.preview,
  canStartNew: canStartNew,
  canOpenWeb: canOpenWeb,
  subagents: subagents,
);

const _prompt = HeaderPrompt(id: 'p1', title: '总结', text: '总结这段对话');

void main() {
  test('the default deck is search, runtime and new chat', () {
    final cards = _build(HeaderLayout.defaults);
    expect(_ids(cards), ['search', 'runtime', 'new']);
    expect(cards[1].label, 'Bionic Node');
    expect(cards[2].label, '新对话');
  });

  test('a surface without a new-chat or web callback offers neither', () {
    final cards = _build(
      const HeaderLayout(ids: ['search', 'new', 'web']),
      canStartNew: false,
      canOpenWeb: false,
    );
    expect(_ids(cards), ['search']);
    final catalog = headerCardCatalog(
      host: HostInfo.preview,
      prompts: const [],
      canStartNew: false,
      canOpenWeb: false,
    );
    expect(_ids(catalog), isNot(contains('new')));
    expect(_ids(catalog), isNot(contains('web')));
  });

  test('the catalog offers every settings page and the user prompts', () {
    final catalog = headerCardCatalog(
      host: HostInfo.preview,
      prompts: const [_prompt],
      canStartNew: true,
      canOpenWeb: true,
    );
    final ids = _ids(catalog);
    for (final id in [
      'search',
      'runtime',
      'new',
      'sessions',
      'settings',
      'web',
      'model',
      'permission',
    ]) {
      expect(ids, contains(id));
    }
    expect(ids.where((id) => id.startsWith('page:')), hasLength(15));
    final prompt = catalog.singleWhere((c) => c.id == 'prompt:p1');
    expect(prompt.label, '总结');
    expect(prompt.prompt, _prompt);
    expect(ids, isNot(contains('subagents')));
  });

  test('cards follow the saved order and subagents join when observed', () {
    final layout = const HeaderLayout(
      ids: ['prompt:p1', 'page:models', 'search'],
      prompts: [_prompt],
    );
    expect(_ids(_build(layout)), ['prompt:p1', 'page:models', 'search']);
    final cards = _build(layout, subagents: 2);
    expect(cards.last.id, 'subagents');
    expect(cards.last.label, '2 个子代理');
  });

  test('a layout with nothing usable falls back to the defaults', () {
    final cards = _build(const HeaderLayout(ids: ['web']), canOpenWeb: false);
    expect(_ids(cards), ['search', 'runtime', 'new']);
  });

  test('saved layouts round-trip and bad parts are dropped', () {
    final layout = const HeaderLayout(
      ids: ['runtime', 'prompt:p1'],
      prompts: [_prompt],
    );
    expect(HeaderLayout.parse(layout.encode()), layout);
    expect(HeaderLayout.parse(null), HeaderLayout.defaults);
    expect(HeaderLayout.parse('not json'), HeaderLayout.defaults);
    final messy = jsonEncode({
      'ids': [
        'search',
        'search',
        'page:nowhere',
        'prompt:gone',
        'mystery',
        7,
        'page:about',
        'prompt:p1',
      ],
      'prompts': [
        {'id': 'p1', 'title': '总结', 'text': '总结这段对话'},
        {'id': 'p2', 'title': '', 'text': 'x'},
        {'id': 'p3', 'title': 'x' * 25, 'text': 'x'},
        {'id': 'p4', 'title': 't', 'text': 'x' * 4001},
        {'id': 'p1', 'title': '重复', 'text': 'x'},
      ],
    });
    final parsed = HeaderLayout.parse(messy);
    expect(parsed.ids, ['search', 'page:about', 'prompt:p1']);
    expect(parsed.prompts, [_prompt]);
    expect(
      HeaderLayout.parse(jsonEncode({'ids': [], 'prompts': []})),
      HeaderLayout.defaults,
    );
  });

  test('the Android limit includes JSON escapes and UTF-16 pairs', () {
    HeaderLayout layout(String suffix) => HeaderLayout(
      prompts: [
        for (var i = 0; i < 15; i++)
          HeaderPrompt(id: 'p$i', title: '标题', text: '文' * 4000),
        HeaderPrompt(id: 'last', title: '最后', text: 'a$suffix'),
      ],
    );
    final fill = 'x' * (65536 - layout('').encode().length - 4);
    final exact = layout('$fill\n\u{1F600}');
    expect(exact.encode().length, 65536);
    expect(exact.fitsStorage, isTrue);
    expect(layout('$fill\n\u{1F600}x').fitsStorage, isFalse);
  });

  test('three symbols fit in one card width', () {
    expect(headerSymbolCount(112), 3);
    expect(headerSymbolCount(70), 2);
    expect(headerSymbolCount(69), 1);
    expect(headerSymbolCount(10), 1);
  });
}
