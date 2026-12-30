import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PhotoSweepCore
@preconcurrency import Photos

public struct AVAssetResult: @unchecked Sendable {
    public let asset: AVAsset?
    public let isInCloud: Bool
    public let sourceLabel: String

    public init(asset: AVAsset?, isInCloud: Bool = false, sourceLabel: String = "local") {
        self.asset = asset
        self.isInCloud = isInCloud
        self.sourceLabel = sourceLabel
    }
}

public struct ThumbnailResult: @unchecked Sendable {
    public let image: NSImage?
    public let isInCloud: Bool
    public let sourceLabel: String

    public init(image: NSImage?, isInCloud: Bool = false, sourceLabel: String = "local") {
        self.image = image
        self.isInCloud = isInCloud
        self.sourceLabel = sourceLabel
    }
}

public actor ThumbnailService {
    public static let shared = ThumbnailService()

    private let cache = NSCache<NSString, NSImage>()
    private var mediaServerBaseURL: URL?
    private var mediaServerEnabled: Bool = false
    private var nasRootPath: String = "/Volumes/Media/Photos"
    private var inFlightCount = 0
    private let maxConcurrent = 8
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {
        cache.countLimit = 450
    }

    public func configureMediaServer(baseURL: String, nasRootPath: String, enabled: Bool) {
        self.mediaServerBaseURL = UnraidMediaServerClient.normalizedBaseURL(baseURL)
        self.nasRootPath = nasRootPath
        self.mediaServerEnabled = enabled && (self.mediaServerBaseURL != nil)
    }

    private func acquireSlot() async {
        if inFlightCount < maxConcurrent {
            inFlightCount += 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            inFlightCount = max(0, inFlightCount - 1)
        }
    }

    public func loadThumbnail(
        assetId: String,
        seed: String,
        nasFallbackPath: String? = nil,
        targetSize: CGSize = CGSize(width: 480, height: 320),
        demoMode: Bool,
        allowNetwork: Bool = false,
        frameOffset: Int = 0
    ) async -> ThumbnailResult {
        let key = "\(assetId)_\(Int(targetSize.width))x\(Int(targetSize.height))_\(allowNetwork ? 1 : 0)" as NSString
        if let cached = cache.object(forKey: key) {
            return ThumbnailResult(image: cached, isInCloud: false, sourceLabel: "cache")
        }

        if demoMode {
            let cg = MockLibraryGenerator.generateSyntheticThumbnail(seed: seed, size: targetSize, frameOffset: frameOffset)
            let img = cg.map { NSImage(cgImage: $0, size: targetSize) }
            if let img { cache.setObject(img, forKey: key) }
            return ThumbnailResult(image: img, isInCloud: false, sourceLabel: "demo")
        }

        await acquireSlot()
        defer { releaseSlot() }
        if Task.isCancelled { return ThumbnailResult(image: nil) }

        // 1. Try official PhotoKit local-only first (zero iCloud download!)
        let pkResult = await requestPhotoKitImage(assetId: assetId, targetSize: targetSize, allowNetwork: allowNetwork)
        if let img = pkResult.image {
            cache.setObject(img, forKey: key)
            return ThumbnailResult(image: img, isInCloud: false, sourceLabel: allowNetwork ? "icloud" : "photokit")
        }

        // 2. Try fast Unraid Preview Server HTTP cache only when reachable (zero Mac SSD usage, no offline stall)
        if mediaServerEnabled,
           let baseURL = mediaServerBaseURL,
           let rel = UnraidMediaServerClient.relativeNasPath(nasPath: nasFallbackPath, nasRootPath: nasRootPath),
           let jpegData = await UnraidMediaServerClient.fetchThumbnailData(
               baseURL: baseURL,
               relativePath: rel,
               maxSide: max(targetSize.width, targetSize.height) <= 640 ? 640 : 1280
           ),
           let serverImg = NSImage(data: jpegData) {
            cache.setObject(serverImg, forKey: key)
            return ThumbnailResult(image: serverImg, isInCloud: false, sourceLabel: "server")
        }

        // 3. Fallback to verified local Unraid icloudpd NAS copy (LAN SMB, zero iCloud download!)
        if let nasPath = nasFallbackPath, FileManager.default.fileExists(atPath: nasPath) {
            if let nasImg = loadLocalFileThumbnail(path: nasPath, maxPixel: Int(max(targetSize.width, targetSize.height))) {
                cache.setObject(nasImg, forKey: key)
                return ThumbnailResult(image: nasImg, isInCloud: false, sourceLabel: "nas")
            }
        }

        return ThumbnailResult(image: nil, isInCloud: pkResult.isInCloud, sourceLabel: "cloud")
    }

    /// Loads full-resolution image data for genuine 1:1 pixel inspection in Loupe Zoom.
    public func loadFullResolutionImage(
        assetId: String,
        seed: String,
        nasFallbackPath: String? = nil,
        demoMode: Bool,
        allowNetwork: Bool = false,
        frameOffset: Int = 0
    ) async -> ThumbnailResult {
        if demoMode {
            let size = CGSize(width: 2400, height: 1600)
            let cg = MockLibraryGenerator.generateSyntheticThumbnail(seed: seed, size: size, frameOffset: frameOffset)
            return ThumbnailResult(image: cg.map { NSImage(cgImage: $0, size: size) }, isInCloud: false, sourceLabel: "Demo")
        }

        let pk = await requestPhotoKitImage(
            assetId: assetId,
            targetSize: PHImageManagerMaximumSize,
            allowNetwork: allowNetwork
        )
        if let img = pk.image {
            return ThumbnailResult(image: img, isInCloud: false, sourceLabel: allowNetwork ? "iCloud Orig" : "Original")
        }

        if let nasPath = nasFallbackPath, FileManager.default.fileExists(atPath: nasPath),
           let full = NSImage(contentsOfFile: nasPath) {
            return ThumbnailResult(image: full, isInCloud: false, sourceLabel: "NAS Preview")
        }

        return ThumbnailResult(image: nil, isInCloud: pk.isInCloud, sourceLabel: "Cloud")
    }

    public func loadAVAsset(
        assetId: String,
        nasFallbackPath: String? = nil,
        demoMode: Bool,
        allowNetwork: Bool = false
    ) async -> AVAssetResult {
        if demoMode {
            return AVAssetResult(asset: nil, isInCloud: false, sourceLabel: "demo")
        }

        let pk = await requestPhotoKitAVAsset(assetId: assetId, allowNetwork: allowNetwork)
        if let av = pk.asset {
            return AVAssetResult(asset: av, isInCloud: false, sourceLabel: allowNetwork ? "icloud" : "photokit")
        }

        if let nasPath = nasFallbackPath, FileManager.default.fileExists(atPath: nasPath) {
            let url = URL(fileURLWithPath: nasPath)
            return AVAssetResult(asset: AVURLAsset(url: url), isInCloud: false, sourceLabel: "nas")
        }

        return AVAssetResult(asset: nil, isInCloud: pk.isInCloud, sourceLabel: "cloud")
    }

    private func requestPhotoKitImage(
        assetId: String,
        targetSize: CGSize,
        allowNetwork: Bool
    ) async -> (image: NSImage?, isInCloud: Bool) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else {
            return (nil, false)
        }
        return await withCheckedContinuation { cont in
            let opts = PHImageRequestOptions()
            opts.isNetworkAccessAllowed = allowNetwork
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isSynchronous = false
            var resumed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: opts
            ) { img, info in
                if resumed { return }
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded && img != nil { return }
                resumed = true
                let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                cont.resume(returning: (img, inCloud))
            }
        }
    }

    private func requestPhotoKitAVAsset(
        assetId: String,
        allowNetwork: Bool
    ) async -> AVAssetResult {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else {
            return AVAssetResult(asset: nil, isInCloud: false)
        }
        return await withCheckedContinuation { cont in
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = allowNetwork
            opts.deliveryMode = .automatic
            PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { avAsset, _, info in
                let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                cont.resume(returning: AVAssetResult(asset: avAsset, isInCloud: inCloud))
            }
        }
    }

    private func loadLocalFileThumbnail(path: String, maxPixel: Int) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        if ["mov", "mp4", "m4v"].contains(ext) {
            let avAsset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: avAsset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return nil
        }

        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
