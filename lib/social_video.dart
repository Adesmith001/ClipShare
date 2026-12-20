import 'dart:convert';
import 'dart:io';

import 'diagnostics.dart';

import 'package:youtube_explode_dart/youtube_explode_dart.dart';

bool isHttpsLink(Uri? url) =>
    url != null &&
    url.scheme == 'https' &&
    url.host.isNotEmpty &&
    url.userInfo.isEmpty;

bool isDirectVideo(Uri? url) =>
    isHttpsLink(url) && url!.path.toLowerCase().endsWith('.mp4');

bool isDirectImage(Uri? url) =>
    isHttpsLink(url) &&
    RegExp(r'\.(?:jpe?g|png|webp)$').hasMatch(url!.path.toLowerCase());

Uri? extractMediaLink(String text) {
  final whole = Uri.tryParse(text.trim());
  bool supported(Uri? url) =>
      isSocialVideo(url) || isDirectVideo(url) || isDirectImage(url);
  if (!RegExp(r'\s').hasMatch(text.trim()) && supported(whole)) return whole;
  for (final match in RegExp(
    r'''https://[^\s<>"']+''',
    caseSensitive: false,
  ).allMatches(text)) {
    final url = Uri.tryParse(
      match.group(0)!.replaceFirst(RegExp(r'[.,!?)\]}]+$'), ''),
    );
    if (supported(url)) return url;
  }
  return null;
}

typedef MediaItem = ({Uri url, int slot, String? position, Uri? audio});
typedef ResolvedMedia = ({Uri source, List<MediaItem> items, String? title});

class InstagramSignInRequired implements Exception {
  const InstagramSignInRequired();
}

class TikTokResolverUnavailable implements Exception {
  const TikTokResolverUnavailable();
}

List<MediaItem> _single(Uri url) => [
  (url: url, slot: 0, position: null, audio: null),
];

final _pinPath = RegExp(r'^/pin/(?:[\w-]+--)?([0-9]+)/?$');
final _postPath = RegExp(r'^/(?:i/web|[^/]+)/status/([0-9]+)(?:/|$)');
final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
final _instagramPath = RegExp(r'^/(?:p|reels?|tv)/([\w-]+)/?$');
final _threadsPostPath = RegExp(r'^/(?:@[^/]+/post|t)/([\w-]+)/?$');
final _threadsSharePath = RegExp(r'^/share/([\w-]+)/?$');
final _tiktokPath = RegExp(r'^/@[\w.-]+/video/([0-9]+)/?$');
final _tiktokMobilePath = RegExp(r'^/v/([0-9]+)\.html/?$');
final _jsonScript = RegExp(
  r'<script\b[^>]*\btype="application/json"[^>]*>(.*?)</script>',
  dotAll: true,
);

String? _instagramCode(Uri url) =>
    const {
      'instagram.com',
      'www.instagram.com',
      'm.instagram.com',
    }.contains(url.host)
    ? _instagramPath.firstMatch(url.path)?.group(1)
    : null;

const _threadsHosts = {
  'threads.com',
  'www.threads.com',
  'threads.net',
  'www.threads.net',
};

String? _threadsCode(Uri url) => _threadsHosts.contains(url.host)
    ? _threadsPostPath.firstMatch(url.path)?.group(1)
    : null;

String? _threadsShare(Uri url) => _threadsHosts.contains(url.host)
    ? _threadsSharePath.firstMatch(url.path)?.group(1)
    : null;

String? _youtubeId(Uri url) {
  final parts = url.pathSegments;
  final id = switch (url.host) {
    'youtu.be' when parts.length == 1 => parts.first,
    'youtube.com' ||
    'www.youtube.com' ||
    'm.youtube.com' ||
    'music.youtube.com' => switch (parts) {
      ['watch'] => url.queryParameters['v'],
      ['shorts' || 'live' || 'embed', final String id] => id,
      _ => null,
    },
    _ => null,
  };
  return id != null && _videoId.hasMatch(id) ? id : null;
}

String? _xPostId(Uri url) {
  const hosts = {
    'x.com',
    'www.x.com',
    'mobile.x.com',
    'twitter.com',
    'www.twitter.com',
    'mobile.twitter.com',
  };
  return hosts.contains(url.host)
      ? _postPath.firstMatch(url.path)?.group(1)
      : null;
}

