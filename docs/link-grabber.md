# Grabbing links on Android and iPhone

ClipShare now takes a link from three places. The first two were already in the
repository; the third, the **Grab copied link** button, is new.

| Path | Android | iPhone | Needs a tap first |
| --- | --- | --- | --- |
| Share sheet (`ACTION_SEND` / `NSExtensionActivationRule`) | `ShareActivity` | `ShareExtension` | Yes — the person picks ClipShare |
| Media link field | Flutter `TextField` | Flutter `TextField` | Yes — paste |
| **Grab copied link** button | `ClipboardManager` read | `UIPasteboard` read | Yes — the button tap is the trigger |

Both supported platforms hold the same rule: **an app may only read the
clipboard while it is in the foreground after a clear user action.** There is no
permission that grants background clipboard access on either platform, so a
"grabber" that silently collects links while the app is closed is not possible
and would be rejected by App Review and Play Review anyway. The button is the
smallest honest implementation.

## What the button does

`lib/clipboard_grab.dart` reads the clipboard once, hands the text to
`extractMediaLink` from `lib/social_video.dart`, and returns the first link that
the Media link field already accepts. `_grabLink` in `lib/main.dart`:

1. Fills the Media link field with that link and reports the source host.
2. Submits immediately when the field already holds the same link, so tapping
   twice is the same as paste-then-add.
3. Explains what it found when the clipboard holds plain text, and explains when
   the clipboard could not be read at all (an empty clipboard, or a declined iOS
   paste prompt).

Because the parsing is the same function the field uses, every provider ClipShare
supports is grabbed: Instagram, X, YouTube, TikTok, Threads, Pinterest, `pin.it`
and `vm.tiktok.com` short links, direct MP4/JPEG/PNG/WebP URLs, and links copied
without `https://`.

## Platform behaviour you cannot design away

### Android

* Android 10 (API 29) and later only serve a clipboard read to the app that has
  input focus, or the default input method. A foreground tap works; a background
  service or a widget refresh does not.
* Android 12 (API 31) and later shows a system chip — "ClipShare pasted from
  Chrome" — every time the clipboard is read. It cannot be suppressed. Reading on
  launch or on every resume would therefore spam the user, which is why the
  button is the only trigger.
* Android 13 and later also shows a clipboard preview overlay for the copied
  content; ClipShare does not control that either.
* No permission is needed. `READ_CLIPBOARD` is a system-internal permission and
  is ignored for normal apps.
* `ClipShare` is already registered for `ACTION_SEND` `text/plain` in
  `android/app/src/main/AndroidManifest.xml`, so "Share → ClipShare" already
  bypasses the clipboard entirely. That remains the fastest path on Android.

### iOS

* iOS 16 and later asks "Allow Paste?" the first time an app programmatically
  reads `UIPasteboard.general.string` (ClipShare's `Clipboard.getData`). The
  answer is remembered about the paste source, so repeated grabs from the same
  app usually stop prompting.
* iOS 14 and 15 show a banner instead of a prompt.
* `UIPasteControl` is the only control Apple exempts from the prompt: it is a
  system paste button the user taps, and the paste is performed by the system.
  Placing one in Flutter needs a platform view (see "Upgrading the iOS paste").
* The Share Extension in `ios/ShareExtension` is already registered for web URLs
  and text, so "Share → ClipShare" from Safari, Instagram, TikTok, X or YouTube
  never touches the clipboard.
* Universal Clipboard means a link copied on a Mac can be grabbed on the iPhone.

## Upgrading the iOS paste (optional)

To lose the prompt without losing the tap requirement, wrap `UIPasteControl` in a
platform view and show it instead of the grab button on iOS 16 and later:

1. Add a `FlutterPlatformView` whose `view` returns a `UIPasteControl` with
   `target`/`action` set to a handler that extracts the link and posts it to a
   `FlutterMethodChannel` (`clipshare/clipboard`, method `pasted`).
2. Register the factory with `engineBridge.pluginRegistry.registrar(forPlugin:)`
   in `AppDelegate.didInitializeImplicitFlutterEngine`.
3. On the Dart side, render `UiKitView(viewType: 'clipshare/pasteControl')` for
   `Platform.isIOS`, and keep the Flutter button for Android.
4. Style it with `UIPasteControl.Configuration` (`baseForegroundColor`,
   `baseBackgroundColor`, `cornerRadius`) so it matches the deep-plum palette.

This is worth doing if iOS users find the prompt noisy. It does not change what
can be grabbed, only how the permission is expressed.

## Other entry points worth adding later

* **Android process-text menu** — `ACTION_PROCESS_TEXT` is already declared in
  `<queries>`; adding a `PROCESS_TEXT` intent filter to a trampoline activity
  makes ClipShare appear in the long-press "Copy/Share" menu of any text field.
  This is the closest thing Android has to an automatic grabber, and it is still
  an explicit action.
* **Android Quick Settings tile** — one tap in the notification shade copies the
  clipboard link straight into the queue.
* **iOS Shortcuts / App Intents** — an App Intent that accepts a URL or reads the
  clipboard lets people build automations ("when I copy a link from TikTok …").
  Shortcuts runs with the person's consent, so it does not break the paste rule.
* **Share-sheet preselect** — `NSExtensionActivationRule` may be narrowed to a
  predicate so the extension appears only for supported hosts.

Do not add a launch-time or resume-time clipboard read. On Android it triggers
the system chip on every foreground transition, and on iOS it either prompts
unprompted or reads the pasteboard without consent — both are review findings.

## Verifying

Android (device or emulator, API 31+):

1. Copy a TikTok video link in Chrome. Open ClipShare and tap **Grab copied
   link**. The field fills, the snackbar names `www.tiktok.com`, and the system
   chip appears once. Tap **+** to queue it.
2. Copy a link, then press the button twice: the second tap queues the link.
3. Copy plain text (not a link). The field stays empty and ClipShare says the
   copied text has no supported link.

iPhone (iOS 16+):

1. Copy an Instagram Reel link in Safari. Open ClipShare, tap **Grab copied
   link**, and allow the paste prompt. The field fills.
2. Decline the prompt on a second grab and confirm ClipShare explains that
   nothing could be read instead of showing an error.
3. Share an MP4 page from Safari to ClipShare and confirm the extension path is
   unchanged.

Automated checks cover the Dart side only:

```sh
flutter test test/clipboard_grab_test.dart
```
