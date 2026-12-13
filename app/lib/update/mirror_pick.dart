// Which mirror a download starts from. github.com itself is slow or blocked on
// many networks, and an accelerator that is slow to answer is not one to spend
// a whole APK on: every candidate gets a one-byte range request and the first
// that answers is where the download goes. The full download still falls
// through the other candidates if the chosen one drops.

import 'dart:async';
import 'dart:io';

import 'update_config.dart';
import 'update_http.dart';

/// The first of [urls] that answers a one-byte range request, or null when
/// none did (the download then tries them in their configured order).
///
/// The request only waits for response headers; its body is dropped at once,
/// so a server that ignores `Range` cannot turn this into a full download.
Future<DownloadUrl?> pickFastestSource(
  UpdateHttp http,
  List<DownloadUrl> urls, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (urls.length <= 1) return urls.firstOrNull;
  final picked = Completer<DownloadUrl?>();
  final probes = [
    for (final url in urls)
      _probe(http, url, timeout).then((ok) {
        if (ok && !picked.isCompleted) picked.complete(url);
      }),
  ];
  unawaited(
    Future.wait(probes).then((_) {
      if (!picked.isCompleted) picked.complete(null);
    }),
  );
  return picked.future;
}

Future<bool> _probe(UpdateHttp http, DownloadUrl url, Duration timeout) async {
  try {
    final response = await http.get(
      url.url,
      headers: {...url.headers, 'accept-encoding': 'identity', 'range': 'bytes=0-0'},
      timeout: timeout,
    );
    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    // A proxy that cannot reach the file may answer 200 with an HTML page.
    // Only a 206, or a 200 that is not HTML, is a usable APK source.
    final ok = response.status == HttpStatus.partialContent ||
        (response.status == HttpStatus.ok && !contentType.contains('text/html'));
    final body = response.body.listen(null, onError: (Object _) {}, cancelOnError: true);
    unawaited(body.cancel().catchError((Object _) {}));
    return ok;
  } on Object {
    return false;
  }
}