String? _pinId(Uri url) {
  final host = url.host;
  if (host != 'pinterest.com' && !host.endsWith('.pinterest.com')) return null;
  return _pinPath.firstMatch(url.path)?.group(1);
}

String? tikTokVideoId(Uri url) =>
    const {'tiktok.com', 'www.tiktok.com', 'm.tiktok.com'}.contains(url.host)
    ? (_tiktokPath.firstMatch(url.path) ??
              _tiktokMobilePath.firstMatch(url.path))
          ?.group(1)
    : null;

bool isTikTokLink(Uri? url) {
  if (!isHttpsLink(url)) return false;
  if (tikTokVideoId(url!) != null) return true;
  if (const {'vm.tiktok.com', 'vt.tiktok.com'}.contains(url.host)) {
    return RegExp(r'^/[\w-]+/?$').hasMatch(url.path);
  }
  return const {
        'tiktok.com',
        'www.tiktok.com',
        'm.tiktok.com',
      }.contains(url.host) &&
      RegExp(r'^/t/[\w-]+/?$').hasMatch(url.path);
}

bool isTikTokMedia(Uri? url) {
  if (!isHttpsLink(url)) return false;
  final host = url!.host;
  if (const {'tikwm.com', 'www.tikwm.com'}.contains(host)) {
    return url.path.startsWith('/video/');
  }
  return const [
        'tiktokcdn.com',
        'tiktokcdn-us.com',
        'tiktokcdn-eu.com',
        'tiktokv.com',
      ].any((domain) => host == domain || host.endsWith('.$domain')) &&
      url.path.contains('/video/');
}

bool isSocialVideo(Uri? url) =>
    isHttpsLink(url) &&
    (_pinId(url!) != null ||
        (url.host == 'pin.it' && url.pathSegments.length == 1) ||
        _xPostId(url) != null ||
        _youtubeId(url) != null ||
        _instagramCode(url) != null ||
        _threadsCode(url) != null ||
        _threadsShare(url) != null ||
        isTikTokLink(url));

// Match pending/retry metadata before the native queue learns a short-link alias.
String mediaSourceKey(Uri? url) {
  if (url == null) return '';
  final tiktok = tikTokVideoId(url);
  if (tiktok != null) return 'tiktok:$tiktok';
  if (isTikTokLink(url)) {
    return '${url.host}:${url.path.replaceAll(RegExp(r'/$'), '')}';
  }
  final youtube = _youtubeId(url);
  if (youtube != null) return 'youtube:$youtube';
  final post = _xPostId(url);
  if (post != null) return 'x:$post';
  final pin = _pinId(url);
  if (pin != null) return 'pinterest:$pin';
  final instagram = _instagramCode(url);
  if (instagram != null) return 'instagram:$instagram';
  final threads = _threadsCode(url);
  if (threads != null) return 'threads:$threads';
  final share = _threadsShare(url);
  if (share != null) return 'threads:share:$share';
  if (url.host == 'pin.it' && url.pathSegments.length == 1) {
    return 'pin.it:${url.pathSegments.single}';
  }
  return url.removeFragment().toString();
}

const _timeout = Duration(seconds: 12);

