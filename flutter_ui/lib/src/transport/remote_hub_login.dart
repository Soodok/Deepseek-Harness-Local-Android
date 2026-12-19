part of 'dsh_rpc_connection.dart';

/// Remote Hub's browser gateway uses a separate, MFA-issued, host-only session.
class RemoteHubLogin {
  RemoteHubLogin._(this.origin, this._challenge);
  final Uri origin;
  final String _challenge;

  static Uri originOf(String address) {
    final input = address.trim();
    final uri = Uri.tryParse(input);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || input.contains('@') || input.contains('\\') ||
        uri.hasQuery || uri.hasFragment || (uri.path != '' && uri.path != '/') ||
        uri.port < 1 || uri.port > 65535 || uri.port == 3080 ||
        RegExp(r'[\s%]').hasMatch(input) ||
        !(uri.scheme == 'https' || (uri.scheme == 'http' && _local(uri.host)))) {
      throw const FormatException('请填写 HTTPS 守卫地址，或可信局域网的 HTTP IP 和端口。不要填 WebUI 地址。');
    }
    return Uri.parse(uri.origin);
  }

  static bool _local(String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null) return host == 'localhost';
    if (ip.isLoopback) return true;
    final bytes = ip.rawAddress;
    if (bytes.length == 16) return (bytes.first & 0xfe) == 0xfc;
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }

  static Future<RemoteHubLogin> start(Uri address, String user, String password) async {
    final origin = originOf(address.toString());
    final result = await _post(origin, 'login', {'username':user.trim(), 'password':password});
    final token = result.data['mfaToken'];
    if (result.data['mfaRequired'] != true || token is! String || token.isEmpty) {
      throw const FormatException('请先在目标设备上绑定两步验证');
    }
    return RemoteHubLogin._(origin, token);
  }

  Future<HubDevice> verify(String code) async {
    final result = await _post(origin, 'mfa', {'mfaToken':_challenge, 'code':code.trim()});
    final cookies = result.cookies.where((c) => c.name == 'dsh_hub_session').toList();
    if (cookies.length != 1 || cookies.single.value.isEmpty ||
        !cookies.single.httpOnly || cookies.single.domain != null ||
        cookies.single.path != '/' || (cookies.single.secure && origin.scheme != 'https') ||
        (cookies.single.maxAge ?? 1) <= 0) {
      throw const FormatException('设备未签发有效登录，请重新连接');
    }
    final cookie = cookies.single;
    return HubDevice(origin, () => DshRpcConnection._hub(origin, '${cookie.name}=${cookie.value}'));
  }

  static Future<({Map data, List<Cookie> cookies})> _post(
    Uri origin, String step, Map<String,String> body,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      return await (() async {
        final req = await client.postUrl(origin.resolve('/remote-web/$step'));
        req.followRedirects = false;
        req.headers.contentType = ContentType.json;
        req.headers.set('Origin', origin.origin);
        req.add(utf8.encode(jsonEncode(body)));
        final response = await req.close();
        final bytes = BytesBuilder();
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 65536) throw const FormatException();
          bytes.add(chunk);
        }
        final data = jsonDecode(utf8.decode(bytes.takeBytes()));
        if (response.statusCode != 200 || data is! Map || data['ok'] != true) {
          if (data is Map && data['code'] == 'auth-totp-required') {
            throw const DshRpcException('hub/setup', '请先在目标设备绑定两步验证');
          }
          throw DshRpcException('hub/login', step == 'login' ? '登录失败，请检查账号、密码和守卫地址' : '验证失败，请检查动态码或重新登录');
        }
        return (data:data, cookies:response.cookies);
      })().timeout(const Duration(seconds: 15));
    } on DshRpcException {
      rethrow;
    } on Object {
      throw const DshRpcException('hub/unavailable', '无法连接，请检查守卫地址、网络和证书');
    } finally {
      client.close(force:true);
    }
  }
}

class HubDevice {
  const HubDevice(this.origin, this.open);
  final Uri origin;
  final DshRpcConnection Function() open;
}
