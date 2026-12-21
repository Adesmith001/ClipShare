import 'package:clipshare/diagnostics.dart';
import 'package:clipshare/social_video.dart';
import 'package:flutter_test/flutter_test.dart';

Uri trackUrl(
  String client,
  String mime, [
  String host = 'r1.googlevideo.com',
]) => Uri.parse(
  'https://$host/videoplayback?'
  'mime=${Uri.encodeComponent(mime)}&c=$client&expire=9999999999',
);

Map<String, Object?> muxedFormat(String client, int bitrate) => {
  'mimeType': 'video/mp4; codecs="avc1.64001F, mp4a.40.2"',
  'bitrate': bitrate,
  'url': trackUrl(client, 'video/mp4').toString(),
};

Map<String, Object?> playableResponse(String client, {bool muxed = true}) => {
  'playabilityStatus': {'status': 'OK'},
  'streamingData': {
    if (muxed) 'formats': [muxedFormat(client, 900000)],
  },
};

void main() {
  test('YouTube User-Agent follows the client named by the signed URL', () {
    expect(
      youTubeUserAgent(trackUrl('VISIONOS', 'video/mp4')),
      contains('Version/26.0 Safari'),
    );
    expect(
      youTubeUserAgent(trackUrl('TVHTML5', 'video/mp4')),
      contains('Tizen'),
    );
    expect(
      youTubeUserAgent(trackUrl('ANDROID', 'video/mp4')),
      contains('com.google.android.youtube'),
    );
    expect(
      youTubeUserAgent(trackUrl('IOS_PRODUCER', 'video/mp4')),
      contains('youtubeproducer'),
    );
    expect(youTubeUserAgent(trackUrl('WEB', 'video/mp4')), isNull);
    expect(
      youTubeUserAgent(trackUrl('TVHTML5_SIMPLY', 'video/mp4')),
      contains('Tizen'),
    );
    expect(youTubeUserAgent(trackUrl('MWEB', 'video/mp4')), contains('iPad'));
    expect(
      youTubeUserAgent(
        trackUrl('VISIONOS', 'video/mp4', 'r1.googlevideo.com.evil.test'),
      ),
      isNull,
    );
    expect(
      youTubeUserAgent(Uri.parse('https://r1.googlevideo.com/other?c=ANDROID')),
      isNull,
    );
    expect(
      isYouTubeTrack(trackUrl('VISIONOS', 'video/mp4'), 'video/mp4'),
      isTrue,
    );
    expect(
      isYouTubeTrack(
        trackUrl('VISIONOS', 'audio/mp4', 'r1.googlevideo.com.evil.test'),
        'audio/mp4',
      ),
      isFalse,
    );
  });

  test('YouTube player responses separate muxed and adaptive streams', () {
    final response = {
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {
        'formats': [
          {
            'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
            'bitrate': 400000,
            'url': trackUrl('VISIONOS', 'video/mp4').toString(),
          },
          {
            'mimeType': 'video/mp4; codecs="avc1.64001F, mp4a.40.2"',
            'bitrate': 1500000,
            'url': trackUrl(
              'VISIONOS',
              'video/mp4',
              'r2.googlevideo.com',
            ).toString(),
          },
          // Ciphered formats expose no plain URL and must be skipped.
          {
            'mimeType': 'video/mp4; codecs="avc1.64001F, mp4a.40.2"',
            'bitrate': 9999999,
            'signatureCipher': 's=abc&sp=sig&url=https://example.test/v',
          },
          {
            'mimeType': 'video/webm; codecs="vp9, opus"',
            'bitrate': 8888888,
            'url': trackUrl('VISIONOS', 'video/webm').toString(),
          },
          {
            'mimeType': 'video/mp4; codecs="avc1.64001F, mp4a.40.2"',
            'bitrate': 7777777,
            'url': trackUrl(
              'VISIONOS',
              'video/mp4',
              'googlevideo.com.evil.test',
            ).toString(),
          },
        ],
        'adaptiveFormats': [
          {
            'mimeType': 'video/mp4; codecs="avc1.640028"',
            'bitrate': 2500000,
            'url': trackUrl('VISIONOS', 'video/mp4').toString(),
          },
          {
            'mimeType': 'video/mp4; codecs="av01.0.05M.08"',
            'bitrate': 3500000,
            'url': trackUrl(
              'VISIONOS',
              'video/mp4',
              'r9.googlevideo.com',
            ).toString(),
          },
          {
            'type': 'FORMAT_STREAM_TYPE_OTF',
            'mimeType': 'video/mp4; codecs="avc1.640028"',
            'bitrate': 4500000,
            'url': trackUrl(
              'VISIONOS',
              'video/mp4',
              'r8.googlevideo.com',
            ).toString(),
          },
          {
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'bitrate': 128000,
            'url': trackUrl('VISIONOS', 'audio/mp4').toString(),
          },
          {
            'mimeType': 'audio/webm; codecs="opus"',
            'bitrate': 160000,
            'url': trackUrl('VISIONOS', 'audio/webm').toString(),
          },
        ],
      },
    };
    expect(youTubePlayabilityError(response), isNull);
    final muxed = youTubeMuxedCandidates(response);
    expect(muxed.map((stream) => stream.bitrate), [1500000, 400000]);
    final adaptive = youTubeAdaptiveCandidates(response);
    expect(adaptive.videos.map((stream) => stream.bitrate), [2500000]);
    expect(adaptive.audios.map((stream) => stream.bitrate), [128000]);
    expect(
      youTubePlayabilityError({
        'playabilityStatus': {
          'status': 'LOGIN_REQUIRED',
          'reason': 'Sign in to confirm you are not a bot',
        },
      }),
      contains('Sign in'),
    );
  });

  test('a refused stream probe falls through to the next client', () async {
    final profiles = youTubeProfiles.take(2).toList();
    final fetched = <String>[];
    final probedAgents = <String>[];
    final tracks = await resolveYouTubeWithProfiles(
      profiles,
      (profile) async {
        fetched.add(profile.clientName);
        return playableResponse(profile.clientName);
      },
      (url, mime, userAgent) async {
        probedAgents.add(userAgent);
        // The first client's signed URLs are refused with HTTP 403; the
        // next client's fresh URLs pass.
        return url.queryParameters['c'] != 'VISIONOS';
      },
    );
    expect(fetched, ['VISIONOS', 'TVHTML5']);
    expect(probedAgents, [
      youTubeProfiles[0].userAgent,
      youTubeProfiles[1].userAgent,
    ]);
    expect(tracks.audio, isNull);
    expect(tracks.video.queryParameters['c'], 'TVHTML5');
  });

  test('TVHTML5 warm-up refusals are retried before giving up', () async {
    final waits = <Duration>[];
    var probes = 0;
    final tracks = await resolveYouTubeWithProfiles(
      [youTubeProfiles[1]],
      (profile) async => playableResponse(profile.clientName),
      (url, mime, userAgent) async {
        probes++;
        // TVHTML5 stream URLs refuse requests for the first seconds
        // after issuance, then start answering.
        return probes >= 3;
      },
      wait: (delay) async {
        waits.add(delay);
      },
    );
    expect(waits, [const Duration(seconds: 4), const Duration(seconds: 8)]);
    expect(tracks.audio, isNull);
    expect(tracks.video.queryParameters['c'], 'TVHTML5');
  });

  test('an unplayable response falls through to the next client', () async {
    final profiles = youTubeProfiles.take(2).toList();
    final fetched = <String>[];
    final tracks = await resolveYouTubeWithProfiles(profiles, (profile) async {
      fetched.add(profile.clientName);
      if (profile.clientName == 'VISIONOS') {
        return {
          'playabilityStatus': {
            'status': 'LOGIN_REQUIRED',
            'reason': 'Sign in to confirm you are not a bot',
          },
        };
      }
      return playableResponse(profile.clientName);
    }, (url, mime, userAgent) async => true);
    expect(fetched, ['VISIONOS', 'TVHTML5']);
    expect(tracks.video.queryParameters['c'], 'TVHTML5');
  });

  test('separate tracks are picked when no combined stream passes', () async {
    final tracks = await resolveYouTubeWithProfiles(
      [youTubeProfiles.first],
      (profile) async => {
        'playabilityStatus': {'status': 'OK'},
        'streamingData': {
          'adaptiveFormats': [
            {
              'mimeType': 'video/mp4; codecs="avc1.640028"',
              'bitrate': 2500000,
              'url': trackUrl('VISIONOS', 'video/mp4').toString(),
            },
            {
              'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
              'bitrate': 128000,
              'url': trackUrl('VISIONOS', 'audio/mp4').toString(),
            },
          ],
        },
      },
      (url, mime, userAgent) async => true,
    );
    expect(tracks.audio, isNotNull);
    expect(isYouTubeTrack(tracks.video, 'video/mp4'), isTrue);
    expect(isYouTubeTrack(tracks.audio!, 'audio/mp4'), isTrue);
  });

  test('profile outcomes explain a refused resolution', () async {
    ResolutionFailure? captured;
    try {
      await resolveYouTubeWithProfiles(
        [youTubeProfiles.first],
        (profile) async => playableResponse(profile.clientName),
        (url, mime, userAgent) async => false,
      );
    } on ResolutionFailure catch (error) {
      captured = error;
    }
    expect(captured?.profileOutcomes, [
      (agent: 'VISIONOS', code: 'provider_http', status: 403),
    ]);
  });

  test('refusal is reported only after every client fails', () async {
    await expectLater(
      resolveYouTubeWithProfiles(
        youTubeProfiles.take(2).toList(),
        (profile) async => playableResponse(profile.clientName),
        (url, mime, userAgent) async => false,
        wait: (_) async {},
      ),
      throwsA(
        isA<ResolutionFailure>()
            .having((error) => error.code, 'code', 'provider_http')
            .having((error) => error.status, 'status', 403),
      ),
    );
    await expectLater(
      resolveYouTubeWithProfiles(
        [youTubeProfiles.first],
        (profile) async => {
          'playabilityStatus': {'status': 'OK'},
          'streamingData': <String, Object?>{},
        },
        (url, mime, userAgent) async => true,
      ),
      throwsA(
        isA<ResolutionFailure>().having(
          (error) => error.code,
          'code',
          'no_combined_stream',
        ),
      ),
    );
  });
}