Future<ResolvedMedia> resolveSocialVideo(Uri url) async {
  if (!isSocialVideo(url)) throw const FormatException('Unsupported post.');
  final youtubeId = _youtubeId(url);
  if (youtubeId != null) return _resolveYouTube(youtubeId);
  final client = HttpClient()..connectionTimeout = _timeout;
  try {
    if (isTikTokLink(url)) return await _resolveTikTok(client, url);
    final instagramCode = _instagramCode(url);
    if (instagramCode != null) {
      final source = Uri.https('www.instagram.com', '/p/$instagramCode');
      final html = await _requestText(
        client,
        source,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36',
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-us,en;q=0.5',
          'Sec-Fetch-Mode': 'navigate',
        },
      );
      final post = html == null
          ? null
          : _instagramPagePost(html, instagramCode);
      final items = _instagramItems(post);
      if (items.isEmpty) {
        throw const FormatException('Instagram media unavailable.');
      }
      return (
        source: source,
        items: items,
        title: _title(_field(_field(post, 'caption'), 'text')),
      );
    }
    final share = _threadsShare(url);
    if (share != null) {
      final source = Uri.https('www.threads.com', '/share/$share');
      final request = await client.getUrl(source).timeout(_timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(_timeout);
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null) {
        throw const ResolutionFailure('resolution', 'unavailable');
      }
      final target = source.resolve(location);
      if (!isHttpsLink(target) ||
          target.port != 443 ||
          _threadsCode(target) == null) {
        throw const ResolutionFailure('resolution', 'unavailable');
      }
      await response.drain<void>().timeout(_timeout);
      url = target;
    }
    final threadsCode = _threadsCode(url);
    if (threadsCode != null) {
      final source = Uri.https('www.threads.com', url.path);
      final html = await _requestText(
        client,
        source,
        headers: {
          'User-Agent': 'Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)',
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
      );
      final post = html == null ? null : _threadsPagePost(html, threadsCode);
      if (post == null) {
        throw const ResolutionFailure('resolution', 'unavailable');
      }
      final items = _threadsItems(post);
      if (items.isEmpty) {
        throw const ResolutionFailure('resolution', 'provider_empty');
      }
      return (
        source: source,
        items: items,
        title: _title(_field(_field(post, 'caption'), 'text')),
      );
    }
    final postId = _xPostId(url);
    if (postId != null) {
      final endpoint = Uri.https('cdn.syndication.twimg.com', '/tweet-result', {
        'id': postId,
        'lang': 'en',
        'token': '1',
      });
      Object? post;
      try {
        post = await _requestJson(client, endpoint);
      } on ResolutionFailure catch (error) {
        if (error.code != 'provider_http' ||
            !const {403, 429, 500, 502, 503, 504}.contains(error.status)) {
          rethrow;
        }
      }
      var items = xMedia(post);
      if (items.isEmpty) {
        // Public post ID only: no cookies, account data or tracking parameters.
        final response = await _requestJson(
          client,
          Uri.https('api.fxtwitter.com', '/status/$postId'),
          headers: {
            'Accept': 'application/json',
            'User-Agent': 'ClipShare/0.2',
          },
        );
        post = _field(response, 'tweet');
        if (_field(post, 'id') != postId) {
          throw const ResolutionFailure('resolution', 'provider_response');
        }
        items = xMirrorMedia(post);
      }
      if (items.isEmpty) {
        throw const ResolutionFailure('resolution', 'provider_empty');
      }
      return (
        source: Uri.https('x.com', '/i/web/status/$postId'),
        items: items,
        title: _title(_field(post, 'text')),
      );
    }
    var id = _pinId(url);
    var redirect = url;
    for (var i = 0; id == null && i < 3 && redirect.host == 'pin.it'; i++) {
      final request = await client.getUrl(redirect).timeout(_timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(_timeout);
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null) {
        break;
      }
      redirect = redirect.resolve(location);
      if (!isHttpsLink(redirect)) break;
      id = _pinId(redirect);
    }
    if (id == null) throw const FormatException('Unrecognized Pinterest pin.');

    final endpoint = Uri.https(
      'www.pinterest.com',
      '/resource/PinResource/get/',
      {
        'data': jsonEncode({
          'options': {'id': id, 'field_set_key': 'detailed'},
        }),
      },
    );
    final post = await _requestJson(
      client,
      endpoint,
      headers: {'X-Pinterest-PWS-Handler': 'www/[username].js'},
    );
    final data = _field(_field(post, 'resource_response'), 'data');
    final images = _field(data, 'images');
    final media =
        pinterestMp4(post) ??
        (_field(data, 'videos') == null &&
                _field(data, 'story_pin_data') == null &&
                images is Map
            ? _largestImage(
                images.values,
                (uri) => uri.host.endsWith('.pinimg.com'),
              )
            : null);
    if (media == null) {
      throw const FormatException('No supported media on this pin.');
    }
    return (
      source: Uri.https('www.pinterest.com', '/pin/$id/'),
      items: _single(media),
      title:
          _title(_field(data, 'title')) ?? _title(_field(data, 'grid_title')),
    );
  } finally {
    client.close(force: true);
  }
}

