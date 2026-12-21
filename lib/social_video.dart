import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'diagnostics.dart';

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
  // Paste buffers often carry a social link without its scheme (copied
  // from an address bar or a share sheet). Re-parse those tokens with
  // https; supported() still gates the exact host and path shapes.
  // Links that already carry
  // a scheme keep the existing policy (http:// stays rejected).
  for (final match in RegExp(r'''[^\s<>"']+''').allMatches(text)) {
    final token = match
        .group(0)!
        .replaceFirst(RegExp(r'^[.,;:!?(\[{\x22\x27]+'), '')
        .replaceFirst(RegExp(r'[.,!?)\]}\x22\x27]+$'), '');
    if (!token.contains('.')) continue;
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(token)) continue;
    final url = Uri.tryParse('https://$token');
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
final _threadsPostPath = RegExp(
  r'^/(?:@[^/]+/post|post|t)/([\w-]+)(?:/embed)?/?$',
);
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
    if (_threadsShare(url) != null || _threadsCode(url) != null) {
      return await _resolveThreadsPost(client, url);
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

typedef YouTubeTracks = ({Uri video, Uri? audio});

const _visionOsUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
    '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';
const _tvSamsungUserAgent =
    'Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 '
    '(KHTML, like Gecko) Version/2.4.0 TV Safari/538.1';
const _androidSdklessUserAgent =
    'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';
const _iosProducerUserAgent =
    'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU '
    'iOS 18_3_2 like Mac OS X;)';
const _mwebUserAgent =
    'Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 '
    'Mobile/15E148 Safari/604.1,gzip(gfe)';

/// User-Agent matching the Innertube client profile named by a signed
/// googlevideo URL's `c` parameter. YouTube answers many signed stream URLs
/// with HTTP 403 when the request carries a different (or no) User-Agent,
/// so resolution probes and every download leg must send the matching one.
String? youTubeUserAgent(Uri url) {
  if (!isHttpsLink(url) ||
      url.port != 443 ||
      !url.host.endsWith('.googlevideo.com') ||
      url.path != '/videoplayback') {
    return null;
  }
  return switch (url.queryParameters['c']) {
    'VISIONOS' => _visionOsUserAgent,
    'TVHTML5' => _tvSamsungUserAgent,
    'ANDROID' => _androidSdklessUserAgent,
    'IOS_PRODUCER' => _iosProducerUserAgent,
    'TVHTML5_SIMPLY' => _tvSamsungUserAgent,
    'MWEB' => _mwebUserAgent,
    _ => null,
  };
}

/// A coherent Innertube client profile. Profiles are tried in order and must
/// not share a `clientName`: signed URLs carry only that name, so downloads
/// derive the required User-Agent from it (see [youTubeUserAgent]).
typedef YouTubeProfile = ({
  String clientName,
  String clientVersion,
  String userAgent,
  int headerClientName,
  Map<String, Object?> client,
});

/// Client profiles that return plain (non-ciphered) HTTPS stream URLs and do
/// not require a PO Token, matching yt-dlp's current defaults. The Android
/// profile omits `androidSdkVersion`, which is what triggers PO Token
/// enforcement (and HTTP 403 on downloads) for the regular Android client.
const youTubeProfiles = <YouTubeProfile>[
  (
    clientName: 'VISIONOS',
    clientVersion: '1.02',
    headerClientName: 101,
    userAgent: _visionOsUserAgent,
    client: {
      'deviceMake': 'Apple',
      'deviceModel': 'RealityDevice17,1',
      'osName': 'visionOS',
      'osVersion': '26.5.23O471',
      'hl': 'en',
    },
  ),
  (
    clientName: 'TVHTML5',
    clientVersion: '5.20260707',
    headerClientName: 7,
    userAgent: _tvSamsungUserAgent,
    client: {
      'deviceMake': 'Samsung',
      'deviceModel': 'UKS9800',
      'osName': 'Tizen',
      'osVersion': '2.4.0',
      'hl': 'en',
    },
  ),
  (
    clientName: 'ANDROID',
    clientVersion: '20.10.38',
    headerClientName: 3,
    userAgent: _androidSdklessUserAgent,
    client: {
      'osName': 'Android',
      'osVersion': '11',
      'hl': 'en',
      'timeZone': 'UTC',
      'utcOffsetMinutes': 0,
    },
  ),
  (
    clientName: 'IOS_PRODUCER',
    clientVersion: '0.147.945',
    headerClientName: 92,
    userAgent: _iosProducerUserAgent,
    client: {
      'deviceMake': 'Apple',
      'deviceModel': 'iPhone16,2',
      'osName': 'iPhone',
      'osVersion': '18.3.2.22D82',
      'hl': 'en',
    },
  ),
  (
    clientName: 'TVHTML5_SIMPLY',
    clientVersion: '1.0',
    headerClientName: 75,
    userAgent: _tvSamsungUserAgent,
    client: {'hl': 'en'},
  ),
  (
    clientName: 'MWEB',
    clientVersion: '2.20260708.05.00',
    headerClientName: 2,
    userAgent: _mwebUserAgent,
    client: {'hl': 'en'},
  ),
];

/// Null when the player response is playable, otherwise a short reason.
String? youTubePlayabilityError(Object? response) {
  final playability = _field(response, 'playabilityStatus');
  if (_field(playability, 'status') == 'OK') return null;
  final reason = _field(playability, 'reason');
  if (reason is String && reason.isNotEmpty) return reason;
  final status = _field(playability, 'status');
  return status is String && status.isNotEmpty ? status : 'unplayable';
}

({String mime, String codecs})? _youTubeFormatInfo(Object? format) {
  final mimeType = _field(format, 'mimeType');
  if (mimeType is! String) return null;
  final parts = mimeType.split(';');
  var codecs = '';
  if (parts.length > 1) {
    final match = RegExp(r'codecs="([^"]+)"')
        .firstMatch(parts.sublist(1).join(';'));
    codecs = match?.group(1) ?? '';
  }
  return (mime: parts.first.trim().toLowerCase(), codecs: codecs);
}

/// One plain-URL stream on the trusted CDN. Ciphered formats (which carry
/// `signatureCipher` instead of `url`) are skipped: these client profiles
/// return plain URLs, and deciphering would need a JavaScript player.
YouTubeCandidate? _youTubeStreamCandidate(Object? format, String mime) {
  if (_field(format, 'type') == 'FORMAT_STREAM_TYPE_OTF') return null;
  final value = _field(format, 'url');
  if (value is! String) return null;
  final url = Uri.tryParse(value);
  if (url == null || !isYouTubeTrack(url, mime)) return null;
  final bitrate = _field(format, 'bitrate');
  return (
    url: url,
    container: 'mp4',
    bitrate: bitrate is num ? bitrate.toInt() : 0,
  );
}

/// Combined audio+video MP4 formats (avc1 video with mp4a audio), best first.
List<YouTubeCandidate> youTubeMuxedCandidates(Object? response) {
  final formats = _field(_field(response, 'streamingData'), 'formats');
  if (formats is! List) return const [];
  final seen = <String>{};
  final candidates = <YouTubeCandidate>[];
  for (final format in formats) {
    final info = _youTubeFormatInfo(format);
    if (info == null ||
        info.mime != 'video/mp4' ||
        !info.codecs.contains('mp4a')) {
      continue;
    }
    final candidate = _youTubeStreamCandidate(format, 'video/mp4');
    if (candidate != null && seen.add(candidate.url.toString())) {
      candidates.add(candidate);
    }
  }
  candidates.sort((a, b) => b.bitrate.compareTo(a.bitrate));
  return candidates;
}

/// Separate avc1 MP4 video and mp4a MP4 audio formats, best first. These are
/// merged on-device by the existing track-merge download path.
({List<YouTubeCandidate> videos, List<YouTubeCandidate> audios})
youTubeAdaptiveCandidates(Object? response) {
  final formats = _field(_field(response, 'streamingData'), 'adaptiveFormats');
  if (formats is! List) {
    return (videos: <YouTubeCandidate>[], audios: <YouTubeCandidate>[]);
  }
  final seen = <String>{};
  final videos = <YouTubeCandidate>[];
  final audios = <YouTubeCandidate>[];
  for (final format in formats) {
    final info = _youTubeFormatInfo(format);
    if (info == null) continue;
    final YouTubeCandidate? candidate;
    final List<YouTubeCandidate> target;
    if (info.mime == 'video/mp4' && info.codecs.startsWith('avc1')) {
      candidate = _youTubeStreamCandidate(format, 'video/mp4');
      target = videos;
    } else if (info.mime == 'audio/mp4' && info.codecs.startsWith('mp4a')) {
      candidate = _youTubeStreamCandidate(format, 'audio/mp4');
      target = audios;
    } else {
      continue;
    }
    if (candidate != null && seen.add(candidate.url.toString())) {
      target.add(candidate);
    }
  }
  videos.sort((a, b) => b.bitrate.compareTo(a.bitrate));
  audios.sort((a, b) => b.bitrate.compareTo(a.bitrate));
  return (videos: videos, audios: audios);
}

/// Probe one candidate with a ranged GET using the profile User-Agent.
/// Accepting only 200/206 with an MP4 `ftyp` header proves the signed URL is
/// actually downloadable before anything is queued in the background.
Future<bool> _probeYouTubeStream(
  HttpClient client,
  Uri url,
  String mime,
  String userAgent,
) async {
  try {
    final request = await client.getUrl(url).timeout(_timeout);
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final response = await request.close().timeout(_timeout);
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      await _discardHttpResponse(response);
      return false;
    }
    final contentType = response.headers.contentType?.mimeType;
    if (contentType != null && contentType != mime) {
      await _discardHttpResponse(response);
      return false;
    }
    final bytes = <int>[];
    final iterator = StreamIterator<List<int>>(response);
    try {
      while (bytes.length < 8 && await iterator.moveNext().timeout(_timeout)) {
        bytes.addAll(iterator.current);
      }
    } finally {
      try {
        await iterator.cancel();
      } on Exception {
        // Closing the probe connection is best effort only.
      }
    }
    return bytes.length >= 8 &&
        String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp';
  } on Exception {
    return false;
  }
}

