// The update sources DS Pro ships: GitHub Releases of jeremy-lee-real/ds-pro
// itself, no copy of the upstream project's files, and the public GitHub
// accelerators for both the release manifest/API and the download. The GitHub
// API and the accelerators take over when no official manifest answers.

import 'dart:convert';

import 'package:dsh_app/update/checker.dart';
import 'package:dsh_app/update/release.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _repo = 'jeremy-lee-real/ds-pro';
const _api = 'https://api.github.com/repos/$_repo/releases/latest';
const _manifest = 'https://github.com/$_repo/releases/latest/download/update.json';
const _apk = 'DS-Pro-0.9.0-arm64.apk';
const _githubApk = 'https://github.com/$_repo/releases/download/v0.9.0/$_apk';
const _mirror = 'https://dl.example.com';
const _mirrorFeed = '$_mirror/update.json';
const _mirrorApk = '$_mirror/download/0.9.0/$_apk';

void main() {
  group('defaults', () {
    final sources = buildUpdateSources();

    test('GitHub Releases, then the accelerators; no upstream copy, no beta channel', () {
      expect(sources.channel, isNull);
      expect(sources.feed, isNull);
      expect(sources.mirrors.map((m) => m.id), ['github', 'ghfast', 'gh-proxy']);
      final endpoints = sources.metadataEndpoints();
      expect(endpoints.map((e) => e.id), [
        'manifest:github',
        'api',
        'manifest:ghfast',
        'manifest:gh-proxy',
        'api:ghfast',
        'api:gh-proxy',
      ]);
      expect(endpoints.map((e) => e.url.toString()), [
        _manifest,
        _api,
        'https://ghfast.top/$_manifest',
        'https://gh-proxy.com/$_manifest',
        'https://ghfast.top/$_api',
        'https://gh-proxy.com/$_api',
      ]);
      expect(endpoints.every((e) => e.headers.isEmpty), isTrue);
      final urls = sources.downloadUrls([Uri.parse(_githubApk)]);
      expect(urls.map((u) => u.url.toString()), [
        _githubApk,
        'https://ghfast.top/$_githubApk',
        'https://gh-proxy.com/$_githubApk',
      ]);
      expect(urls.first.label, 'GitHub');
      expect(urls.every((u) => u.headers.isEmpty), isTrue);
    });

    test('the shipped configuration is the defaults', () {
      final shipped = defaultUpdateSources();
      expect(shipped.channel, isNull);
      expect(shipped.feed, isNull);
      expect(shipped.mirrors.map((m) => m.id), sources.mirrors.map((m) => m.id));
      expect(shipped.metadataEndpoints().map((e) => e.id), sources.metadataEndpoints().map((e) => e.id));
    });

    test('when no official manifest answers, the API and the accelerators are asked together', () {
      expect(sources.fallbackEndpoints().map((e) => e.id), [
        'api',
        'manifest:ghfast',
        'manifest:gh-proxy',
        'api:ghfast',
        'api:gh-proxy',
      ]);
      expect(sources.fallbackEndpoints(preferred: 'api:gh-proxy').map((e) => e.id), [
        'api:gh-proxy',
        'api',
        'manifest:ghfast',
        'manifest:gh-proxy',
        'api:ghfast',
      ]);
    });

    test('an accelerator that worked last time is not moved ahead of the official manifest', () {
      expect(sources.metadataEndpoints(preferred: 'api:gh-proxy').first.id, 'manifest:github');
    });

    test('what worked last time is put first among the accelerators', () {
      expect(sources.metadataEndpoints(preferred: 'manifest:gh-proxy').map((e) => e.id), [
        'manifest:github',
        'api',
        'manifest:gh-proxy',
        'manifest:ghfast',
        'api:ghfast',
        'api:gh-proxy',
      ]);
    });

    test('the GitHub API answers: its APK URL is used', () async {
      final http = FakeHttp({_api: (_, _) => textResponse(fixture('github_release.json'))});
      final result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_manifest, _api, 'https://ghfast.top/$_manifest', 'https://gh-proxy.com/$_manifest',
          'https://ghfast.top/$_api', 'https://gh-proxy.com/$_api']);
      final found = result as CheckFound;
      expect(found.endpoint.id, 'api');
    });

    test('github.com is blocked: the relayed API through an accelerator still finds the release', () async {
      final release = {
        'tag_name': 'v0.9.0',
        'name': 'DS Pro 0.9.0',
        'draft': false,
        'assets': [
          {
            'name': _apk,
            'browser_download_url': _githubApk,
            'size': 1,
            'digest': 'sha256:${List.filled(32, 'ab').join()}',
          },
        ],
      };
      final http = FakeHttp({
        'https://gh-proxy.com/$_api': (_, _) => textResponse(jsonEncode(release)),
      });
      final result = await UpdateChecker(http: http, sources: sources).check();
      final found = result as CheckFound;
      expect(found.endpoint.id, 'api:gh-proxy');
      expect(http.urls, contains('https://gh-proxy.com/$_api'));
    });
  });

  group('another copy of the release files (DSH_UPDATE_MIRROR)', () {
    final sources = buildUpdateSources(mirror: '$_mirror/');

    test('its update.json comes first, then GitHub; downloads try it first', () {
      expect(sources.feed.toString(), _mirrorFeed);
      expect(sources.mirrors.map((m) => m.id), ['dshgo', 'github', 'ghfast', 'gh-proxy']);
      final urls = sources.downloadUrls([Uri.parse(_githubApk)]);
      expect(urls.map((u) => u.url.toString()), [
        _mirrorApk,
        _githubApk,
        'https://ghfast.top/$_githubApk',
        'https://gh-proxy.com/$_githubApk',
      ]);
      expect(urls.first.label, 'dl.example.com');
    });

    test('a manifest from the mirror: its URL first, no duplicate', () {
      final urls = sources.downloadUrls([Uri.parse(_mirrorApk), Uri.parse(_githubApk)]);
      expect(urls.map((u) => u.url.toString()), [
        _mirrorApk,
        _githubApk,
        'https://ghfast.top/$_githubApk',
        'https://gh-proxy.com/$_githubApk',
      ]);
    });

    test('whatever worked last still moves to the front', () {
      final urls = sources.downloadUrls([Uri.parse(_githubApk)], preferredMirror: 'github');
      expect(urls.first.url.toString(), _githubApk);
      expect(urls[1].url.toString(), _mirrorApk);
    });

    test('checksums go through the mirror too', () {
      final sums = githubReleaseAsset('v0.9.0', checksumsName);
      expect(sources.downloadUrls([sums]).first.url.toString(), '$_mirror/download/0.9.0/SHA256SUMS');
    });

    test('the mirror answers: its APK URL, nothing else asked', () async {
      final manifest = jsonEncode({
        'schema': 1,
        'version': '0.9.0+10251518',
        'tag': 'v0.9.0',
        'assets': {
          'arm64': {'name': _apk, 'size': 185254217, 'sha256': '1c' * 32, 'url': _mirrorApk},
        },
      });
      final http = FakeHttp({_mirrorFeed: (_, _) => textResponse(manifest)});
      final result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_mirrorFeed, _manifest]);
      final found = result as CheckFound;
      expect(found.endpoint.id, 'feed');
      expect(found.release.apks[ApkFlavor.arm64]!.url.toString(), _mirrorApk);
    });

    test('the mirror is down or answers with an error page: GitHub answers', () async {
      var http = FakeHttp({_manifest: (_, _) => textResponse(fixture('update.json'))});
      var result = await UpdateChecker(http: http, sources: sources).check();
      expect(http.urls, [_mirrorFeed, _manifest]);
      expect((result as CheckFound).endpoint.id, 'manifest:github');

      http = FakeHttp({
        _mirrorFeed: (_, _) => textResponse('<html>502</html>', status: 502),
        _manifest: (_, _) => textResponse(fixture('update.json')),
      });
      result = await UpdateChecker(http: http, sources: sources).check();
      expect((result as CheckFound).endpoint.id, 'manifest:github');
    });
  });

  group('mirrors only map what they serve', () {
    final copy = UpdateMirror.selfHosted(_mirror);
    const accelerator = UpdateMirror(id: 'a', label: 'a.example', prefix: 'https://a.example/');

    test('a copy of the release files: tagged release files only', () {
      expect(
        copy.rewrite(githubReleaseAsset('v1.3.0-beta.1', 'dsh-go-1.3.0-beta.1-x64.apk')).toString(),
        '$_mirror/download/1.3.0-beta.1/dsh-go-1.3.0-beta.1-x64.apk',
      );
      expect(copy.rewrite(githubLatestAsset(updateManifestName)), isNull);
      expect(copy.rewrite(githubReleaseAsset('0.9.0', _apk)), isNull);
      expect(copy.rewrite(Uri.parse('https://github.com/someone/else/releases/download/v1.0.0/a.apk')), isNull);
      expect(copy.rewrite(Uri.parse(_mirrorApk)), isNull);
      expect(copy.rewriteApi(Uri.parse(_api)), isNull);
    });

    test('an accelerator relays GitHub files and the API', () {
      expect(accelerator.rewrite(Uri.parse(_githubApk)).toString(), 'https://a.example/$_githubApk');
      expect(accelerator.rewriteApi(Uri.parse(_api)).toString(), 'https://a.example/$_api');
      expect(accelerator.rewriteApi(Uri.parse(_githubApk)), isNull);
      expect(UpdateMirror.github.rewriteApi(Uri.parse(_api)), isNull);
    });
  });

  group('overrides', () {
    test('another feed; downloads still try our copy first', () {
      final sources = buildUpdateSources(feed: 'https://update.example.com/dsh/update.json');
      expect(sources.feed.toString(), 'https://update.example.com/dsh/update.json');
      expect(sources.metadataEndpoints().first.id, 'feed');
      expect(sources.mirrors.first.id, 'github');
      expect(buildUpdateSources(feed: '').feed, isNull);
      expect(buildUpdateSources(mirror: _mirror, feed: '').feed, isNull);
    });

    test('no copy at all: GitHub Releases only', () {
      final sources = buildUpdateSources(mirror: '');
      expect(sources.feed, isNull);
      expect(sources.mirrors.map((m) => m.id), ['github', 'ghfast', 'gh-proxy']);
      expect(sources.metadataEndpoints().map((e) => e.id).take(2), ['manifest:github', 'api']);
    });

    test('accelerators replaced or dropped', () {
      expect(buildUpdateSources(accelerators: 'https://a.example/').mirrors.map((m) => m.id), [
        'github',
        'custom0',
      ]);
      expect(buildUpdateSources(accelerators: '').mirrors.map((m) => m.id), ['github']);
    });
  });
}