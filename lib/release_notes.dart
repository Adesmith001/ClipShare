import 'package:material_ui/material_ui.dart';

typedef ReleaseNotes = ({String version, Map<String, String> features});

const releases = <String, ReleaseNotes>{
  '21': (
    version: '0.2.12',
    features: {
      'Grab a copied link': 'Copy a link in Instagram, TikTok, YouTube, X, Threads, Pinterest, or any app, then tap Grab copied link beside Media link. ClipShare reads the clipboard only when you tap that button, because Android and iPhone both require the tap: Android shows a system notice each time the clipboard is read, and iPhone may ask you to allow pasting.',
    },
  ),
  '20': (
    version: '0.2.11',
    features: {
      'More reliable video downloads': 'Some videos still refused to start with a provider error even after retrying. ClipShare now tries additional supported stream profiles before giving up, and records which ones were refused so failures are easier to diagnose.',
    },
  ),
  '19': (
    version: '0.2.10',
    features: {
      'More reliable downloads for larger videos': 'Some longer, higher-quality videos could fail to start with a provider error even though the same link played fine in a browser. ClipShare now waits briefly and retries those streams before giving up.',
    },
  ),
  '18': (
    version: '0.2.9',
    features: {
      'YouTube downloads file into the YouTube folder': 'YouTube videos whose sound and picture arrive as separate tracks are combined on your phone and filed in ClipShare’s YouTube folder with your other downloads — play them there, or export to Photos whenever you like.',
    },
  ),
  '17': (
    version: '0.2.8',
    features: {
      'More reliable YouTube downloads': 'Paste a public YouTube link to download matching MP4 audio and video. ClipShare now talks to YouTube directly with several supported client profiles and keeps trying the next one when YouTube refuses a stream.',
      'Threads links download more reliably': 'Short Threads links and post share links now resolve to the original post, and links pasted without https:// are accepted too.',
    },
  ),
  '16': (
    version: '0.2.7',
    features: {
      'Download from Threads':
          'Save photos, videos, and carousels from public Threads posts.',
      'More reliable X downloads': 'Public X posts can use an alternate metadata service when the embed service is unavailable.',
    },
  ),
  '15': (
    version: '0.2.6',
    features: {
      'Improved X and YouTube resolution': 'Try more supported public-video response formats and combined MP4 streams. Provider restrictions may still prevent downloads.',
      'Download diagnostics': 'Help and feedback retains privacy-filtered device errors and recovery events for 30 days.',
    },
  ),
  '14': (
    version: '0.2.5',
    features: {
      'Select downloads faster': 'Long-press a download to start selecting. Tap other photos or videos to add them. Use Select all to select everything in the current view, then choose an action.',
      'Swipe through carousels': 'Open any carousel item and swipe left or right. The counter shows your place, and you can play video slides right inside the viewer.',
      'Improved Reel sharing on iPhone': 'In Instagram, open a Reel and tap Share, then choose ClipShare and Continue with Instagram.',
      'Updates when you open ClipShare': 'If ClipShare shows Update required, tap Update now to install the latest release through your store.',
    },
  ),
};

class ReleaseNotesScreen extends StatelessWidget {
  const ReleaseNotesScreen({super.key, required this.notes});

  final ReleaseNotes notes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('What’s new')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                'Version ${notes.version}',
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 24),
              for (final feature in notes.features.entries) ...[
                Text(feature.key, style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(feature.value),
                const SizedBox(height: 24),
              ],
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Align(
          alignment: Alignment.center,
          heightFactor: 1,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 592),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Continue'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