Future<ResolvedMedia> _resolveTikTok(HttpClient client, Uri url) async {
  final requestedId = tikTokVideoId(url);
  final source = requestedId == null
      ? Uri(scheme: 'https', host: url.host, path: url.path)
      : Uri.https('www.tiktok.com', '/@_/video/$requestedId');
  // TikTok alone uses the public resolver. Send the post link without tracking
  // parameters; provider sessions and cookies are never sent to this service.
  final response = await _requestJson(
    client,
    Uri.https('www.tikwm.com', '/api/', {'url': source.toString(), 'hd': '1'}),
    headers: {'Accept': 'application/json', 'User-Agent': 'ClipShare/0.2'},
  );
  if (_field(response, 'code') != 0) throw const TikTokResolverUnavailable();
  final data = _field(response, 'data');
  final id = _field(data, 'id');
  final images = _field(data, 'images');
  if (id is! String ||
      !RegExp(r'^[0-9]+$').hasMatch(id) ||
      (requestedId != null && requestedId != id) ||
      (images is List && images.isNotEmpty)) {
    throw const FormatException('TikTok video unavailable.');
  }
  for (final key in ['hdplay', 'play', 'wmplay']) {
    final value = _field(data, key);
    final candidate = value is String && value.isNotEmpty
        ? Uri.tryParse(value)
        : null;
    final media = candidate == null
        ? null
        : Uri.https('www.tikwm.com', '/').resolveUri(candidate);
    if (isTikTokMedia(media)) {
      return (
        source: Uri.https('www.tiktok.com', '/@_/video/$id'),
        items: _single(media!),
        title: _title(_field(data, 'title')),
      );
    }
  }
  throw const FormatException('No supported TikTok video.');
}

typedef YouTubeCandidate = ({Uri url, String container, int bitrate});

bool isYouTubeTrack(Uri url, String mime) =>
    isHttpsLink(url) &&
    url.port == 443 &&
    url.host.endsWith('.googlevideo.com') &&
    url.path == '/videoplayback' &&
    url.queryParametersAll['mime']?.length == 1 &&
    url.queryParameters['mime'] == mime;

/// Select only a provider-declared combined MP4 on the existing trusted CDN.
YouTubeCandidate? selectYouTubeCandidate(
  Iterable<YouTubeCandidate> candidates,
) {
  final valid = candidates.where((stream) {
    final url = stream.url;
    return stream.container == 'mp4' && isYouTubeTrack(url, 'video/mp4');
  });
  if (valid.isEmpty) return null;
  return valid.reduce((a, b) => a.bitrate >= b.bitrate ? a : b);
}

/// A successful manifest can contain only separate tracks. Try the library's
/// ordinary alternate manifest client once, without retrying access failures.
Future<YouTubeCandidate> resolveYouTubeCandidate(
  Future<List<YouTubeCandidate>> Function() primary,
  Future<List<YouTubeCandidate>> Function() alternate,
) async {
  var candidates = await primary();
  var best = selectYouTubeCandidate(candidates);
  if (best != null) return best;
  if (candidates.any((stream) => stream.container == 'mp4')) {
    throw const ResolutionFailure('stream_selection', 'unsafe_stream');
  }
  candidates = await alternate();
  best = selectYouTubeCandidate(candidates);
  if (best != null) return best;
  throw ResolutionFailure(
    'stream_selection',
    candidates.any((stream) => stream.container == 'mp4')
        ? 'unsafe_stream'
        : 'no_combined_stream',
  );
}

// These exact YouTube uploads have corresponding copies on the original
// publisher's download-enabled PeerTube instance. Do not infer a match from
// titles or search hits: those can refer to different videos.
const _blenderYouTubeCopies = {
  'YE7VzlLtp-4': 'bf1f3fb5-b119-4f9f-9930-8e20e892b898',
  'aqz-KE-bpKQ': '6402b77c-b61f-4a06-96ca-c8420a2becf4',
  'eRsGyueVLvQ': '0eb052d0-fd51-43e6-aa33-ecdbf77a5d40',
  'R6MlUcmOul8': '8533ea43-4271-4a57-9694-e9d0b35e1aa1',
};

