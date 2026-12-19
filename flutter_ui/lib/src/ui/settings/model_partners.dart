import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../bridge/host_bridge.dart';
import '../../model/settings_model.dart';
import '../../model/tool_content.dart';
import '../../state/settings_controller.dart';
import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../sheet_chrome.dart';
import 'settings_detail_pages.dart';
import 'settings_ui.dart';

String providerProtocolLabel(String api) => switch (api) {
  'openai-completions' => 'OpenAI Chat Completions',
  'openai-responses' => 'OpenAI Responses',
  'anthropic-messages' => 'Anthropic Messages',
  '' => '引擎默认',
  _ => api,
};

typedef _Partner = ({
  String name,
  String logo,
  String offer,
  String description,
  Uri site,
  bool directory,
  ModelProviderProfile? preset,
});

Uri? _https(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty &&
          !RegExp(r'\s').hasMatch(value)
      ? uri
      : null;
}

Future<List<_Partner>> _readPartners(String source) async {
  final rows = jsonDecode(source);
  if (rows is! List) return const [];
  final partners = <_Partner>[];
  for (final row in rows.whereType<Map>()) {
    String field(String key) =>
        row[key] is String ? (row[key] as String).trim() : '';
    final name = field('name'), site = _https(field('url'));
    if (name.isEmpty || site == null) continue;
    final route = field('route'), api = field('api');
    final directory = field('kind') == 'directory';
    final base = _https(field('baseUrl'));
    final preset =
        !directory &&
            base != null &&
            !base.hasQuery &&
            !base.hasFragment &&
            ModelProviderProfile.routePattern.hasMatch(route) &&
            ModelProviderProfile.protocols.contains(api)
        ? ModelProviderProfile(
            route: route,
            api: api,
            baseUrl: base.toString(),
            models: const [],
          )
        : null;
    partners.add((
      name: name,
      logo: field('logo'),
      offer: field('offer'),
      description: field('description'),
      site: site,
      directory: directory,
      preset: preset,
    ));
  }
  return partners;
}

Widget _logo(_Partner partner) => Image.asset(
  partner.logo,
  width: 32,
  height: 32,
  errorBuilder: (_, _, _) => const Icon(Icons.hub_outlined, size: 28),
);

/// Only bundled campaigns are eligible. No requests are made for impressions.
class ModelPartnersEntry extends StatefulWidget {
  const ModelPartnersEntry({
    super.key,
    required this.service,
    required this.onSaved,
  });
  final ModelProviderSettings? service;
  final VoidCallback onSaved;

  @override
  State<ModelPartnersEntry> createState() => _ModelPartnersEntryState();
}

