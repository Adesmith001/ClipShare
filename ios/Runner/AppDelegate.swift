import AVFoundation
import AVKit
import Flutter
import ImageIO
import Photos
import StoreKit
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let mediaMerge = FlutterMethodChannel(
      name: "clipshare/media_merge",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    mediaMerge.setMethodCallHandler { call, result in
      let toLibrary = call.method == "mergeAndSaveToLibrary"
      guard call.method == "mergeAndSave" || toLibrary else { result(FlutterMethodNotImplemented); return }
      guard let arguments = call.arguments as? [String: String],
            let video = arguments["video"], let audio = arguments["audio"] else {
        result(FlutterError(code: "invalid_argument", message: nil, details: nil))
        return
      }
      let source = arguments["source"].flatMap { URL(string: $0) }
      guard !toLibrary || source != nil else {
        result(FlutterError(code: "invalid_argument", message: nil, details: nil))
        return
      }
      Task { @MainActor in
        let output = FileManager.default.temporaryDirectory
          .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        do {
          try await Self.mergeMedia(video: URL(fileURLWithPath: video), audio: URL(fileURLWithPath: audio), output: output)
          if toLibrary, let source {
            // Filed in the in-app library (e.g. the YouTube folder)
            // instead of the system photo library.
            let saved = try BackgroundDownloads.registerMergedVideo(
              output, source: source, title: arguments["title"],
              slot: arguments["slot"].flatMap { Int($0) } ?? 0,
              position: arguments["position"],
              sourceAlias: arguments["sharedSource"].flatMap { URL(string: $0) },
              folder: arguments["folder"]
            )
            try? FileManager.default.removeItem(at: output)
            result(saved)
          } else {
            self.saveToPhotos(output) { value in
              try? FileManager.default.removeItem(at: output)
              result(value)
            }
          }
        } catch {
          try? FileManager.default.removeItem(at: output)
          result(FlutterError(code: "merge_failed", message: nil, details: nil))
        }
      }
    }
    let preferences = FlutterMethodChannel(
      name: "clipshare/preferences",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    preferences.setMethodCallHandler { call, result in
      let defaults = UserDefaults.standard
      switch call.method {
      case "read":
        var values = defaults.dictionary(forKey: "clipshare_settings") ?? [:]
        if defaults.bool(forKey: "clipshare_tutorial_seen") {
          values["tutorialSeen"] = "true"
        }
        values["installedBuild"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        values["seenReleaseBuild"] = defaults.string(forKey: "clipshare_seen_release_build")
        result(values)
      case "markTutorialSeen":
        defaults.set(true, forKey: "clipshare_tutorial_seen")
        result(true)
      case "markReleaseSeen":
        guard let build = call.arguments as? String,
              build == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
          result(false)
          return
        }
        defaults.set(build, forKey: "clipshare_seen_release_build")
        result(true)
      case "write":
        let allowed: [String: Set<String>] = [
          "theme": ["system", "light", "dark"],
          "filter": ["All", "Photos", "Videos"],
          "sort": ["newest", "oldest"],
        ]
        guard let values = call.arguments as? [String: String],
              Set(values.keys) == Set(allowed.keys),
              values.allSatisfy({ allowed[$0.key]?.contains($0.value) == true }) else {
          result(FlutterError(code: "invalid_argument", message: nil, details: nil))
          return
        }
        defaults.set(values, forKey: "clipshare_settings")
        result(true)
      default: result(FlutterMethodNotImplemented)
      }
    }
    let updates = FlutterMethodChannel(
      name: "clipshare/updates",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    updates.setMethodCallHandler { call, result in
      switch call.method {
      case "openStore":
        guard let address = call.arguments as? String, let url = URL(string: address),
              url.scheme == "https", ["apps.apple.com", "testflight.apple.com"].contains(url.host ?? "") else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
      case "iosInstall":
        Task { @MainActor in
          guard let bundleId = Bundle.main.bundleIdentifier,
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                let build = Int(version) else {
            result(nil)
            return
          }
          let distribution: String
          if #available(iOS 16.0, *),
             let install = try? await AppTransaction.shared, case .verified(let transaction) = install {
            if transaction.environment == .production {
              distribution = "appStore"
            } else if transaction.environment == .sandbox && bundleId == "com.adesmith001.clipshare.beta" {
              distribution = "testflight"
            } else {
              result(nil)
              return
            }
          } else {
            result(nil)
            return
          }
          result(["bundleId": bundleId, "distribution": distribution, "build": build,
                  "osVersion": UIDevice.current.systemVersion])
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
    let channel = FlutterMethodChannel(
      name: "clipshare/shared_links",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    BackgroundDownloads.didChange = { channel.invokeMethod("changed", arguments: nil) }
    BackgroundDownloads.reconcile(protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable) { _ in }
    _ = NotificationCenter.default.addObserver(
      forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
    ) { _ in
      BackgroundDownloads.reconcile(protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable) { _ in }
    }
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "reconcile":
        BackgroundDownloads.reconcile(protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable) { result($0) }
      case "folders", "createFolder", "deleteFolder", "renameFolder", "move", "delete", "info":
        do {
          switch call.method {
          case "folders": result(try SharedLinks.folders())
          case "createFolder", "deleteFolder", "delete":
            guard let value = call.arguments as? String else { throw URLError(.badURL) }
            if call.method == "createFolder" { result(try SharedLinks.createFolder(value)) }
            else if call.method == "deleteFolder" { result(try SharedLinks.renameFolder(value, to: nil)) }
            else { result(try BackgroundDownloads.delete(value)) }
          case "renameFolder":
            guard let args = call.arguments as? [String: String], let from = args["from"], let to = args["to"] else { throw URLError(.badURL) }
            result(try SharedLinks.renameFolder(from, to: to))
          case "move":
            guard let args = call.arguments as? [String: Any], let ids = args["ids"] as? [String], let folder = args["folder"] as? String else { throw URLError(.badURL) }
            result(try SharedLinks.move(ids, folder: folder))
          default:
            _ = try SharedLinks.entries()
            result([
              "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
              "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
              "os": "iOS \(UIDevice.current.systemVersion)",
              "storageBytes": try SharedLinks.storageBytes(),
              "recoveredEntries": try SharedLinks.recoveredEntries(),
            ])
          }
        } catch {
          result(FlutterError(code: "library_action_failed", message: nil, details: nil))
        }
      case "list":
        do {
          result(try SharedLinks.entries().map(\.channelValue))
        } catch {
          result(FlutterError(code: "shared_links_unavailable", message: nil, details: nil))
        }
      case "play":
        guard let id = call.arguments as? String,
              let self, self.playDownload(id)
        else {
          result(FlutterError(code: "video_unavailable", message: nil, details: nil))
          return
        }
        result(nil)
      case "videoUri":
        let file = (call.arguments as? String).flatMap { self?.savedFile($0) }
        result(file?.pathExtension == "mp4" ? file?.absoluteString : nil)
      case "thumbnail", "preview":
        guard let id = call.arguments as? String,
              let file = self?.savedFile(id) else {
          result(nil)
          return
        }
        if file.pathExtension == "mp4" {
          let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
          generator.appliesPreferredTrackTransform = true
          generator.maximumSize = CGSize(width: 400, height: 400)
          generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: .zero)]) {
            [generator] _, image, _, _, _ in
            _ = generator
            DispatchQueue.main.async { Self.sendPreview(image, result: result) }
          }
        } else {
          let size = call.method == "preview" ? 1600 : 400
          DispatchQueue.global(qos: .userInitiated).async {
            let image = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap {
              CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
              ] as CFDictionary)
            }
            DispatchQueue.main.async { Self.sendPreview(image, result: result) }
          }
        }
      case "addResolved":
        guard let arguments = call.arguments as? [String: String],
              let source = arguments["source"].flatMap({ URL(string: $0) }),
              SharedLinks.canonicalSource(source) != nil,
              let media = arguments["media"].flatMap({ URL(string: $0) })
        else {
          result(FlutterError(code: "invalid_argument", message: nil, details: nil))
          return
        }
        do {
          result(try BackgroundDownloads.start(
            media, inApp: true, source: source, replacingID: arguments["replacing"],
            title: arguments["title"], slot: arguments["slot"].flatMap { Int($0) } ?? 0,
            position: arguments["position"],
            sourceAlias: arguments["sharedSource"].flatMap { URL(string: $0) },
            folder: arguments["folder"]
          ))
        } catch {
          result(FlutterError(code: BackgroundDownloads.failureCode(error), message: nil, details: nil))
        }
      case "add", "retry", "cancel":
        guard let argument = call.arguments as? String else {
          result(FlutterError(code: "invalid_argument", message: nil, details: nil))
          return
        }
        do {
          switch call.method {
          case "add":
            guard let url = URL(string: argument) else { throw URLError(.badURL) }
            result(try BackgroundDownloads.start(url, inApp: true))
          case "retry":
            let entry = try SharedLinks.entry(argument)
            guard let url = URL(string: entry.url) else { throw URLError(.badURL) }
            result(try BackgroundDownloads.start(url, inApp: true, replacingID: argument))
          default:
            result(try BackgroundDownloads.cancel(argument))
          }
        } catch {
          result(FlutterError(code: BackgroundDownloads.failureCode(error), message: nil, details: nil))
        }
      case "saveToPhotos", "exportToFiles", "export":
        guard let id = call.arguments as? String, let file = self?.savedFile(id) else {
          result(FlutterError(code: "video_unavailable", message: nil, details: nil))
          return
        }
        if call.method == "saveToPhotos" || call.method == "export" {
          self?.saveToPhotos(file, result: result)
        } else if let presenter = self?.presenter() {
          presenter.present(UIDocumentPickerViewController(forExporting: [file], asCopy: true), animated: true)
          result(true)
        } else {
          result(FlutterError(code: "export_unavailable", message: nil, details: nil))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if !BackgroundDownloads.reconnect(identifier: identifier, completion: completionHandler) {
      super.application(
        application, handleEventsForBackgroundURLSession: identifier,
        completionHandler: completionHandler
      )
    }
  }

  private func playDownload(_ id: String) -> Bool {
    guard let file = savedFile(id), file.pathExtension == "mp4",
          let root = presenter() else { return false }

    let player = AVPlayer(url: file)
    let controller = AVPlayerViewController()
    controller.player = player
    root.present(controller, animated: true) { player.play() }
    return true
  }

  private static func sendPreview(_ image: CGImage?, result: FlutterResult) {
    let data = image.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.85) }
    result(data.map { FlutterStandardTypedData(bytes: $0) })
  }

  private func savedFile(_ id: String) -> URL? {
    guard let entry = try? SharedLinks.entry(id), entry.state == .saved,
          let file = try? SharedLinks.file(id, suffix: entry.imageExtension ?? "mp4"),
          FileManager.default.fileExists(atPath: file.path)
    else { return nil }
    return file
  }

  static func mergeMedia(video: URL, audio: URL, output: URL) async throws {
    let videoAsset = AVURLAsset(url: video)
    let audioAsset = AVURLAsset(url: audio)
    guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
          let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
      throw URLError(.cannotDecodeContentData)
    }
    let composition = AVMutableComposition()
    guard let videoDestination = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          let audioDestination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      throw URLError(.cannotDecodeContentData)
    }
    let videoRange = try await videoTrack.load(.timeRange)
    let audioRange = try await audioTrack.load(.timeRange)
    guard videoRange.duration.isNumeric, audioRange.duration.isNumeric,
          videoRange.duration > .zero, audioRange.duration > .zero else {
      throw URLError(.cannotDecodeContentData)
    }
    try videoDestination.insertTimeRange(videoRange, of: videoTrack, at: .zero)
    videoDestination.preferredTransform = try await videoTrack.load(.preferredTransform)
    try audioDestination.insertTimeRange(CMTimeRange(start: audioRange.start, duration: CMTimeMinimum(videoRange.duration, audioRange.duration)), of: audioTrack, at: .zero)
    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
          export.supportedFileTypes.contains(.mp4) else { throw URLError(.cannotDecodeContentData) }
    export.outputURL = output
    export.outputFileType = .mp4
    export.shouldOptimizeForNetworkUse = true
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      export.exportAsynchronously { continuation.resume() }
    }
    guard export.status == .completed else { throw export.error ?? URLError(.cannotDecodeContentData) }
  }

  private func presenter() -> UIViewController? {
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    let root = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
    return root?.presentedViewController == nil ? root : nil
  }

  private func saveToPhotos(_ file: URL, result: @escaping FlutterResult) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(FlutterError(code: "photos_denied", message: nil, details: nil))
        }
        return
      }
      var resource = file
      if file.pathExtension == "webp" {
        let png = FileManager.default.temporaryDirectory
          .appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let output = CGImageDestinationCreateWithURL(
            png as CFURL, UTType.png.identifier as CFString, 1, nil
           ) {
          CGImageDestinationAddImageFromSource(output, source, 0, nil)
          if CGImageDestinationFinalize(output) { resource = png }
        }
        if resource == file {
          try? FileManager.default.removeItem(at: png)
          DispatchQueue.main.async {
            result(FlutterError(code: "export_failed", message: nil, details: nil))
          }
          return
        }
      }
      PHPhotoLibrary.shared().performChanges { [resource] in
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: file.pathExtension == "mp4" ? .video : .photo,
                            fileURL: resource, options: nil)
      } completionHandler: { [resource] saved, _ in
        if resource != file { try? FileManager.default.removeItem(at: resource) }
        DispatchQueue.main.async {
          if saved {
            result(true)
          } else {
            result(FlutterError(code: "export_failed", message: nil, details: nil))
          }
        }
      }
    }
  }
}
