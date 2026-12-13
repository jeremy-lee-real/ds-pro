import 'package:dsh_app/update/checker.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _repo = 'jeremy-lee-real/ds-pro';
const _mirrors = [
  UpdateMirror.github,
  UpdateMirror(id: 'm1', label: 'mirror-one.example', prefix: 'https://mirror-one.example/'),
  UpdateMirror(id: 'm2', label: 'mirror-two.example', prefix: 'https://mirror-two.example/'),
];

const _api = 'https://api.github.com/repos/$_repo/releases/latest';
const _manifest = 'https://github.com/$_repo/releases/latest/download/update.json';
const _m1 = 'https://mirror-one.example/$_manifest';
const _m2 = 'https://mirror-two.example/$_manifest';
const _api1 = 'https://mirror-one.example/$_api';
const _api2 = 'https://mirror-two.example/$_api';
const _feed = 'https://update.example.com/dsh/update.json';

const _stale = '{"schema":1,"version":"1.0.4+10310405","tag":"v1.0.4",'
    '"assets":{"arm64":{"name":"dsh-go-1.0.4-arm64.apk","size":14,'
    '"sha256":"3a8498bcf7d895bac5c9f2f02829c9ec7064cd8bc7ef9f1792f28277d44839f2"}}}';

void main() {
  group('source order', () {
    const sources = UpdateSources(mirrors: _mirrors);

    test('metadata: GitHub\'s update.json, the direct API, then the accelerators\' manifest and API', () {
      expect(sources.metadataEndpoints().map((e) => e.url.toString()), [
        _manifest,
        _api,
        _m1,
        _m2,
        _api1,
        _api2,
      ]);
      expect(sources.metadataEndpoints().map((e) => e.id), [
        'manifest:github',
        'api',
        'manifest:m1',
        'manifest:m2',
        'api:m1',
        'api:m2',
      ]);
    });

    test('a self-hosted feed goes first', () {
      final withFeed = UpdateSources(feed: Uri.parse(_feed), mirrors: _mirrors);
      expect(withFeed.metadataEndpoints().first.url.toString(), _feed);
      expect(withFeed.metadataEndpoints(), hasLength(7));
      expect(withFeed.fallbackEndpoints().map((e) => e.id), ['api', 'manifest:m1', 'manifest:m2', 'api:m1', 'api:m2']);
    });

    test('what answered last time goes first among the accelerators; the official manifest stays first', () {
      expect(sources.metadataEndpoints(preferred: 'manifest:m2').map((e) => e.id), [
        'manifest:github',
        'api',
        'manifest:m2',
        'manifest:m1',
        'api:m1',
        'api:m2',
      ]);
      expect(sources.fallbackEndpoints(preferred: 'manifest:m2').map((e) => e.id), [
        'manifest:m2',
        'api',
        'manifest:m1',
        'api:m1',
        'api:m2',
      ]);
      expect(sources.fallbackEndpoints(preferred: 'api:m2').first.id, 'api:m2');
      expect(sources.metadataEndpoints(preferred: 'gone').first.id, 'manifest:github');
    });

    test('downloads: each GitHub URL through every mirror, preferred mirror first, others as they are', () {
      final asset = Uri.parse('https://github.com/jeremy-lee-real/ds-pro/releases/download/v1.2.0/a.apk');
      final cdn = Uri.parse('https://cdn.example.com/a.apk');
      final urls = sources.downloadUrls([cdn, asset, asset], preferredMirror: 'm1');
      expect(urls.map((u) => u.url.toString()), [
        'https://cdn.example.com/a.apk',
        'https://mirror-one.example/$asset',
        '$asset',
        'https://mirror-two.example/$asset',
      ]);
      expect(urls.map((u) => u.mirrorId), [null, 'm1', 'github', 'm2']);
      expect(urls[1].label, 'mirror-one.example');
    });
  });

  group('checker', () {
    test('an official manifest answers: nothing else is asked', () async {
      final http = FakeHttp({_manifest: (_, _) => textResponse(fixture('update.json'))});
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      expect(http.urls, [_manifest]);
      final found = result as CheckFound;
      expect(found.endpoint.id, 'manifest:github');
      expect(found.release.version.toString(), '1.2.0+7');
    });

    test('a self-hosted feed answers: nothing else is asked', () async {
      final http = FakeHttp({_feed: (_, _) => textResponse(fixture('update.json'))});
      final result = await UpdateChecker(
        http: http,
        sources: UpdateSources(feed: Uri.parse(_feed), mirrors: _mirrors),
      ).check();
      expect(http.urls, [_feed, _manifest]);
      expect((result as CheckFound).endpoint.id, 'feed');
    });

    test('github.com is unreachable: the API and the accelerators are asked together, one mirror answers', () async {
      final http = FakeHttp({_m1: (_, _) => textResponse(fixture('update.json'))});
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      expect(http.urls, [_manifest, _api, _m1, _m2, _api1, _api2]);
      final found = result as CheckFound;
      expect(found.endpoint.id, 'manifest:m1');
      expect(found.endpoint.mirrorId, 'm1');
    });

    test('the direct GitHub API answers; GitHub headers are sent to it and to its relays', () async {
      final http = FakeHttp({_api: (_, _) => textResponse(fixture('github_release.json'))});
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      expect((result as CheckFound).endpoint.id, 'api');
      final apiRequest = http.requests.firstWhere((r) => r.$1.toString() == _api);
      expect(apiRequest.$2['accept'], 'application/vnd.github+json');
      final manifestRequest = http.requests.firstWhere((r) => r.$1.toString() == _manifest);
      expect(manifestRequest.$2['accept'], 'application/json');
    });

    test('a relayed API answer counts like the direct one', () async {
      final http = FakeHttp({_api2: (_, _) => textResponse(fixture('github_release.json'))});
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      final found = result as CheckFound;
      expect(found.endpoint.id, 'api:m2');
      expect(found.endpoint.mirrorId, 'm2');
    });

    test('starts with what worked last time among the fallbacks', () async {
      final http = FakeHttp({_m2: (_, _) => textResponse(fixture('update.json'))});
      final result = await UpdateChecker(
        http: http,
        sources: const UpdateSources(mirrors: _mirrors),
      ).check(preferred: 'manifest:m2');
      expect(http.urls, [_manifest, _m2, _api, _m1, _api1, _api2]);
      expect((result as CheckFound).endpoint.id, 'manifest:m2');
    });

    test('a source stuck on an older release does not hide a newer one', () async {
      final http = FakeHttp({
        _m1: (_, _) => textResponse(_stale),
        _api: (_, _) => textResponse(fixture('github_release.json')),
      });
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check(
        preferred: 'manifest:m1',
      );
      expect(result, isA<CheckFound>());
      expect((result as CheckFound).release.version.toString(), startsWith('1.2.0'));
      expect(http.urls.first, _manifest);
      expect(http.urls, contains(_api));
    });

    test('nothing newer anywhere: the newest answer is returned, not a failure', () async {
      final http = FakeHttp({
        _api: (_, _) => textResponse(_stale),
        _manifest: (_, _) => textResponse(_stale),
      });
      final result = await UpdateChecker(http: http, sources: const UpdateSources()).check();
      expect(result, isA<CheckFound>());
      expect((result as CheckFound).release.version.toString(), '1.0.4+10310405');
    });

    test('a mirror answering 200 with an HTML page is skipped', () async {
      final http = FakeHttp({
        _m1: (_, _) => textResponse('<html>blocked</html>'),
        _m2: (_, _) => textResponse(fixture('update.json')),
      });
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      expect((result as CheckFound).endpoint.id, 'manifest:m2');
    });

    test('no release yet / private repository: 404 everywhere', () async {
      final http = FakeHttp({
        _api: (_, _) => textResponse('{"message":"Not Found"}', status: 404),
        _manifest: (_, _) => textResponse('{"message":"Not Found"}', status: 404),
        _m1: (_, _) => textResponse('{"message":"Not Found"}', status: 404),
        _m2: (_, _) => textResponse('{"message":"Not Found"}', status: 404),
        _api1: (_, _) => textResponse('{"message":"Not Found"}', status: 404),
        _api2: (_, _) => textResponse('{"message":"Not Found"}', status: 404),
      });
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      final failed = result as CheckFailed;
      expect(failed.failure, CheckFailure.noRelease);
      expect(failed.attempts.map((a) => a.$1), [
        'manifest:github',
        'api',
        'manifest:m1',
        'manifest:m2',
        'api:m1',
        'api:m2',
      ]);
    });

    test('rate limiting is reported over network errors', () async {
      final http = FakeHttp({_api: (_, _) => textResponse('', status: 429)});
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      expect((result as CheckFailed).failure, CheckFailure.rateLimited);
    });

    test('offline: every endpoint unreachable', () async {
      final http = FakeHttp();
      final result = await UpdateChecker(http: http, sources: const UpdateSources(mirrors: _mirrors)).check();
      expect((result as CheckFailed).failure, CheckFailure.network);
      expect(http.urls, hasLength(6));
    });

    test('a 403 without the rate-limit header is not called rate limiting', () async {
      final http = FakeHttp({_api: (_, _) => textResponse('{"message":"Forbidden"}', status: 403)});
      final result = await UpdateChecker(http: http, sources: const UpdateSources()).check();
      expect((result as CheckFailed).failure, CheckFailure.badResponse);
    });
  });
}