class _ModelPartnersEntryState extends State<ModelPartnersEntry> {
  bool? _dismissed;
  bool _dismissalChanged = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDismissal());
  }

  Future<void> _loadDismissal() async {
    final dismissed = await HostBridge.readModelPartnersAdDismissed();
    if (mounted && !_dismissalChanged) {
      setState(() => _dismissed = dismissed);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed != false) return const SizedBox.shrink();
    final colors = DshPalette.of(context);
    return FutureBuilder(
      future: DefaultAssetBundle.of(context)
          .loadStructuredData('assets/model_partners.json', _readPartners),
      builder: (context, state) {
        final entries = state.data;
        if (entries == null || entries.isEmpty) {
          return const SizedBox.shrink();
        }
        final partners = entries.where((p) => !p.directory).toList();
        final directories = entries.where((p) => p.directory);
        final single = partners.length == 1 ? partners.first : null;
        final text = DshTokens.of(context).text;
        Widget title(String name) => Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              name,
              style: TextStyle(fontWeight: text.strong, fontSize: text.body),
            ),
            StatusPill(label: '广告', color: colors.inkSoft),
          ],
        );
        final close = IconButton(
          key: const ValueKey('model-partners-close'),
          tooltip: entries.length > 1 ? '关闭全部广告' : '关闭广告',
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () {
            setState(() {
              _dismissalChanged = true;
              _dismissed = true;
            });
            unawaited(HostBridge.writeModelPartnersAdDismissed(true));
          },
        );
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Material(
            color: colors.ink.withValues(alpha: .04),
            borderRadius: BorderRadius.circular(
              DshTokens.of(context).radius.md,
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (partners.isNotEmpty)
                  ListTile(
                    key: const ValueKey('model-partners'),
                    leading: single != null && single.logo.isNotEmpty
                        ? _logo(single)
                        : null,
                    horizontalTitleGap: 12,
                    title: title(single?.name ?? '合作中转站'),
                    subtitle: Text(
                      single == null
                          ? partners.map((p) => p.name).join('、')
                          : single.offer.isEmpty
                          ? '获取 API 服务'
                          : single.offer,
                      style: TextStyle(
                        fontSize: DshTokens.of(context).text.meta,
                        color: colors.inkSoft,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: close,
                    onTap: () async {
                      final saved = await Navigator.of(context).push<bool>(
                        SettingsPageRoute(
                          builder: (_) => _PartnerPage(
                            partners: partners,
                            service: widget.service,
                          ),
                        ),
                      );
                      if (saved == true && context.mounted) widget.onSaved();
                    },
                  ),
                for (final entry in directories) ...[
                  if (entry != entries.first || partners.isNotEmpty)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: colors.line,
                    ),
                  ListTile(
                    key: ValueKey('model-directory-${entry.site.host}'),
                    leading: SizedBox.square(
                      dimension: 32,
                      child: Icon(
                        Icons.compare_arrows_rounded,
                        size: 26,
                        color: colors.ice,
                      ),
                    ),
                    horizontalTitleGap: 12,
                    title: title(entry.name),
                    subtitle: Text(
                      [
                        entry.offer,
                        entry.description,
                      ].where((part) => part.isNotEmpty).join(' '),
                      style: TextStyle(
                        fontSize: text.meta,
                        color: colors.inkSoft,
                      ),
                    ),
                    trailing: partners.isEmpty && entry == entries.first
                        ? close
                        : SizedBox(
                            width: 48,
                            child: Icon(
                              Icons.open_in_new_rounded,
                              size: 18,
                              color: colors.inkSoft,
                            ),
                          ),
                    onTap: () => _visitPartner(context, entry),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PartnerPage extends StatefulWidget {
  const _PartnerPage({required this.partners, required this.service});
  final List<_Partner> partners;
  final ModelProviderSettings? service;

  @override
  State<_PartnerPage> createState() => _PartnerPageState();
}

class _PartnerPageState extends State<_PartnerPage> {
  late final _snapshot = widget.partners.any((p) => p.preset != null)
      ? widget.service?.loadModelProviders()
      : null;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final text = DshTokens.of(context).text;
    return FutureBuilder(
      future: _snapshot,
      builder: (context, state) {
        final snapshot = state.data;
        return SettingsDetailPage(
          title: '合作中转站',
          children: [
            const SettingsSectionTitle('广告 · 以下服务由第三方提供'),
            for (final partner in widget.partners) ...[
              SettingsGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            if (partner.logo.isNotEmpty) ...[
                              _logo(partner),
                              const SizedBox(width: 12),
                            ],
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    partner.name,
                                    style: TextStyle(
                                      fontSize: text.cardTitle,
                                      fontWeight: text.strong,
                                    ),
                                  ),
                                  Text(
                                    partner.site.host,
                                    style: TextStyle(
                                      color: colors.inkSoft,
                                      fontSize: text.meta,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (partner.offer.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text(
                              partner.offer,
                              style: TextStyle(
                                fontWeight: text.strong,
                                color: colors.sendBlue,
                              ),
                            ),
                          ),
                        if (partner.description.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(partner.description),
                          ),
                        if (partner.preset case final preset?)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              '${providerProtocolLabel(preset.api)}\n${preset.baseUrl}',
                              style: TextStyle(
                                color: colors.inkSoft,
                                fontSize: text.label,
                              ),
                            ),
                          ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          alignment: WrapAlignment.end,
                          children: [
                            TextButton.icon(
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 18,
                              ),
                              label: Text(
                                partner.offer.isEmpty ? '访问官网' : '专属注册',
                              ),
                              onPressed: () => _visitPartner(context, partner),
                            ),
                            if (partner.preset != null &&
                                snapshot != null &&
                                snapshot.writable)
                              FilledButton.tonal(
                                onPressed: () async {
                                  final changed = await showProviderForm(
                                    context,
                                    service: widget.service!,
                                    snapshot: snapshot,
                                    preset: partner.preset,
                                  );
                                  if (changed && context.mounted)
                                    Navigator.of(context).pop(true);
                                },
                                child: const Text('预填配置'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (state.hasError) const Text('暂时无法读取本机配置，请稍后重试。'),
            if (snapshot?.writable == false) const Text('本机配置为只读。'),
            Text(
              '使用第三方模型时，对话内容会发送至对应的服务商。活动、计费和数据处理规则以服务商官网为准。',
              style: TextStyle(
                color: colors.inkSoft,
                fontSize: text.label,
                height: 1.5,
              ),
            ),
          ],
        );
      },
    );
  }
}

Future<void> _visitPartner(BuildContext context, _Partner partner) async {
  try {
    if (await HostBridge.openResource(
      OutputResource(
        id: 'model-partner',
        title: partner.name,
        uri: partner.site.toString(),
        kind: ResourceKind.link,
      ),
    ))
      return;
  } on Object {
    // Some hosts do not have a browser.
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('无法打开服务商网站，请检查浏览器设置。')));
  }
}
