import 'dart:io';

import 'package:clipshare/diagnostics.dart';
import 'package:clipshare/library_help.dart';
import 'package:clipshare/social_video.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('X falls back when primary media details contain no playable media', () {
    final post = {
      'mediaDetails': [
        {
          'type': 'video',
          'video_info': {'variants': []},
        },
      ],
      'video': {
        'variants': [
          {'src': 'https://video.twimg.com/video.mp4'},
        ],
      },
    };
    expect(xMedia(post).single.url.path, '/video.mp4');
  });

  test('reported link shapes are recognized and classified', () {
    final x = Uri.parse(
      'https://x.com/example/status/1234567890123456789/video/1?a=example&s=46',
    );
    final youtube = Uri.parse('https://youtu.be/Dpp1sIL1m5Q');
    expect(isSocialVideo(x), isTrue);
    expect(isSocialVideo(youtube), isTrue);
    expect(diagnosticProvider(x), 'x');
    expect(diagnosticProvider(youtube), 'youtube');
  });

  test('X alternate media schema keeps existing HTTPS CDN restrictions', () {
    final post = {
      'extended_entities': {
        'media': [
          {
            'video_info': {
              'variants': [
                {'url': 'https://evil.example/video.mp4', 'bitrate': 999999},
                {'url': 'http://video.twimg.com/video.mp4', 'bitrate': 99999},
                {'url': 'https://video.twimg.com/path/low.mp4', 'bitrate': 100},
                {
                  'url': 'https://video.twimg.com/path/high.mp4',
                  'bitrate': 200,
                },
              ],
            },
          },
        ],
      },
    };
    expect(xMedia(post).single.url.path, '/path/high.mp4');
  });

  test('journal persists pre-entry failures, prunes old events and reports recovery separately', () async {
    final root = await Directory.systemTemp.createTemp(
      'clipshare-diagnostics-',
    );
    addTearDown(() => root.delete(recursive: true));
    final now = DateTime.utc(2026, 12, 20);
    final journal = DiagnosticJournal(root, now: () => now);
    Future<void> record(
      String code,
      DateTime at, {
      String provider = 'x',
      int? status,
      String? agent,
    }) => journal.record(
      DiagnosticEvent(
        provider: provider,
        stage: 'resolution',
        code: code,
        at: at,
        status: status,
        agent: agent,
      ),
    );
    await record('provider_http', now, status: 429);
    await record(
      'provider_http',
      now,
      provider: 'youtube',
      status: 403,
      agent: 'TVHTML5_SIMPLY',
    );
    await record('provider_empty', now.subtract(const Duration(days: 31)));
    await record('quarantined', now);
    await record('recovered', now.subtract(const Duration(days: 30)));
    await record(
      'https://secret.example/?token=secret',
      now,
      provider: 'secret-token',
    );
    final restarted = DiagnosticJournal(root, now: () => now);
    final events = await restarted.read();
    expect(events, hasLength(5));
    expect(await root.list().length, 5);
    final report = diagnosticReport({
      'diagnostics': events.map((e) => e.toJson()).toList(),
    }, []);
    expect(report, contains('x / resolution / provider_http (HTTP 429)'));
    expect(
      report,
      contains(
        'youtube / resolution / provider_http via TVHTML5_SIMPLY (HTTP 403)',
      ),
    );
    expect(report, contains('Quarantined records (30 days): 1'));
    expect(report, contains('Recovered records (30 days): 1'));
    expect(report, isNot(contains('provider_empty')));
    expect(report, isNot(contains('secret')));
    expect(
      await DiagnosticJournal(
        root,
        now: () => now.add(const Duration(days: 1)),
      ).read(),
      hasLength(4),
    );
  });
}