Uri? blenderDownload(Object? metadata, String uuid) {
  if (_field(metadata, 'uuid') != uuid ||
      _field(metadata, 'downloadEnabled') != true ||
      _field(_field(metadata, 'account'), 'name') != 'blender') {
    return null;
  }
  final files = _field(metadata, 'files');
  if (files is! List) return null;
  Uri? best;
  var bestHeight = 0;
  for (final file in files) {
    final height = _field(_field(file, 'resolution'), 'id');
    final value = _field(file, 'fileDownloadUrl');
    final url = value is String ? Uri.tryParse(value) : null;
    if (height is! int ||
        height < 240 ||
        height > 720 ||
        !isDirectVideo(url) ||
        url!.authority != 'video.blender.org' ||
        url.path != '/download/web-videos/$uuid-$height.mp4' ||
        url.hasQuery ||
        url.hasFragment) {
      continue;
    }
    if (height > bestHeight) {
      best = url;
      bestHeight = height;
    }
  }
  return best;
}

Future<ResolvedMedia> _resolveBlenderCopy(String id, String uuid) async {
  final client = HttpClient()..connectionTimeout = _timeout;
  try {
    final metadata = await _requestJson(
      client,
      Uri.https('video.blender.org', '/api/v1/videos/$uuid'),
      headers: {'Accept': 'application/json', 'User-Agent': 'ClipShare/0.2'},
    );
    final media = blenderDownload(metadata, uuid);
    if (media == null) {
      throw const ResolutionFailure('resolution', 'unavailable');
    }
    return (
      source: Uri.https('www.youtube.com', '/watch', {'v': id}),
      items: _single(media),
      title: _title(_field(metadata, 'name')),
    );
  } finally {
    client.close(force: true);
  }
}

Future<ResolvedMedia> _resolveYouTube(String id) async {
  final blenderCopy = _blenderYouTubeCopies[id];
  if (blenderCopy != null) return _resolveBlenderCopy(id, blenderCopy);
  final youtube = YoutubeExplode();
  try {
    Future<({Uri video, Uri? audio})?> lookup(
      List<YoutubeApiClient>? clients,
    ) async {
      final manifest = await youtube.videos.streams
          .getManifest(id, ytClients: clients)
          .timeout(const Duration(seconds: 25));
      final combined = selectYouTubeCandidate([
        for (final stream in manifest.muxed)
          (
            url: stream.url,
            container: stream.container.name,
            bitrate: stream.bitrate.bitsPerSecond,
          ),
      ]);
      if (combined != null) return (video: combined.url, audio: null);
      final videos =
          manifest.videoOnly
              .where(
                (stream) =>
                    stream.container.name == 'mp4' &&
                    stream.videoCodec.startsWith('avc1') &&
                    isYouTubeTrack(stream.url, 'video/mp4'),
              )
              .toList()
            ..sort(
              (a, b) =>
                  b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
            );
      final audios =
          manifest.audioOnly
              .where(
                (stream) =>
                    stream.container.name == 'mp4' &&
                    stream.audioCodec.startsWith('mp4a') &&
                    isYouTubeTrack(stream.url, 'audio/mp4'),
              )
              .toList()
            ..sort(
              (a, b) =>
                  b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
            );
      if (videos.isNotEmpty && audios.isNotEmpty) {
        return (video: videos.first.url, audio: audios.first.url);
      }
      return null;
    }

    final best = await resolveYouTubeTracks(
      () => lookup(null),
      () => lookup([YoutubeApiClient.tv]),
    );
    String? title;
    try {
      final video = await youtube.videos
          .get(id)
          .timeout(const Duration(seconds: 4));
      title = _title(video.title);
    } on Exception {
      // Media already resolved and can still be downloaded.
    }
    return (
      source: Uri.https('www.youtube.com', '/watch', {'v': id}),
      items: [(url: best.video, slot: 0, position: null, audio: best.audio)],
      title: title,
    );
  } on YoutubeExplodeException catch (error) {
    throw youtubeManifestFailure(error);
  } finally {
    youtube.close();
  }
}

