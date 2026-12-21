import 'dart:convert';
import 'dart:io';
import 'dart:math';

const diagnosticRetention = Duration(days: 30);
const diagnosticProviders = {
  'x',
  'youtube',
  'instagram',
  'tiktok',
  'pinterest',
  'threads',
  'direct',
  'unknown',
};
const diagnosticStages = {
  'recognition',
  'resolution',
  'stream_selection',
  'enqueue',
  'download',
  'validation',
  'reconcile',
  'library',
  'profile',
};
const diagnosticCodes = {
  'unsupported',
  'invalid_media',
  'provider_http',
  'rate_limited',
  'provider_empty',
  'provider_response',
  'no_combined_stream',
  'unsafe_stream',
  'unavailable',
  'network',
  'timeout',
  'sign_in_required',
  'tiktok_unavailable',
  'download_action_failed',
  'invalid_argument',
  'http_error',
  'source_unavailable',
  'server_error',
  'network_error',
  'storage_unavailable',
  'storage_full',
  'file_error',
  'file_missing',
  'download_missing',
  'download_failed',
  'too_many_redirects',
  'cannot_resume',
  'file_exists',
  'interrupted',
  'shared_links_unavailable',
  'library_action_failed',
  'unknown',
  'quarantined',
  'recovered',
};

const diagnosticAgents = {
  'VISIONOS',
  'TVHTML5',
  'ANDROID',
  'IOS_PRODUCER',
  'TVHTML5_SIMPLY',
  'MWEB',
};

String diagnosticProvider(Uri? uri) {
  final host = uri?.host.toLowerCase() ?? '';
  bool domain(String value) => host == value || host.endsWith('.$value');
  if (domain('x.com') || domain('twitter.com')) return 'x';
  if (domain('youtube.com') || host == 'youtu.be') return 'youtube';
  if (domain('instagram.com')) return 'instagram';
  if (domain('tiktok.com')) return 'tiktok';
  if (domain('pinterest.com') || host == 'pin.it') return 'pinterest';
  if (domain('threads.com') || domain('threads.net')) return 'threads';
  return uri?.scheme == 'https' ? 'direct' : 'unknown';
}

/// Only fixed vocabulary, time and a numeric HTTP status enter the journal.
/// No raw exceptions, URLs, identifiers, titles or request data are serialized.
class DiagnosticEvent {
  DiagnosticEvent({
    required String provider,
    required String stage,
    required String code,
    required this.at,
    int? status,
    String? agent,
  }) : provider = diagnosticProviders.contains(provider) ? provider : 'unknown',
       stage = diagnosticStages.contains(stage) ? stage : 'library',
       code = diagnosticCodes.contains(code) ? code : 'unknown',
       status = status != null && status >= 100 && status <= 599
           ? status
           : null,
       agent = diagnosticAgents.contains(agent) ? agent : null;

  final String provider, stage, code;
  final DateTime at;
  final int? status;
  final String? agent;

  Map<String, Object> toJson() => {
    'provider': provider,
    'stage': stage,
    'code': code,
    'at': at.millisecondsSinceEpoch,
    'status': ?status,
    'agent': ?agent,
  };

  static DiagnosticEvent? parse(Object? value) {
    if (value is! Map) return null;
    final provider = value['provider'],
        stage = value['stage'],
        code = value['code'],
        at = value['at'];
    if (!diagnosticProviders.contains(provider) ||
        !diagnosticStages.contains(stage) ||
        !diagnosticCodes.contains(code) ||
        at is! int) {
      return null;
    }
    try {
      return DiagnosticEvent(
        provider: provider as String,
        stage: stage as String,
        code: code as String,
        at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
        status: value['status'] is int ? value['status'] as int : null,
        agent: value['agent'] is String ? value['agent'] as String : null,
      );
    } on ArgumentError {
      return null;
    }
  }

  String get description =>
      '$provider / $stage / $code'
      '${agent == null ? '' : ' via $agent'}'
      '${status == null ? '' : ' (HTTP $status)'}';
}

class DiagnosticJournal {
  DiagnosticJournal(this.directory, {DateTime Function()? now})
    : now = now ?? DateTime.now;
  final Directory directory;
  final DateTime Function() now;

  Future<void> record(DiagnosticEvent event) async {
    await directory.create(recursive: true);
    final suffix = List.generate(
      4,
      (_) => Random.secure().nextInt(1 << 30).toRadixString(16),
    ).join();
    final path = '${directory.path}${Platform.pathSeparator}$suffix';
    final temp = File('$path.tmp');
    await temp.writeAsString(jsonEncode(event.toJson()), flush: true);
    await temp.rename('$path.json');
    await read();
  }

  Future<List<DiagnosticEvent>> read() async {
    final events = <DiagnosticEvent>[];
    if (!await directory.exists()) return events;
    final cutoff = now().toUtc().subtract(diagnosticRetention);
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File || !file.path.endsWith('.json')) continue;
      try {
        final event = DiagnosticEvent.parse(
          jsonDecode(await file.readAsString()),
        );
        if (event == null || event.at.isBefore(cutoff)) {
          await file.delete();
        } else {
          events.add(event);
        }
      } on FormatException {
        await file.delete();
      } on FileSystemException {
        // An inaccessible record must not prevent healthy events from loading.
      }
    }
    events.sort((a, b) => b.at.compareTo(a.at));
    return events;
  }
}

typedef ProfileOutcome = ({String agent, String code, int? status});

class ResolutionFailure implements Exception {
  const ResolutionFailure(
    this.stage,
    this.code, {
    this.status,
    this.profileOutcomes = const [],
  });
  final String stage, code;
  final int? status;
  final List<ProfileOutcome> profileOutcomes;
}
