// A download starts from the mirror that answers a one-byte range request
// first; one that throws, 404s or hangs is not where an APK goes.

import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/update/mirror_pick.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:dsh_app/update/update_http.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

final _github = DownloadUrl(
  Uri.parse('https://github.com/jeremy-lee-real/ds-pro/releases/download/v1.2.0/DS-Pro-1.2.0-arm64.apk'),
  mirrorId: 'github',
  label: 'GitHub',
);
final _ghfast = DownloadUrl(
  Uri.parse('https://ghfast.top/https://github.com/jeremy-lee-real/ds-pro/releases/download/v1.2.0/DS-Pro-1.2.0-arm64.apk'),
  mirrorId: 'ghfast',
  label: 'ghfast.top',
);
final _ghProxy = DownloadUrl(
  Uri.parse(
    'https://gh-proxy.com/https://github.com/jeremy-lee-real/ds-pro/releases/download/v1.2.0/DS-Pro-1.2.0-arm64.apk',
  ),
  mirrorId: 'gh-proxy',
  label: 'gh-proxy.com',
);

UpdateHttpResponse _answered() =>
    UpdateHttpResponse(status: HttpStatus.partialContent, headers: {'content-range': 'bytes 0-0/100'}, body: Stream.value(Uint8List(1)));

void main() {
  test('picks the mirror that answers the range request', () async {
    final http = FakeHttp({_ghfast.url.toString(): (_, _) => _answered()});
    expect(await pickFastestSource(http, [_github, _ghfast, _ghProxy]), _ghfast);
    expect(http.requests.map((r) => r.$1.toString()), containsAll([_github.url.toString(), _ghProxy.url.toString()]));
    expect(http.requests.every((r) => r.$2['range'] == 'bytes=0-0'), isTrue);
    expect(http.requests.every((r) => r.$2['accept-encoding'] == 'identity'), isTrue);
  });

  test('a direct 200 answer counts too (a server that ignores Range)', () async {
    final http = FakeHttp({
      _github.url.toString(): (_, _) => UpdateHttpResponse(status: HttpStatus.ok, body: Stream.value(Uint8List(1))),
    });
    expect(await pickFastestSource(http, [_github, _ghfast]), _github);
  });

  test('a token on the source URL goes with the probe and nowhere else', () async {
    final beta = DownloadUrl(
      Uri.parse('https://go.example/beta/1.2.0/DS-Pro-1.2.0-arm64.apk'),
      mirrorId: null,
      label: 'go.example',
      headers: {'authorization': 'Bearer secret'},
    );
    final http = FakeHttp({beta.url.toString(): (_, _) => _answered()});
    expect(await pickFastestSource(http, [beta, _github]), beta);
    final request = http.requests.firstWhere((r) => r.$1.toString() == beta.url.toString());
    expect(request.$2['authorization'], 'Bearer secret');
    expect(http.requests.every((r) => r.$1.toString() == beta.url.toString() || r.$2['authorization'] == null), isTrue);
  });

  test('nothing answers: null, so the download tries the configured order', () async {
    final http = FakeHttp();
    expect(await pickFastestSource(http, [_github, _ghfast]), isNull);
    expect(http.requests, hasLength(2));
  });

  test('one source: no probe request', () async {
    final http = FakeHttp();
    expect(await pickFastestSource(http, [_ghfast]), _ghfast);
    expect(http.requests, isEmpty);
  });

  test('a 404 or HTML error page is not a source', () async {
    final http = FakeHttp({
      _github.url.toString(): (_, _) => UpdateHttpResponse(
        status: HttpStatus.ok,
        headers: {'content-type': 'text/html; charset=utf-8'},
        body: Stream.value(Uint8List.fromList('<html>blocked</html>'.codeUnits)),
      ),
      _ghfast.url.toString(): (_, _) => UpdateHttpResponse(status: HttpStatus.forbidden, body: const Stream.empty()),
    });
    expect(await pickFastestSource(http, [_github, _ghfast]), isNull);
  });
}