Future<void> _discardHttpResponse(HttpClientResponse response) async {
  try {
    await response.drain<void>().timeout(_timeout);
  } on Exception {
    // The connection is discarded either way.
  }
}

/// Choose downloadable tracks from one playable player response: a probed
/// combined MP4 when available, otherwise a probed avc1/mp4a pair.
/// [hadCandidates] distinguishes "streams existed but were refused (403)"
/// from "this client offered nothing usable", for the final error reported.
Future<({YouTubeTracks? tracks, bool hadCandidates})> pickYouTubeTracks(
  Object? response,
  YouTubeProfile profile,
  Future<bool> Function(Uri url, String mime, String userAgent) probe,
) async {
  Future<bool> safeProbe(Uri url, String mime) async {
    try {
      return await probe(url, mime, profile.userAgent);
    } on Exception {
      return false;
    }
  }

  final muxed = youTubeMuxedCandidates(response);
  final adaptive = youTubeAdaptiveCandidates(response);
  final hadCandidates =
      muxed.isNotEmpty ||
      (adaptive.videos.isNotEmpty && adaptive.audios.isNotEmpty);
  for (final candidate in muxed.take(3)) {
    if (await safeProbe(candidate.url, 'video/mp4')) {
      return (tracks: (video: candidate.url, audio: null), hadCandidates: true);
    }
  }
  for (final video in adaptive.videos.take(3)) {
    if (!await safeProbe(video.url, 'video/mp4')) continue;
    for (final audio in adaptive.audios.take(2)) {
      if (await safeProbe(audio.url, 'audio/mp4')) {
        return (
          tracks: (video: video.url, audio: audio.url),
          hadCandidates: true,
        );
      }
    }
  }
  return (tracks: null, hadCandidates: hadCandidates);
}

