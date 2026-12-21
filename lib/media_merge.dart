import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'social_video.dart';

Uri? directTrackLink(String text) {
  final uri = Uri.tryParse(text.trim());
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

class TrackHttpFailure implements Exception {
  const TrackHttpFailure(this.status);
  final int status;
}

Future<void> _downloadTrack(
  HttpClient client,
  Uri url,
  File file, {
  bool Function(Uri)? validate,
}) async {
  if (validate != null && !validate(url)) throw const FormatException();
  for (var redirects = 0; redirects < 5; redirects++) {
    final request = await client
        .getUrl(url)
        .timeout(const Duration(seconds: 30));
    request.followRedirects = false;
    // Signed YouTube URLs refuse requests whose User-Agent does not match
    // the client profile that resolved them (HTTP 403).
    final userAgent = youTubeUserAgent(url);
    if (userAgent != null) {
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    }
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.isRedirect) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>();
      if (location == null) throw const FormatException();
      final next = directTrackLink(url.resolve(location).toString());
      if (next == null || (validate != null && !validate(next))) {
        throw const FormatException();
      }
      url = next;
      continue;
    }
    if (response.statusCode != HttpStatus.ok) {
      throw TrackHttpFailure(response.statusCode);
    }
    final sink = file.openWrite();
    try {
      await sink.addStream(response.timeout(const Duration(seconds: 30)));
    } finally {
      await sink.close();
    }
    if (await file.length() == 0) throw const FormatException();
    return;
  }
  throw const FormatException();
}

typedef DownloadTracks = ({Uri video, Uri audio});

bool isTrackManifest(Uri? uri) =>
    uri != null &&
    directTrackLink(uri.toString()) != null &&
    uri.path.endsWith('.clipshare.json');

/// Publisher manifests explicitly advertise downloads from their own origin.
DownloadTracks parseTrackManifest(Uri manifest, Object? data) {
  if (!isTrackManifest(manifest) ||
      data is! Map ||
      data['downloadEnabled'] != true ||
      data['version'] != 1) {
    throw const FormatException('Unsupported track manifest.');
  }
  Uri track(String key) {
    final value = data[key];
    final url = value is String
        ? directTrackLink(manifest.resolve(value).toString())
        : null;
    if (url == null || url.origin != manifest.origin) {
      throw const FormatException('Download source must match the publisher.');
    }
    return url;
  }

  final video = track('video');
  final audio = track('audio');
  if (video == audio ||
      !video.path.toLowerCase().endsWith('.mp4') ||
      !audio.path.toLowerCase().endsWith('.m4a')) {
    throw const FormatException('Expected separate MP4 and AAC tracks.');
  }
  return (video: video, audio: audio);
}

Future<DownloadTracks> resolveTrackManifest(Uri url) async {
  if (!isTrackManifest(url)) throw const FormatException();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client
        .getUrl(url)
        .timeout(const Duration(seconds: 15));
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw const FormatException();
    final body = BytesBuilder();
    await for (final bytes in response.timeout(const Duration(seconds: 15))) {
      if (body.length + bytes.length > 65536) throw const FormatException();
      body.add(bytes);
    }
    return parseTrackManifest(url, jsonDecode(utf8.decode(body.takeBytes())));
  } finally {
    client.close(force: true);
  }
}

Future<bool> downloadAndMergeTracks(
  Uri video,
  Uri audio, {
  VoidCallback? onMerging,
  bool Function(Uri)? validateVideo,
  bool Function(Uri)? validateAudio,
  // When [librarySource] is set, the merged video is filed in the in-app
  // library under that source (e.g. the YouTube folder) instead of being
  // saved straight to the system gallery/photos.
  Uri? librarySource,
  Uri? librarySharedSource,
  String? libraryTitle,
  int? librarySlot,
  String? libraryPosition,
  String? libraryFolder,
}) async {
  if (directTrackLink(video.toString()) == null ||
      directTrackLink(audio.toString()) == null) {
    throw const FormatException();
  }
  Directory? directory;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    directory = await Directory.systemTemp.createTemp('clipshare-merge-');
    final videoFile = File('${directory.path}/video.mp4');
    final audioFile = File('${directory.path}/audio.m4a');
    await _downloadTrack(client, video, videoFile, validate: validateVideo);
    await _downloadTrack(client, audio, audioFile, validate: validateAudio);
    onMerging?.call();
    final toLibrary = librarySource != null;
    return await const MethodChannel('clipshare/media_merge')
            .invokeMethod<bool>(
              toLibrary ? 'mergeAndSaveToLibrary' : 'mergeAndSave',
              {
                'video': videoFile.path,
                'audio': audioFile.path,
                if (toLibrary) ...{
                  'source': librarySource.toString(),
                  'sharedSource': ?librarySharedSource?.toString(),
                  'title': ?libraryTitle,
                  'slot': ?librarySlot?.toString(),
                  'position': ?libraryPosition,
                  'folder': ?libraryFolder,
                },
              },
            ) ==
        true;
  } finally {
    client.close(force: true);
    if (directory != null) {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        /* Temporary files may be cleared by the OS. */
      }
    }
  }
}

class MediaMergeScreen extends StatefulWidget {
  const MediaMergeScreen({super.key});

  @override
  State<MediaMergeScreen> createState() => _MediaMergeScreenState();
}

class _MediaMergeScreenState extends State<MediaMergeScreen> {
  final _video = TextEditingController();
  final _audio = TextEditingController();
  bool _busy = false;
  String? _status;

  @override
  void dispose() {
    _video.dispose();
    _audio.dispose();
    super.dispose();
  }

  Future<void> _merge() async {
    final video = directTrackLink(_video.text);
    final audio = directTrackLink(_audio.text);
    if (video == null || audio == null) {
      setState(() => _status = 'Enter two valid HTTPS media links.');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Downloading video and audio…';
    });
    try {
      final saved = await downloadAndMergeTracks(
        video,
        audio,
        onMerging: () {
          if (mounted) setState(() => _status = 'Combining tracks and saving…');
        },
      );
      if (saved != true) throw const FormatException();
      if (mounted) {
        setState(
          () =>
              _status = 'Merged video saved to your photo library or gallery.',
        );
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () => _status = error.code == 'photos_denied'
              ? 'Allow Photos access in Settings and try again.'
              : 'Could not merge or save these tracks. Use compatible MP4 video and AAC audio.',
        );
      }
    } on Exception {
      if (mounted) {
        setState(
          () => _status = 'Could not download or merge these tracks. Check the links and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Combine media tracks')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Combine a downloadable MP4 video track and AAC audio track on this device.',
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _video,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'Direct video URL'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _audio,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'Direct audio URL'),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _merge,
            child: const Text('Combine and save'),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: LinearProgressIndicator(),
            ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(_status!),
            ),
        ],
      ),
    ),
  );
}
