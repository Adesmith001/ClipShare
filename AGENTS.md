# ClipShare repository and releases

Adesmith001/ClipShare, main, is the source of truth for both Android and iOS. ClipShare-ios is a retired signing mirror. Preserve existing local uncommitted work when integrating changes.

Use the existing GitHub Actions Store beta build and Upload IPA to TestFlight workflows for iOS distribution. Do not manually upload IPA files or replace the upload workflow. The user authorized automatic builds and TestFlight uploads on every push to main. Preserve the live YouTube release check; failed verification must block TestFlight uploads.

Android Beta AAB builds the signed beta application bundle with the existing upload key. The user uploads the AAB to Google Play manually. Do not publish it automatically or generate a replacement signing key.
