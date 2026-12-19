import 'dart:convert';
import 'dart:io';

import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Hub rejects public cleartext, owner URLs and ambiguous authorities', () {
    for (final value in [
      'http://public.example', 'https://host:3080', 'http://127.0.0.1/?token=local',
      'https://user@host', 'https://host/api', 'https://host#bad', 'http://192.168.1.1.example',
    ]) {
      expect(() => RemoteHubLogin.originOf(value), throwsFormatException, reason: value);
    }
    expect(RemoteHubLogin.originOf('https://cloud.example/').origin, 'https://cloud.example');
    expect(RemoteHubLogin.originOf('http://192.168.1.3:8443').port, 8443);
  });

  test('Hub login requires MFA and sends only the issued Hub cookie on both channels', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final origin = 'http://127.0.0.1:${server.port}';
    addTearDown(() => server.close(force: true));
    final paths = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      paths.add(path);
      expect(request.headers.value('origin'), origin);
      if (path.startsWith('/api/')) {
        expect(request.headers.value('cookie'), 'dsh_hub_session=synthetic.session');
      } else {
        expect(request.headers.value('cookie'), isNull);
      }
      if (path == '/api/remote.mux') {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((_) {}, onDone: socket.close);
        return;
      }
      final args = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (path == '/remote-web/login') {
        expect(args, {'username':'tester','password':'demo'});
        response.write(jsonEncode({'ok':true,'mfaRequired':true,'mfaToken':'challenge'}));
      } else if (path == '/remote-web/mfa') {
        expect(args, {'mfaToken':'challenge','code':'123456'});
        response.cookies.add(Cookie('other', 'ignored'));
        response.cookies.add(Cookie('dsh_hub_session', 'synthetic.session')..httpOnly=true..path='/');
        response.write('{"ok":true}');
      } else {
        response.write(jsonEncode({'type':'server-response','rpcId':args['rpcId'],'result':{'ok':true,'value':{'items':[]}}}));
      }
      await response.close();
    });
    final login = await RemoteHubLogin.start(RemoteHubLogin.originOf(origin), 'tester', 'demo');
    final device = await login.verify('123456');
    final peer = device.open();
    addTearDown(peer.close);
    expect(await peer.call('session/list', {}), {'items':[]});
    expect(paths, ['/remote-web/login','/remote-web/mfa','/api/remote.mux','/api/session/list']);
  });
}