/// Try each client profile in order until one returns streams that pass the
/// download probe. A refused (403) probe moves on to the next profile with
/// freshly signed URLs instead of failing the whole paste. TVHTML5 is
/// retried after a short warm-up wait first: its URLs refuse requests for
/// the first seconds after issuance and then start answering.
Future<YouTubeTracks> resolveYouTubeWithProfiles(
  List<YouTubeProfile> profiles,
  Future<Object?> Function(YouTubeProfile profile) fetchPlayer,
  Future<bool> Function(Uri url, String mime, String userAgent) probe, {
  DateTime? deadline,
  Future<void> Function(Duration delay)? wait,
}) async {
  ResolutionFailure? lastFailure;
  var sawPlayable = false;
  var sawCandidates = false;
  final outcomes = <ProfileOutcome>[];
  for (final profile in profiles) {
    if (deadline != null && DateTime.now().isAfter(deadline)) break;
    final Object? response;
    try {
      response = await fetchPlayer(profile);
    } on ResolutionFailure catch (error) {
      outcomes.add((
        agent: profile.clientName,
        code: error.code,
        status: error.status,
      ));
      lastFailure = error;
      continue;
    } on Exception {
      outcomes.add((agent: profile.clientName, code: 'network', status: null));
      continue;
    }
    final playabilityError = youTubePlayabilityError(response);
    if (playabilityError != null) {
      final code = playabilityError.contains('Sign in')
          ? 'sign_in_required'
          : 'unavailable';
      outcomes.add((agent: profile.clientName, code: code, status: null));
      continue;
    }
    sawPlayable = true;
    var pick = await pickYouTubeTracks(response, profile, probe);
    if (pick.tracks == null &&
        pick.hadCandidates &&
        profile.clientName == 'TVHTML5') {
      // TVHTML5 (tv_samsung) signed URLs refuse requests for the first
      // seconds after issuance, then start answering (206). Re-probe the
      // same freshly issued URLs after a short wait instead of throwing
      // them away and failing the whole paste.
      for (final delay in const [Duration(seconds: 4), Duration(seconds: 8)]) {
        if (deadline != null && DateTime.now().isAfter(deadline)) break;
        if (wait != null) {
          await wait(delay);
        } else {
          await Future<void>.delayed(delay);
        }
        pick = await pickYouTubeTracks(response, profile, probe);
        if (pick.tracks != null) break;
      }
    }
    if (pick.tracks case final tracks?) return tracks;
    if (pick.hadCandidates) sawCandidates = true;
    outcomes.add((
      agent: profile.clientName,
      code: pick.hadCandidates ? 'provider_http' : 'no_combined_stream',
      status: pick.hadCandidates ? 403 : null,
    ));
  }
  if (sawCandidates) {
    throw ResolutionFailure(
      'resolution',
      'provider_http',
      status: 403,
      profileOutcomes: outcomes,
    );
  }
  if (sawPlayable) {
    throw ResolutionFailure(
      'stream_selection',
      'no_combined_stream',
      profileOutcomes: outcomes,
    );
  }
  if (lastFailure != null &&
      outcomes.isNotEmpty &&
      lastFailure.profileOutcomes.isEmpty) {
    throw ResolutionFailure(
      lastFailure.stage,
      lastFailure.code,
      status: lastFailure.status,
      profileOutcomes: outcomes,
    );
  }
  throw lastFailure ?? const ResolutionFailure('resolution', 'unavailable');
}