typedef YouTubeTracks = ({Uri video, Uri? audio});

Future<YouTubeTracks> resolveYouTubeTracks(
  Future<YouTubeTracks?> Function() primary,
  Future<YouTubeTracks?> Function() alternate,
) async {
  try {
    final tracks = await primary();
    if (tracks != null) return tracks;
  } on YoutubeExplodeException catch (error) {
    final failure = youtubeManifestFailure(error);
    // A different manifest may be available when the initial client cannot
    // resolve the video. Preserve explicit rate limits and access refusals.
    if (error is VideoRequiresPurchaseException) rethrow;
    if (failure.status == 403) {
      // Re-resolve once using the same client to discard stale signed URLs.
      final tracks = await primary();
      if (tracks != null) return tracks;
      rethrow;
    }
    if (failure.code != 'unavailable' && failure.code != 'provider_response') {
      rethrow;
    }
  }
  final tracks = await alternate();
  if (tracks == null) {
    throw const ResolutionFailure('stream_selection', 'no_combined_stream');
  }
  return tracks;
}

ResolutionFailure youtubeManifestFailure(YoutubeExplodeException error) {
  if (error is VideoUnplayableException) {
    return const ResolutionFailure('resolution', 'unavailable');
  }
  if (error is RequestLimitExceededException) {
    return const ResolutionFailure('resolution', 'rate_limited');
  }
  // The library exposes the stream probe's HTTP status only in this message.
  if (RegExp(r'^Video [\w-]{11} returned 403 \(stream: \d+\)$')
      .hasMatch(error.message)) {
    return const ResolutionFailure('resolution', 'provider_http', status: 403);
  }
  return const ResolutionFailure('resolution', 'provider_response');
}

Future<Object?> _requestJson(
  HttpClient client,
  Uri endpoint, {
  Map<String, String> headers = const {},
}) async {
  final text = await _requestText(client, endpoint, headers: headers);
  if (text == null) {
    throw const ResolutionFailure('resolution', 'provider_http', status: 404);
  }
  try {
    return jsonDecode(text);
  } on FormatException {
    throw const ResolutionFailure('resolution', 'provider_response');
  }
}

Future<String?> _requestText(
  HttpClient client,
  Uri endpoint, {
  required Map<String, String> headers,
}) async {
  final request = await client.getUrl(endpoint).timeout(_timeout);
  request.followRedirects = false;
  headers.forEach(request.headers.set);
  final response = await request.close().timeout(_timeout);
  if (response.statusCode == HttpStatus.notFound) return null;
  final redirect = response.headers.value(HttpHeaders.locationHeader);
  if (endpoint.host == 'www.instagram.com' &&
      response.statusCode >= 300 &&
      response.statusCode < 400 &&
      redirect != null &&
      endpoint.resolve(redirect).path.startsWith('/accounts/login')) {
    throw const InstagramSignInRequired();
  }
  if (response.statusCode != HttpStatus.ok) {
    throw ResolutionFailure(
      'resolution',
      'provider_http',
      status: response.statusCode,
    );
  }
  final text = StringBuffer();
  await utf8.decoder.bind(response).timeout(_timeout).forEach((chunk) {
    text.write(chunk);
    if (text.length > 4 * 1024 * 1024) {
      throw const FormatException('Provider response too large.');
    }
  });
  return text.toString();
}

Uri? instagramMp4(String html, String code) =>
    _instagramVideo(_instagramPagePost(html, code));

List<MediaItem> threadsMedia(String html, String code) =>
    _threadsItems(_threadsPagePost(html, code));

Object? _threadsPagePost(String html, String code) {
  for (final script in _jsonScript.allMatches(html)) {
    try {
      final post = _threadsPost(jsonDecode(script.group(1)!), code, 0);
      if (post != null) return post;
    } on FormatException {
      continue;
    }
  }
  return null;
}

