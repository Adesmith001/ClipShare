import 'package:clipshare/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const downloads = MethodChannel('clipshare/shared_links');
  const copiedLink =
      'https://www.tiktok.com/@clipshare/video/7312345678901234567?is_from_webapp=1';
  late String? clipboardText;
  late int clipboardReads;
  late String? queued;

  setUp(() {
    clipboardText = null;
    clipboardReads = 0;
    queued = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        clipboardReads++;
        return clipboardText == null ? null : {'text': clipboardText};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(downloads, (call) async {
      if (call.method == 'add') {
        queued = call.arguments as String;
        return true;
      }
      return call.method == 'list' ? <Object?>[] : null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(downloads, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> open(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(const ClipShareApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search downloads'));
    await tester.pumpAndSettle();
  }

  String fieldText(WidgetTester tester) {
    final field = tester.widget<TextField>(find.byKey(const Key('mediaLink')));
    return field.controller!.text;
  }

  testWidgets('waits for a tap before reading the clipboard', (tester) async {
    clipboardText = 'Copy this: $copiedLink';
    await open(tester);
    expect(clipboardReads, 0);
    expect(fieldText(tester), isEmpty);
  });

  testWidgets('grabs a copied post link into the media link field', (
    tester,
  ) async {
    clipboardText = 'Look at this $copiedLink';
    await open(tester);
    await tester.tap(find.byKey(const Key('grabLink')));
    await tester.pumpAndSettle();
    expect(clipboardReads, 1);
    expect(fieldText(tester), copiedLink);
    expect(
      find.text('Grabbed a link from www.tiktok.com. Tap + to add it.'),
      findsOneWidget,
    );
    expect(queued, isNull);
  });

  testWidgets('adds the link when the field already holds the copy', (
    tester,
  ) async {
    const direct = 'https://example.com/clip.mp4';
    clipboardText = direct;
    await open(tester);
    await tester.enterText(find.byKey(const Key('mediaLink')), direct);
    await tester.tap(find.byKey(const Key('grabLink')));
    await tester.pumpAndSettle();
    expect(queued, direct);
  });

  testWidgets('explains when the copied text has no supported link', (
    tester,
  ) async {
    clipboardText = 'Meeting notes for Thursday';
    await open(tester);
    await tester.tap(find.byKey(const Key('grabLink')));
    await tester.pumpAndSettle();
    expect(fieldText(tester), isEmpty);
    expect(
      find.text('The copied text has no supported link.'),
      findsOneWidget,
    );
  });

  testWidgets('explains when the clipboard cannot be read', (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('grabLink')));
    await tester.pumpAndSettle();
    expect(
      find.text('No link to grab. Copy a link, then tap again.'),
      findsOneWidget,
    );
  });
}