Future<ResolvedMedia> _resolveYouTube(String id) async {
  final blenderCopy = _blenderYouTubeCopies[id];
  if (blenderCopy != null) return _resolveBlenderCopy(id, blenderCopy);
  final client = HttpClient()..connectionTimeout = _timeout;
  try {
    String? visitorData;
    var visitorFetched = false;
    String? title;
    Future<Object?> fetchPlayer(YouTubeProfile profile) async {
      if (!visitorFetched) {
        visitorFetched = true;
        visitorData = await _fetchYouTubeVisitorData(client);
      }
      final response = await _fetchYouTubePlayer(
        client,
        profile,
        id,
        visitorData,
      );
      if (title == null && youTubePlayabilityError(response) == null) {
        title = _title(_field(_field(response, 'videoDetails'), 'title'));
      }
      return response;
    }

    final tracks = await resolveYouTubeWithProfiles(
      youTubeProfiles,
      fetchPlayer,
      (url, mime, userAgent) =>
          _probeYouTubeStream(client, url, mime, userAgent),
      deadline: DateTime.now().add(const Duration(seconds: 75)),
    );
    return (
      source: Uri.https('www.youtube.com', '/watch', {'v': id}),
      items: [
        (url: tracks.video, slot: 0, position: null, audio: tracks.audio),
      ],
      title: title,
    );
  } finally {
    client.close(force: true);
  }
}