Object? _threadsPost(Object? value, String code, int depth) {
  if (depth == 32) return null;
  if (_field(value, 'code') == code &&
      const {
        'video_versions',
        'image_versions2',
        'carousel_media',
        'text_post_app_info',
      }.any((key) => _field(value, key) != null)) {
    return value;
  }
  final children = switch (value) {
    Map() => value.values,
    List() => value,
    _ => const <Object?>[],
  };
  for (final child in children) {
    final match = _threadsPost(child, code, depth + 1);
    if (match != null) return match;
  }
  return null;
}

List<MediaItem> _threadsItems(Object? post) {
  final slides = _field(post, 'carousel_media');
  if (slides is List && slides.isNotEmpty) {
    return [
      for (final (index, slide) in slides.indexed)
        if ((_instagramVideo(slide) ?? _instagramPhoto(slide))
            case final Uri url)
          (
            url: url,
            slot: index,
            position: '${index + 1}/${slides.length}',
            audio: null,
          ),
    ];
  }
  final media = _instagramVideo(post) ?? _instagramPhoto(post);
  return media == null ? [] : _single(media);
}

List<MediaItem> instagramMedia(String html, String code) =>
    _instagramItems(_instagramPagePost(html, code));

List<MediaItem> _instagramItems(Object? post) {
  final slides = _field(post, 'carousel_media');
  if (slides is! List || slides.isEmpty) {
    if (_field(post, 'media_type') == 8) return [];
    final media = _instagramVideo(post) ?? _instagramPhoto(post);
    return media == null ? [] : _single(media);
  }
  return [
    for (final (index, slide) in slides.indexed)
      if ((_instagramVideo(slide) ?? _instagramPhoto(slide)) case final Uri url)
        (
          url: url,
          slot: index,
          position: '${index + 1}/${slides.length}',
          audio: null,
        ),
  ];
}

Uri? _instagramPhoto(Object? post) => _field(post, 'media_type') == 1
    ? _largestImage(
        _field(_field(post, 'image_versions2'), 'candidates'),
        _instagramCdn,
      )
    : null;

Object? _instagramPagePost(String html, String code) {
  for (final script in _jsonScript.allMatches(html)) {
    final text = script.group(1)!;
    if (!text.contains('"xig_polaris_media"')) continue;
    try {
      final post = _instagramPost(jsonDecode(text), code, 0);
      if (post != null) return post;
    } on FormatException {
      continue;
    }
  }
  return null;
}

bool _instagramCdn(Uri uri) =>
    uri.host.endsWith('.cdninstagram.com') || uri.host.endsWith('.fbcdn.net');

Uri? _instagramVideo(Object? post) {
  final videos = _field(post, 'video_versions');
  if (videos is List) {
    Uri? selected;
    num bestPixels = -1;
    for (final video in videos) {
      final value = _field(video, 'url');
      final url = value is String ? Uri.tryParse(value) : null;
      if (!isDirectVideo(url) || !_instagramCdn(url!)) {
        continue;
      }
      final width = _field(video, 'width');
      final height = _field(video, 'height');
      final pixels = width is num && height is num ? width * height : 0;
      if (pixels > bestPixels) {
        selected = url;
        bestPixels = pixels;
      }
    }
    return selected;
  }
  return null;
}

/// Keep mirror media on the same provider CDN and preserve carousel slots.
List<MediaItem> xMirrorMedia(Object? post) {
  final media = _field(_field(post, 'media'), 'all');
  if (media is! List) return [];
  return xMedia({
    'mediaDetails': [
      for (final item in media)
        if (_field(item, 'type') == 'photo')
          {'type': 'photo', 'media_url_https': _field(item, 'url')}
        else if (const {'video', 'gif'}.contains(_field(item, 'type')))
          {
            'video_info': {
              'variants': [
                {'url': _field(item, 'url')},
                if (_field(item, 'formats') case final List formats) ...formats,
              ],
            },
          },
    ],
  });
}

Object? _xDetails(Object? post) {
  final details = _field(post, 'mediaDetails');
  bool playable(Object? item) => _xVideo(item) != null || _xPhoto(item) != null;
  if (details is List && details.any(playable)) return details;
  final extended = _field(_field(post, 'extended_entities'), 'media');
  if (extended is List && extended.any(playable)) return extended;
  final video = _field(post, 'video');
  if (_field(video, 'variants') is List) {
    return [
      {'video_info': video},
    ];
  }
  return null;
}

