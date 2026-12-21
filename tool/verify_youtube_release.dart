import 'dart:io';

import 'package:clipshare/diagnostics.dart';
import 'package:clipshare/social_video.dart';

/// Optional live diagnostic for YouTube MP4 stream availability.
Future<void> main() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final media = await resolveSocialVideo(
      Uri.https('www.youtube.com', '/watch', {'v': 'jNQXAC9IVRw'}),
    ).timeout(const Duration(seconds: 60));
    if (media.items.length != 1) throw const FormatException();
    final item = media.items.single;
    Future<void> probe(Uri url, String mime) async {
      if (!isYouTubeTrack(url, mime)) throw const FormatException();
      final request = await client.getUrl(url);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
      final userAgent = youTubeUserAgent(url);
      if (userAgent != null) {
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final bytes = await response.first.timeout(const Duration(seconds: 20));
      if (!const {200, 206}.contains(response.statusCode) ||
          response.headers.contentType?.mimeType != mime ||
          bytes.length < 8 ||
          String.fromCharCodes(bytes.sublist(4, 8)) != 'ftyp') {
        throw const FormatException();
      }
    }

    await probe(item.url, 'video/mp4');
    if (item.audio case final Uri audio) {
      await probe(audio, 'audio/mp4');
    }
    stdout.writeln('YouTube live stream check passed.');
  } catch (error) {
    final code = error is ResolutionFailure
        ? error.code
        : 'download_unverified';
    stderr.writeln('YouTube live diagnostic failed ($code).');
    exitCode = 1;
  } finally {
    client.close(force: true);
  }
}
