import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipshare/diagnostics.dart';
import 'package:clipshare/social_video.dart';

/// Temporary live diagnostic (not shipped): for each test video and each
/// candidate client profile, print what the player response offers and
/// how its streams answer probes. Used to find which profiles still
/// serve regular (non-Short) videos without a PO token.
const _t = Duration(seconds: 12);

const _samsungUa =
    'Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 '
    '(KHTML, like Gecko) Version/2.4.0 TV Safari/538.1';
const _visionUa =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
    '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';
const _mwebUa =
    'Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 '
    'Safari/604.1,gzip(gfe)';
const _webEmbeddedUa =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 '
    'Safari/605.1.15,gzip(gfe)';

typedef _Profile = ({
  String label,
  String clientName,
  String clientVersion,
  String userAgent,
  int headerClientName,
  Map<String, Object?> extra,
  List<String?> probeUserAgents,
});

Object? _f(Object? value, String key) => value is Map ? value[key] : null;

int _cipheredCount(Object? streamingData) {
  var count = 0;
  for (final key in const ['formats', 'adaptiveFormats']) {
    final list = _f(streamingData, key);
    if (list is List) {
      for (final format in list) {
        if (_f(format, 'url') == null &&
            _f(format, 'signatureCipher') != null) {
          count++;
        }
      }
    }
  }
  return count;
}

Future<(int, bool)> _probe(
  HttpClient client,
  Uri url,
  String? userAgent, {
  required bool head,
}) async {
  try {
    final request = head
        ? await client.headUrl(url).timeout(_t)
        : await client.getUrl(url).timeout(_t);
    if (!head) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    }
    if (userAgent != null) {
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    }
    final response = await request.close().timeout(_t);
    final status = response.statusCode;
    var ftyp = false;
    if (!head && (status == HttpStatus.ok || status == HttpStatus.partialContent)) {
      final bytes = <int>[];
      final iterator = StreamIterator<List<int>>(response);
      try {
        while (bytes.length < 8 && await iterator.moveNext().timeout(_t)) {
          bytes.addAll(iterator.current);
        }
      } catch (e) {
        ftyp = false;
      } finally {
        try {
          await iterator.cancel();
        } catch (e) {
          // Best effort only.
        }
      }
      ftyp = bytes.length >= 8 &&
          String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp';
    } else {
      try {
        await response.drain<void>().timeout(_t);
      } catch (e) {
        // Best effort only.
      }
    }
    return (status, ftyp);
  } catch (e) {
    return (-1, false);
  }
}

Future<String?> _visitorData(HttpClient client) async {
  try {
    final endpoint = Uri.https('www.youtube.com', '/youtubei/v1/visitor_id', {
      'prettyPrint': 'false',
    });
    final request = await client.postUrl(endpoint).timeout(_t);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    request.headers.set(HttpHeaders.userAgentHeader, _visionUa);
    request.write('{}');
    final response = await request.close().timeout(_t);
    if (response.statusCode != HttpStatus.ok) {
      try {
        await response.drain<void>().timeout(_t);
      } catch (e) {
        // Best effort only.
      }
      return null;
    }
    final text = await utf8.decoder.bind(response).timeout(_t).join();
    final visitor = _f(jsonDecode(text), 'visitorData');
    return visitor is String && visitor.isNotEmpty ? visitor : null;
  } catch (e) {
    return null;
  }
}

