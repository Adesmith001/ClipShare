import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipshare/media_merge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manifest = Uri.parse('https://publisher.example/film.clipshare.json');
  const data = {
    'version': 1,
    'downloadEnabled': true,
    'video': 'video.mp4',
    'audio': 'audio.m4a',
  };

  test('publisher must enable downloading and supply same-origin tracks', () {
    final tracks = parseTrackManifest(manifest, data);
    expect(tracks.video.path, '/video.mp4');
    expect(tracks.audio.path, '/audio.m4a');
    for (final invalid in [
      {...data, 'downloadEnabled': false},
      {...data, 'video': 'https://other.example/video.mp4'},
      {...data, 'audio': 'http://publisher.example/audio.m4a'},
      {...data, 'audio': 'video.mp4'},
    ]) {
      expect(
        () => parseTrackManifest(manifest, invalid),
        throwsFormatException,
      );
    }
  });

  test('one manifest downloads both authorized tracks and invokes the native merger', () async {
    final video = await File('test/fixtures/media_merge/video.mp4')
        .readAsBytes();
    final audio = await File('test/fixtures/media_merge/audio.m4a')
        .readAsBytes();
    final requests = <Uri>[];
    final paths = <String>[];
    const channel = MethodChannel('clipshare/media_merge');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'mergeAndSave');
      final args = Map<String, String>.from(call.arguments as Map);
      paths.addAll(args.values);
      expect(await File(args['video']!).readAsBytes(), video);
      expect(await File(args['audio']!).readAsBytes(), audio);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final success = await HttpOverrides.runZoned(
      () async {
        final tracks = await resolveTrackManifest(manifest);
        return downloadAndMergeTracks(tracks.video, tracks.audio);
      },
      createHttpClient: (_) => _Client(requests, {
        '/film.clipshare.json': utf8.encode(jsonEncode(data)),
        '/video.mp4': video,
        '/audio.m4a': audio,
      }),
    );
    expect(success, isTrue);
    expect(requests.map((uri) => uri.path), [
      '/film.clipshare.json',
      '/video.mp4',
      '/audio.m4a',
    ]);
    expect(paths, hasLength(2));
    for (final path in paths) {
      expect(await File(path).exists(), isFalse);
    }
  });

  test('tracks filed into the library invoke mergeAndSaveToLibrary', () async {
    final video = await File('test/fixtures/media_merge/video.mp4')
        .readAsBytes();
    final requests = <Uri>[];
    Map<dynamic, dynamic>? received;
    const channel = MethodChannel('clipshare/media_merge');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'mergeAndSaveToLibrary');
      received = Map<dynamic, dynamic>.from(call.arguments as Map);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final success = await HttpOverrides.runZoned(
      () => downloadAndMergeTracks(
        Uri.parse(
          'https://r1.googlevideo.com/videoplayback?mime=video%2Fmp4&c=VISIONOS',
        ),
        Uri.parse(
          'https://r1.googlevideo.com/videoplayback?mime=audio%2Fmp4&c=VISIONOS',
        ),
        librarySource: Uri.parse(
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        ),
        librarySharedSource: Uri.parse('https://youtu.be/dQw4w9WgXcQ'),
        libraryTitle: 'A film',
        librarySlot: 0,
      ),
      createHttpClient: (_) => _Client(requests, {'/videoplayback': video}),
    );
    expect(success, isTrue);
    expect(received?['source'], 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    expect(received?['sharedSource'], 'https://youtu.be/dQw4w9WgXcQ');
    expect(received?['title'], 'A film');
    expect(received?['slot'], '0');
    expect(received?.containsKey('folder'), isFalse);
    expect(received?.containsKey('position'), isFalse);
  });
}

class _Client extends Fake implements HttpClient {
  _Client(this.requests, this.responses);
  final List<Uri> requests;
  final Map<String, List<int>> responses;
  @override
  set connectionTimeout(Duration? value) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requests.add(url);
    return _Request(responses[url.path]!);
  }

  @override
  void close({bool force = false}) {}
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.bytes);
  final List<int> bytes;
  @override
  final headers = _Headers();
  @override
  set followRedirects(bool value) {}
  @override
  Future<HttpClientResponse> close() async => _Response(bytes);
}

class _Headers extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Response extends Fake implements HttpClientResponse {
  _Response(this.bytes);
  final List<int> bytes;
  @override
  bool get isBroadcast => false;
  @override
  Stream<List<int>> timeout(
    Duration timeLimit, {
    void Function(EventSink<List<int>> sink)? onTimeout,
  }) => Stream.value(bytes).timeout(timeLimit, onTimeout: onTimeout);
  @override
  bool get isRedirect => false;
  @override
  int get statusCode => 200;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}
