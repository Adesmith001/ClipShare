import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipshare/social_video.dart';
import 'package:clipshare/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'X 403 resolves through public metadata and keeps trusted CDN media',
    () async {
      final requests = <Uri>[];
      final resolved = await HttpOverrides.runZoned(
        () => resolveSocialVideo(
          Uri.parse('https://x.com/name/status/123?s=private'),
        ),
        createHttpClient: (_) => _Client({
          'tweet': {
            'id': '123',
            'text': 'A clip',
            'media': {
              'all': [
                {'type': 'video', 'url': 'https://video.twimg.com/clip.mp4'},
                {'type': 'photo', 'url': 'https://pbs.twimg.com/media/pic.jpg'},
                {'type': 'video', 'url': 'https://evil.example/clip.mp4'},
              ],
            },
          },
        }, requests.add),
      );
      expect(requests.map((u) => u.host), [
        'cdn.syndication.twimg.com',
        'api.fxtwitter.com',
      ]);
      expect(requests.last.toString(), 'https://api.fxtwitter.com/status/123');
      expect(resolved.items.map((i) => i.url.host), [
        'video.twimg.com',
        'pbs.twimg.com',
      ]);
      expect(resolved.title, 'A clip');
    },
  );
  test('X fallback rejects a different post identity', () async {
    await expectLater(
      HttpOverrides.runZoned(
        () => resolveSocialVideo(Uri.parse('https://x.com/name/status/123')),
        createHttpClient: (_) => _Client({
          'tweet': {'id': '456'},
        }, (_) {}),
      ),
      throwsA(isA<ResolutionFailure>()),
    );
  });
}

class _Headers extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  String? value(String name) => null;
}

class _Client extends Fake implements HttpClient {
  _Client(this.response, this.onRequest);
  final Object response;
  final void Function(Uri) onRequest;
  @override
  set connectionTimeout(Duration? value) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    onRequest(url);
    return _Request(
      response,
      url.host == "cdn.syndication.twimg.com" ? 403 : 200,
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response, this.status);
  final int status;
  final Object response;
  @override
  final headers = _Headers();
  @override
  set followRedirects(bool value) {}
  @override
  Future<HttpClientResponse> close() async => _Response(response, status);
}

class _Response extends Fake implements HttpClientResponse {
  _Response(this.response, this.status);
  final int status;
  final Object response;
  @override
  bool get isBroadcast => false;
  @override
  int get statusCode => status;
  @override
  final headers = _Headers();
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(utf8.encode(jsonEncode(response))).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}