Future<(int, Object?)> _fetchPlayer(
  HttpClient client,
  _Profile profile,
  String id,
  String? visitorData,
) async {
  final endpoint = Uri.https('www.youtube.com', '/youtubei/v1/player', {
    'prettyPrint': 'false',
  });
  final request = await client.postUrl(endpoint).timeout(_t);
  request.followRedirects = false;
  request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
  request.headers.set(HttpHeaders.userAgentHeader, profile.userAgent);
  request.headers.set('Origin', 'https://www.youtube.com');
  request.headers.set('X-YouTube-Client-Name', '${profile.headerClientName}');
  request.headers.set('X-YouTube-Client-Version', profile.clientVersion);
  if (visitorData != null) {
    request.headers.set('X-Goog-Visitor-Id', visitorData);
  }
  final clientContext = <String, Object?>{
    'hl': 'en',
    ...profile.extra,
    'clientName': profile.clientName,
    'clientVersion': profile.clientVersion,
    'userAgent': profile.userAgent,
    if (visitorData != null) 'visitorData': visitorData,
  };
  final body = {
    'context': {
      'client': clientContext,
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
  final response = await request.close().timeout(_t);
  final status = response.statusCode;
  if (status != HttpStatus.ok) {
    try {
      await response.drain<void>().timeout(_t);
    } catch (e) {
      // Best effort only.
    }
    return (status, null);
  }
  final text = await utf8.decoder.bind(response).timeout(_t).join();
  return (status, jsonDecode(text));
}

Future<void> _diagProfile(
  HttpClient client,
  String id,
  _Profile profile,
  String? visitorData,
) async {
  final label = 'video=$id profile=${profile.label}';
  try {
    final (status, response) = await _fetchPlayer(
      client,
      profile,
      id,
      visitorData,
    );
    if (status != HttpStatus.ok || response == null) {
      stdout.writeln('DIAG $label playerHttp=$status');
      return;
    }
    final playability = youTubePlayabilityError(response) ?? 'OK';
    final muxed = youTubeMuxedCandidates(response);
    final adaptive = youTubeAdaptiveCandidates(response);
    final streamingData = _f(response, 'streamingData');
    final ciphered = _cipheredCount(streamingData);
    final sabr = _f(streamingData, 'serverAbrStreamingUrl') != null;
    stdout.writeln(
      'DIAG $label playability=$playability muxed=${muxed.length} '
      'adapV=${adaptive.videos.length} adapA=${adaptive.audios.length} '
      'ciphered=$ciphered sabr=$sabr',
    );
    if (playability != 'OK') return;

    final Uri? target;
    if (muxed.isNotEmpty) {
      target = muxed.first.url;
    } else if (adaptive.videos.isNotEmpty) {
      target = adaptive.videos.first.url;
    } else {
      stdout.writeln('DIAG $label probe=none');
      return;
    }
    for (final ua in profile.probeUserAgents) {
      final uaLabel = ua == null ? 'none' : 'set';
      final (getStatus, ftyp) = await _probe(client, target, ua, head: false);
      stdout.writeln(
        'DIAG $label probeGET ua=$uaLabel status=$getStatus ftyp=$ftyp',
      );
      if (getStatus == HttpStatus.forbidden) {
        await Future<void>.delayed(const Duration(seconds: 8));
        final (retryStatus, retryFtyp) = await _probe(
          client,
          target,
          ua,
          head: false,
        );
        stdout.writeln(
          'DIAG $label probeGET+8s ua=$uaLabel status=$retryStatus '
          'ftyp=$retryFtyp',
        );
      }
      if (getStatus == HttpStatus.ok ||
          getStatus == HttpStatus.partialContent) {
        final (headStatus, _) = await _probe(client, target, ua, head: true);
        stdout.writeln('DIAG $label probeHEAD ua=$uaLabel status=$headStatus');
        break;
      }
    }
    if (muxed.isEmpty && adaptive.audios.isNotEmpty) {
      final (audioStatus, audioFtyp) = await _probe(
        client,
        adaptive.audios.first.url,
        profile.probeUserAgents.first,
        head: false,
      );
      stdout.writeln(
        'DIAG $label probeAudio status=$audioStatus ftyp=$audioFtyp',
      );
    }
  } catch (e) {
    stdout.writeln('DIAG $label exception=$e');
  }
}

Future<void> main() async {
  final client = HttpClient()..connectionTimeout = _t;
  try {
    final visitorData = await _visitorData(client);
    stdout.writeln('DIAG visitorData=${visitorData != null}');
    final profiles = <_Profile>[
      for (final p in youTubeProfiles)
        (
          label: p.clientName,
          clientName: p.clientName,
          clientVersion: p.clientVersion,
          userAgent: p.userAgent,
          headerClientName: p.headerClientName,
          extra: p.client,
          probeUserAgents: [p.userAgent],
        ),
      (
        label: 'TVHTML5_SIMPLY',
        clientName: 'TVHTML5_SIMPLY',
        clientVersion: '1.0',
        userAgent: _samsungUa,
        headerClientName: 75,
        extra: const {},
        probeUserAgents: const [_samsungUa, null, _visionUa],
      ),
      (
        label: 'MWEB',
        clientName: 'MWEB',
        clientVersion: '2.20260708.05.00',
        userAgent: _mwebUa,
        headerClientName: 2,
        extra: const {},
        probeUserAgents: const [_mwebUa],
      ),
      (
        label: 'WEB_EMBEDDED_PLAYER',
        clientName: 'WEB_EMBEDDED_PLAYER',
        clientVersion: '2.20260708.00.00',
        userAgent: _webEmbeddedUa,
        headerClientName: 56,
        extra: const {},
        probeUserAgents: const [_webEmbeddedUa],
      ),
    ];
    const videos = ['jB7dhzsucMs', 'I0wufgGa6VI', 'w38GvveKwPI'];
    for (final id in videos) {
      stdout.writeln('DIAG BASELINE video=$id begin');
      try {
        final media = await resolveSocialVideo(
          Uri.https('www.youtube.com', '/watch', {'v': id}),
        ).timeout(const Duration(seconds: 90));
        final item = media.items.single;
        stdout.writeln(
          'DIAG BASELINE video=$id ok audio=${item.audio != null}',
        );
      } catch (e) {
        final detail = e is ResolutionFailure
            ? 'code=${e.code} status=${e.status}'
            : '$e';
        stdout.writeln('DIAG BASELINE video=$id error=$detail');
      }
      for (final profile in profiles) {
        await _diagProfile(client, id, profile, visitorData);
      }
    }
    stdout.writeln('DIAG DONE');
  } catch (e) {
    stdout.writeln('DIAG FATAL $e');
  } finally {
    client.close(force: true);
  }
}
