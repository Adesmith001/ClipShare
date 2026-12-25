import 'package:flutter/services.dart';

import 'social_video.dart';

/// The clipboard text plus the first link ClipShare can download.
///
/// [text] is empty when the clipboard could not be read at all, which
/// includes a declined iOS paste prompt.
typedef CopiedLink = ({String text, Uri? link});

/// Reads the system clipboard and picks the first supported media link.
///
/// Only call this from an explicit user action such as a button tap. Both
/// platforms treat clipboard reads as sensitive:
///
/// * Android 10 and later only serve a read to the app that has focus, so a
///   background grabber is not possible. Android 12 and later shows a system
///   chip ("ClipShare pasted from …") every time the clipboard is read, so
///   reading on launch or on resume would be noisy.
/// * iOS 16 and later asks for paste permission for a programmatic read. The
///   prompt is skipped only when the read comes from a `UIPasteControl` or the
///   person already allowed ClipShare to paste.
///
/// The link shapes come from [extractMediaLink], so the grabber accepts
/// exactly what the Media link field accepts, including links copied without
/// a scheme.
Future<CopiedLink> readCopiedLink() async {
  ClipboardData? data;
  try {
    data = await Clipboard.getData(Clipboard.kTextPlain);
  } on PlatformException {
    return (text: '', link: null);
  }
  final text = data?.text ?? '';
  if (text.trim().isEmpty) return (text: '', link: null);
  return (text: text, link: extractMediaLink(text));
}