List<MediaItem> xMedia(Object? post) {
  final details = _xDetails(post);
  if (details is! List) return [];
  final urls = [for (final item in details) _xVideo(item) ?? _xPhoto(item)];
  // Prior versions saved only the first playable video, or the first photo.
  final firstVideo = urls.indexWhere(isDirectVideo);
  final legacy = firstVideo >= 0
      ? firstVideo
      : urls.indexWhere((url) => url != null);
  return [
    for (final (index, url) in urls.indexed)
      if (url != null)
        (
          url: url,
          slot: index == legacy ? 0 : index + 1,
          position: urls.length > 1 ? '${index + 1}/${urls.length}' : null,
          audio: null,
        ),
  ];
}

Uri? _xPhoto(Object? item) {
  if (_field(item, 'type') != 'photo') return null;
  final value = _field(item, 'media_url_https');
  final url = value is String ? Uri.tryParse(value) : null;
  if (!isDirectImage(url) || url!.host != 'pbs.twimg.com') return null;
  return url.replace(queryParameters: {...url.queryParameters, 'name': 'orig'});
}

Uri? _largestImage(Object? values, bool Function(Uri) isCdn) {
  if (values is! Iterable) return null;
  Uri? selected;
  num bestPixels = -1;
  for (final item in values) {
    final value = _field(item, 'url');
    final url = value is String ? Uri.tryParse(value) : null;
    if (!isDirectImage(url) || !isCdn(url!)) continue;
    final width = _field(item, 'width');
    final height = _field(item, 'height');
    final pixels = width is num && height is num ? width * height : 0;
    if (pixels > bestPixels) {
      bestPixels = pixels;
      selected = url;
    }
  }
  return selected;
}

String? _title(Object? value) {
  if (value is! String) return null;
  final text = value.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (text.isEmpty) return null;
  return String.fromCharCodes(text.runes.take(180));
}

Object? _instagramPost(Object? value, String code, int depth) {
  if (depth == 32) return null;
  final media = _field(
    _field(value, 'xig_polaris_media'),
    'if_not_gated_logged_out',
  );
  if (_field(media, 'code') == code) return media;
  final children = switch (value) {
    Map() => value.values,
    List() => value,
    _ => const <Object?>[],
  };
  for (final child in children) {
    final match = _instagramPost(child, code, depth + 1);
    if (match != null) return match;
  }
  return null;
}

Uri? xMp4(Object? json) {
  final details = _xDetails(json);
  if (details is! List) return null;
  for (final item in details) {
    final url = _xVideo(item);
    if (url != null) return url;
  }
  return null;
}

Uri? _xVideo(Object? item) {
  final variants = _field(_field(item, 'video_info'), 'variants');
  if (variants is! List) return null;
  Uri? selected;
  num bestBitrate = -1;
  for (final variant in variants) {
    final value = _field(variant, 'url') ?? _field(variant, 'src');
    final url = value is String ? Uri.tryParse(value) : null;
    if (!isDirectVideo(url) || url!.host != 'video.twimg.com') continue;
    final valueBitrate = _field(variant, 'bitrate');
    final bitrate = valueBitrate is num ? valueBitrate : 0;
    if (bitrate > bestBitrate) {
      selected = url;
      bestBitrate = bitrate;
    }
  }
  return selected;
}

Uri? pinterestMp4(Object? json) {
  final data = _field(_field(json, 'resource_response'), 'data');
  final videos = _field(_field(data, 'videos'), 'video_list');
  if (videos is! Map) return null;
  Uri? selected;
  num bestPixels = -1;
  for (final video in videos.values) {
    final value = _field(video, 'url');
    final url = value is String ? Uri.tryParse(value) : null;
    if (!isDirectVideo(url) || !url!.host.endsWith('.pinimg.com')) continue;
    final width = _field(video, 'width');
    final height = _field(video, 'height');
    final pixels = width is num && height is num ? width * height : 0;
    if (pixels > bestPixels) {
      selected = url;
      bestPixels = pixels;
    }
  }
  return selected;
}

Object? _field(Object? value, String key) => value is Map ? value[key] : null;