Future<Object?> _fetchYouTubePlayer(
  HttpClient client,
  YouTubeProfile profile,
  String id,
  String? visitorData,
) async {
  final endpoint = Uri.https('www.youtube.com', '/youtubei/v1/player', {
    'prettyPrint': 'false',
  });
  final request = await client.postUrl(endpoint).timeout(_timeout);
  request.followRedirects = false;
  request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
  request.headers.set(HttpHeaders.userAgentHeader, profile.userAgent);
  request.headers.set('Origin', 'https://www.youtube.com');
  request.headers.set('X-YouTube-Client-Name', '${profile.headerClientName}');
  request.headers.set('X-YouTube-Client-Version', profile.clientVersion);
  if (visitorData != null) {
    request.headers.set('X-Goog-Visitor-Id', visitorData);
  }
  final body = {
    'context': {
      'client': {
        'clientName': profile.clientName,
        'clientVersion': profile.clientVersion,
        'userAgent': profile.userAgent,
        'visitorData': ?visitorData,
        ...profile.client,
      },
      'user': {'lockedSafetyMode': false},
      'request': {'useSsl': true},
    },
    'videoId': id,
    'playbackContext': {
      'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS'},
    },
    'racyCheckOk': true,
    'contentCheckOk': true,
  };
  request.write(jsonEncode(body));
  final response = await request.close().timeout(_timeout);
  if (response.statusCode != HttpStatus.ok) {
    final status = response.statusCode;
    await _discardHttpResponse(response);
    throw ResolutionFailure('resolution', 'provider_http', status: status);
  }
  return _youTubeJsonResponse(response);
}

