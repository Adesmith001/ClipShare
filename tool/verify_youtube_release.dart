import 'dart:io';

import 'package:clipshare/diagnostics.dart';
import 'package:clipshare/social_video.dart';

/// A real combined audio/video download must work before a TestFlight release.
Future<void> main() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final media = await resolveSocialVideo(
      Uri.https('www.youtube.com', '/watch', {'v': 'jNQXAC9IVRw'}),
    ).timeout(const Duration(seconds: 60));
    if (media.items.length != 1) throw const FormatException();
    final request = await client.getUrl(media.items.single.url);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final response = await request.close().timeout(const Duration(seconds: 20));
    final bytes = await response.first.timeout(const Duration(seconds: 20));
    if (!const {200, 206}.contains(response.statusCode) ||
        response.headers.contentType?.mimeType != 'video/mp4' ||
        bytes.length < 8 ||
        String.fromCharCodes(bytes.sublist(4, 8)) != 'ftyp') {
      throw const FormatException();
    }
    stdout.writeln('YouTube release check: combined MP4 download passed.');
  } catch (error) {
    final code = error is ResolutionFailure
        ? error.code
        : 'download_unverified';
    stderr.writeln(
      'YouTube release check failed ($code). TestFlight upload blocked.',
    );
    exitCode = 1;
  } finally {
    client.close(force: true);
  }
}