Future<String?> _fetchYouTubeVisitorData(HttpClient client) async {
  try {
    final endpoint = Uri.https('www.youtube.com', '/youtubei/v1/visitor_id', {
      'prettyPrint': 'false',
    });
    final request = await client.postUrl(endpoint).timeout(_timeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    request.headers.set(HttpHeaders.userAgentHeader, _visionOsUserAgent);
    request.write('{}');
    final response = await request.close().timeout(_timeout);
    if (response.statusCode != HttpStatus.ok) {
      await _discardHttpResponse(response);
      return null;
    }
    final visitor = _field(await _youTubeJsonResponse(response), 'visitorData');
    return visitor is String && visitor.isNotEmpty ? visitor : null;
  } on Exception {
    return null;
  }
}

Future<Object?> _youTubeJsonResponse(HttpClientResponse response) async {
  final text = StringBuffer();
  await utf8.decoder.bind(response).timeout(_timeout).forEach((chunk) {
    text.write(chunk);
    if (text.length > 4 * 1024 * 1024) {
      throw const FormatException('Provider response too large.');
    }
  });
  try {
    return jsonDecode(text.toString());
  } on FormatException {
    throw const ResolutionFailure('resolution', 'provider_response');
  }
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

typedef _ThreadsParsed = ({
  bool postFound,
  List<MediaItem> items,
  String? title,
});

/// Resolve a Threads post from its canonical page. Short (/t/) and share
/// links redirect there, so follow threads-host redirects first, then read
/// the page. A crawler User-Agent is tried first (it is served the embedded
/// post JSON), then a browser one (served unfurl metadata) when the first
/// response carries no usable media.
Future<ResolvedMedia> _resolveThreadsPost(HttpClient client, Uri url) async {
  final share = _threadsShare(url);
  final start = share != null
      ? Uri.https('www.threads.com', '/share/$share')
      : Uri.https('www.threads.com', url.path);
  ResolutionFailure? lastFailure;
  for (final userAgent in const [
    'Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36',
  ]) {
    final ({Uri source, String html}) page;
    try {
      page = await _fetchThreadsPage(client, start, userAgent);
    } on ResolutionFailure catch (error) {
      lastFailure = error;
      continue;
    } on Exception {
      continue;
    }
    final code =
        _threadsCode(page.source) ?? _threadsCode(url) ?? _threadsShare(url);
    final parsed = _threadsParsedHtml(page.html, code);
    if (parsed.postFound && parsed.items.isEmpty) {
      // A real post with no photo or video attached.
      throw const ResolutionFailure('resolution', 'provider_empty');
    }
    if (parsed.items.isNotEmpty) {
      return (
        source: Uri.https('www.threads.com', page.source.path),
        items: parsed.items,
        title: parsed.title,
      );
    }
  }
  throw lastFailure ?? const ResolutionFailure('resolution', 'unavailable');
}

Future<({Uri source, String html})> _fetchThreadsPage(
  HttpClient client,
  Uri start,
  String userAgent,
) async {
  var current = start;
  for (var hop = 0; hop <= 5; hop++) {
    final request = await client.getUrl(current).timeout(_timeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    request.headers.set(
      HttpHeaders.acceptHeader,
      'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    );
    final response = await request.close().timeout(_timeout);
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (response.statusCode >= 300 &&
        response.statusCode < 400 &&
        location != null) {
      await _discardHttpResponse(response);
      final target = current.resolve(location);
      if (!isHttpsLink(target) || !_threadsHosts.contains(target.host)) {
        throw const ResolutionFailure('resolution', 'unavailable');
      }
      current = target;
      continue;
    }
    if (response.statusCode != HttpStatus.ok) {
      final status = response.statusCode;
      await _discardHttpResponse(response);
      throw ResolutionFailure(
        'resolution',
        status == HttpStatus.notFound ? 'unavailable' : 'provider_http',
        status: status == HttpStatus.notFound ? null : status,
      );
    }
    // Post pages carry large inline payloads; the shared 4 MB cap used for
    // API responses is too small here.
    final text = StringBuffer();
    await utf8.decoder.bind(response).timeout(_timeout).forEach((chunk) {
      text.write(chunk);
      if (text.length > 16 * 1024 * 1024) {
        throw const FormatException('Provider response too large.');
      }
    });
    return (source: current, html: text.toString());
  }
  throw const ResolutionFailure('resolution', 'unavailable');
}

/// Parse a Threads page in layers: the embedded post JSON first (keeps
/// carousel order), then Open Graph/Twitter unfurl media, JSON-LD, and
/// finally a direct CDN MP4 found in the page.
_ThreadsParsed _threadsParsedHtml(String html, String? code) {
  final post = code == null ? null : _threadsPagePost(html, code);
  if (post != null) {
    return (
      postFound: true,
      items: _threadsItems(post),
      title: _title(_field(_field(post, 'caption'), 'text')),
    );
  }
  final meta = _threadsMetaTags(html);
  final title = _title(meta['og:title'] ?? meta['twitter:title']);
  final media =
      _threadsMetaUrl(meta, 'og:video') ??
      _threadsMetaUrl(meta, 'og:video:url') ??
      _threadsMetaUrl(meta, 'og:video:secure_url') ??
      _threadsMetaUrl(meta, 'twitter:player:stream') ??
      _threadsMetaUrl(meta, 'og:image') ??
      _threadsMetaUrl(meta, 'twitter:image') ??
      _threadsJsonLdMedia(html) ??
      _threadsCdnMedia(html);
  return (
    postFound: false,
    items: media == null ? const [] : _single(media),
    title: title,
  );
}

Map<String, String> _threadsMetaTags(String html) {
  final tags = <String, String>{};
  for (final match in RegExp(
    r'<meta\b[^>]*>',
    caseSensitive: false,
  ).allMatches(html)) {
    final tag = match.group(0)!;
    final key = RegExp(
      r'''(?:property|name)\s*=\s*["']([^"']+)["']''',
      caseSensitive: false,
    ).firstMatch(tag)?.group(1)?.toLowerCase();
    final content = RegExp(
      r'''content\s*=\s*["']([^"']*)["']''',
      caseSensitive: false,
    ).firstMatch(tag)?.group(1);
    if (key != null && content != null && content.isNotEmpty) {
      tags[key] = _htmlUnescape(content);
    }
  }
  return tags;
}

bool _isThreadsMediaUrl(Uri? url) =>
    url != null &&
    isHttpsLink(url) &&
    _instagramCdn(url) &&
    (isDirectVideo(url) ||
        isDirectImage(url) ||
        url.path.toLowerCase().contains('/video/'));

Uri? _threadsMetaUrl(Map<String, String> tags, String key) {
  final value = tags[key];
  final url = value == null ? null : Uri.tryParse(value);
  return _isThreadsMediaUrl(url) ? url : null;
}

final _jsonLdScript = RegExp(
  r'<script\b[^>]*\btype="application/ld\+json"[^>]*>(.*?)</script>',
  caseSensitive: false,
  dotAll: true,
);

Uri? _threadsJsonLdMedia(String html) {
  for (final script in _jsonLdScript.allMatches(html)) {
    Object? data;
    try {
      data = jsonDecode(script.group(1)!);
    } on FormatException {
      continue;
    }
    final url = _threadsJsonLdUrl(data, 0);
    if (url != null) return url;
  }
  return null;
}

Uri? _threadsJsonLdUrl(Object? value, int depth) {
  if (depth == 16) return null;
  if (value is Map) {
    final direct = _field(value, 'contentUrl');
    final url = direct is String ? Uri.tryParse(_htmlUnescape(direct)) : null;
    if (url != null && _isThreadsMediaUrl(url)) return url;
    for (final child in value.values) {
      final found = _threadsJsonLdUrl(child, depth + 1);
      if (found != null) return found;
    }
  } else if (value is List) {
    for (final child in value) {
      final found = _threadsJsonLdUrl(child, depth + 1);
      if (found != null) return found;
    }
  }
  return null;
}

Uri? _threadsCdnMedia(String html) {
  final unescaped = html.replaceAll(r'\/', '/');
  for (final match in RegExp(
    r'''https://[^\s"'<>\\]+''',
  ).allMatches(unescaped)) {
    final raw = _htmlUnescape(match.group(0)!)
        .replaceFirst(RegExp(r'[.,;:]+$'), '');
    final url = Uri.tryParse(raw);
    if (url != null && _isThreadsMediaUrl(url) && isDirectVideo(url)) {
      return url;
    }
  }
  return null;
}

String _htmlUnescape(String value) => value
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&');

Uri? instagramMp4(String html, String code) =>
    _instagramVideo(_instagramPagePost(html, code));

List<MediaItem> threadsMedia(String html, String code) =>
    _threadsParsedHtml(html, code).items;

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
