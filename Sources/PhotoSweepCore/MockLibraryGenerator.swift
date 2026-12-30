import CoreGraphics
import Foundation

/// Generates strictly synthetic, realistic messy data and CoreGraphics preview imagery
/// for unit tests, `--demo` interactive mode, and `--snapshot-dir` visual audits.
/// ZERO real user photos or filenames are ever used.
public enum MockLibraryGenerator {
    public static func makeSnapshot(thresholds: ThresholdConfig = ThresholdConfig()) -> AuditSnapshot {
        let cal = Calendar(identifier: .gregorian)
        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ s: Int = 0) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s)) ?? Date()
        }

        let albKyoto = AlbumRef(id: "alb-kyoto", title: "Kyoto Autumn 2026")
        let albPortfolio = AlbumRef(id: "alb-port", title: "Portfolio Selects")
        let albFamily = AlbumRef(id: "alb-fam", title: "Weekend Prints")
        let albFilm = AlbumRef(id: "alb-film", title: "Film Scans 120mm")

        var items: [MediaItem] = [
            // --- RAW + JPEG (Stacked & Separate) ---
            MediaItem(
                id: "mock-raw-1",
                category: .rawPlusJpeg,
                primaryAssetId: "mock-raw-1",
                filename: "2026-11-18_SonyA7CR_Kyoto_Arashiyama_Bamboo_Grove_DSC08492.ARW",
                companionFilename: "2026-11-18_SonyA7CR_Kyoto_Arashiyama_Bamboo_Grove_DSC08492.JPG",
                uti: "com.sony.arw-raw-image",
                companionUti: "public.jpeg",
                creationDate: date(2026, 11, 18, 7, 42, 11),
                pixelWidth: 9504, pixelHeight: 6336,
                totalBytes: 69_200_000, primaryBytes: 62_400_000, companionBytes: 6_800_000,
                rawPairKind: .stacked,
                originalResourceChoice: "compressed",
                isFavorite: false,
                albums: [albKyoto],
                hasLocation: true,
                nasBackupPath: "/Volumes/Media/Photos/2026/11/18/DSC08492.ARW",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-raw-2",
                category: .rawPlusJpeg,
                primaryAssetId: "mock-raw-2",
                filename: "DSCF0482_GFX100II_Mountain_Pass_Long_Exposure.RAF",
                companionFilename: "DSCF0482_GFX100II_Mountain_Pass_Long_Exposure.JPG",
                uti: "com.fuji.raw-image",
                companionUti: "public.jpeg",
                creationDate: date(2026, 10, 4, 17, 15, 22),
                pixelWidth: 11648, pixelHeight: 8736,
                totalBytes: 121_700_000, primaryBytes: 104_200_000, companionBytes: 17_500_000,
                rawPairKind: .stacked,
                originalResourceChoice: "raw",
                isFavorite: true, hasUserAdjustments: true,
                albums: [albPortfolio, albKyoto, albFamily],
                caption: "Golden hour ridge mist",
                keywords: ["landscape", "medium-format"],
                hasLocation: true,
                nasBackupPath: "/Volumes/Media/Photos/2026/10/04/DSCF0482.RAF",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "pair:mock-raw-3",
                category: .rawPlusJpeg,
                primaryAssetId: "mock-raw-3",
                companionAssetId: "mock-jpg-3",
                filename: "HASS_A0001842.3FR",
                companionFilename: "HASS_A0001842.JPG",
                uti: "com.hasselblad.3fr-raw-image",
                companionUti: "public.jpeg",
                creationDate: date(2026, 9, 12, 16, 4, 9),
                pixelWidth: 11656, pixelHeight: 8742,
                totalBytes: 229_400_000, primaryBytes: 214_000_000, companionBytes: 15_400_000,
                rawPairKind: .separate,
                matchReason: "stem_and_time", matchConfidence: .high, timeDeltaSec: 0.4,
                metadataToSync: ["favorite", "location", "albums:2"],
                isFavorite: true,
                albums: [albPortfolio, albFamily],
                caption: "Studio portrait test",
                hasLocation: true,
                nasBackupPath: "/Volumes/Media/Photos/2026/09/12/HASS_A0001842.3FR",
                nasBackupVerified: true,
                companionNasBackupPath: "/Volumes/Media/Photos/2026/09/12/HASS_A0001842.JPG",
                nasSha256: "9b74c9897bac770ffc029102a200c5de11aa42d81f67e0e1d8c57c2c13ab9901"
            ),
            MediaItem(
                id: "pair:mock-raw-4",
                category: .rawPlusJpeg,
                primaryAssetId: "mock-raw-4",
                companionAssetId: "mock-jpg-4",
                filename: "DSC_1942.NEF",
                companionFilename: "DSC_1942.JPG",
                uti: "com.nikon.ne-raw-image",
                companionUti: "public.jpeg",
                creationDate: date(2025, 12, 22, 13, 18, 45),
                pixelWidth: 6048, pixelHeight: 4032,
                totalBytes: 38_100_000, primaryBytes: 31_400_000, companionBytes: 6_700_000,
                rawPairKind: .separate,
                matchReason: "timezone_shift", matchConfidence: .medium, timeDeltaSec: 25_201,
                metadataToSync: ["location"],
                albums: [albFamily],
                hasLocation: true,
                nasBackupVerified: false
            ),
            MediaItem(
                id: "pair:mock-raw-5",
                category: .rawPlusJpeg,
                primaryAssetId: "mock-raw-5",
                companionAssetId: "mock-jpg-5",
                filename: "DSC04112.ARW",
                companionFilename: "DSC04112-Enhanced.JPG",
                uti: "com.sony.arw-raw-image",
                companionUti: "public.jpeg",
                creationDate: date(2025, 8, 19, 19, 55, 3),
                pixelWidth: 7008, pixelHeight: 4672,
                totalBytes: 56_600_000, primaryBytes: 47_800_000, companionBytes: 8_800_000,
                rawPairKind: .separate,
                matchReason: "derived_export", matchConfidence: .medium, timeDeltaSec: 1.8,
                hasUserAdjustments: true,
                nasBackupPath: "/Volumes/Media/Photos/2025/08/19/DSC04112.ARW",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-raw-6",
                category: .rawPlusJpeg,
                primaryAssetId: "mock-raw-6",
                filename: "DSC07210.ARW",
                companionFilename: "DSC07210.JPG",
                uti: "com.sony.arw-raw-image",
                companionUti: "public.jpeg",
                creationDate: date(2024, 6, 3, 9, 11, 27),
                pixelWidth: 9504, pixelHeight: 6336,
                totalBytes: 71_900_000, primaryBytes: 63_100_000, companionBytes: 8_800_000,
                rawPairKind: .stacked,
                originalResourceChoice: "compressed",
                nasBackupPath: "/Volumes/Media/Photos/2024/06/03/DSC07210.ARW",
                nasBackupVerified: true
            ),

            // --- Huge Videos ---
            MediaItem(
                id: "mock-vid-1",
                category: .hugeVideos,
                primaryAssetId: "mock-vid-1",
                filename: "2026-11-19_Coastal_Cliff_Drone_4K60_ProRes422HQ_Master.MOV",
                uti: "com.apple.quicktime-movie",
                creationDate: date(2026, 11, 19, 17, 48, 0),
                pixelWidth: 3840, pixelHeight: 2160,
                totalBytes: 3_420_000_000, primaryBytes: 3_420_000_000,
                durationSec: 192, bitrateMbps: 142.5,
                isHighBitrate: true,
                albums: [albKyoto],
                hasLocation: true,
                nasBackupPath: "/Volumes/Media/Photos/2026/11/19/Coastal_Master.MOV",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-vid-2",
                category: .hugeVideos,
                primaryAssetId: "mock-vid-2",
                filename: "IMG_4819_Park_Run_SlowMotion_240fps.MOV",
                uti: "com.apple.quicktime-movie",
                creationDate: date(2026, 7, 14, 10, 12, 33),
                pixelWidth: 3840, pixelHeight: 2160,
                totalBytes: 1_880_000_000, primaryBytes: 1_880_000_000,
                durationSec: 164, bitrateMbps: 91.7,
                isFavorite: true, isSlomo: true, isHighBitrate: true,
                albums: [albFamily],
                nasBackupPath: "/Volumes/Media/Photos/2026/07/14/IMG_4819.MOV",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-vid-3",
                category: .hugeVideos,
                primaryAssetId: "mock-vid-3",
                filename: "ScreenRecording_macOS_Demo_Walkthrough_Final.MP4",
                uti: "public.mpeg-4",
                creationDate: date(2025, 11, 2, 22, 8, 5),
                pixelWidth: 3024, pixelHeight: 1964,
                totalBytes: 740_000_000, primaryBytes: 740_000_000,
                durationSec: 425, bitrateMbps: 13.9,
                isScreenRecording: true,
                nasBackupVerified: false
            ),
            MediaItem(
                id: "mock-vid-4",
                category: .hugeVideos,
                primaryAssetId: "mock-vid-4",
                filename: "C0148_Harbor_Sunset.MP4",
                uti: "public.mpeg-4",
                creationDate: date(2025, 5, 10, 19, 31, 14),
                pixelWidth: 3840, pixelHeight: 2160,
                totalBytes: 612_000_000, primaryBytes: 612_000_000,
                durationSec: 68.2, bitrateMbps: 71.8,
                duplicateGroupId: "dup-1",
                nasBackupPath: "/Volumes/Media/Photos/2025/05/10/C0148.MP4",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-vid-5",
                category: .hugeVideos,
                primaryAssetId: "mock-vid-5",
                filename: "C0148_Harbor_Sunset_copy.MP4",
                uti: "public.mpeg-4",
                creationDate: date(2025, 5, 10, 19, 31, 14),
                pixelWidth: 3840, pixelHeight: 2160,
                totalBytes: 612_000_000, primaryBytes: 612_000_000,
                durationSec: 68.2, bitrateMbps: 71.8,
                duplicateGroupId: "dup-1",
                nasBackupVerified: false
            ),
            MediaItem(
                id: "mock-vid-6",
                category: .hugeVideos,
                primaryAssetId: "mock-vid-6",
                filename: "IMG_3092_Evening_Street_Cinematic.MOV",
                uti: "com.apple.quicktime-movie",
                creationDate: date(2024, 9, 28, 20, 44, 0),
                pixelWidth: 1920, pixelHeight: 1080,
                totalBytes: 320_000_000, primaryBytes: 320_000_000,
                durationSec: 94.0, bitrateMbps: 27.2,
                hasUserAdjustments: true, isCinematic: true,
                nasBackupPath: "/Volumes/Media/Photos/2024/09/28/IMG_3092.MOV",
                nasBackupVerified: true
            ),

            // --- Large Downscalable Photos ---
            MediaItem(
                id: "mock-lp-0",
                category: .largePhotos,
                primaryAssetId: "mock-lp-0",
                filename: "2026-07-04_Hasselblad_DrumScan_Panorama_16bit.TIFF",
                uti: "public.tiff",
                creationDate: date(2026, 7, 4, 19, 10, 0),
                pixelWidth: 12000, pixelHeight: 8500,
                totalBytes: 612_000_000, primaryBytes: 612_000_000,
                albums: [albFilm],
                nasBackupPath: "/Volumes/Media/Photos/2026/07/04/DrumScan_0001.TIFF",
                nasBackupVerified: true,
                provenance: ImageProvenance(
                    bitDepth: 16,
                    colorModel: "RGB",
                    compression: "Uncompressed",
                    software: "Adobe Photoshop Lightroom Classic 16.0.1 (Macintosh)",
                    colorProfile: "Display P3",
                    source: "NAS"
                ),
                siblingVersions: [
                    SiblingAssetRef(
                        id: "mock-lp-0-sib-jpg",
                        filename: "2026-07-04_Hasselblad_DrumScan_Panorama_16bit.JPG",
                        uti: "public.jpeg",
                        bytes: 5_200_000,
                        pixelWidth: 6000,
                        pixelHeight: 4000,
                        creationDate: date(2026, 7, 4, 19, 10, 0),
                        hasUserAdjustments: true,
                        isFavorite: true,
                        nasBackupPath: "/Volumes/Media/Photos/2026/07/04/DrumScan_0001.JPG",
                        matchReason: "same_stem_time"
                    )
                ]
            ),
            MediaItem(
                id: "mock-lp-1",
                category: .largePhotos,
                primaryAssetId: "mock-lp-1",
                filename: "2026-06-23_Portra400_120mm_Flatbed_Master_Scan_0002.TIF",
                uti: "public.tiff",
                creationDate: date(2026, 6, 23, 14, 22, 0),
                pixelWidth: 9200, pixelHeight: 6100,
                totalBytes: 134_500_000, primaryBytes: 134_500_000,
                albums: [albFilm],
                nasBackupPath: "/Volumes/Media/Photos/2026/06/23/Scan_0002.TIF",
                nasBackupVerified: true,
                provenance: ImageProvenance(
                    bitDepth: 16,
                    colorModel: "RGB",
                    compression: "LZW",
                    software: "SilverFast Ai Studio 9",
                    colorProfile: "Adobe RGB (1998)",
                    source: "NAS"
                )
            ),
            MediaItem(
                id: "mock-lp-2",
                category: .largePhotos,
                primaryAssetId: "mock-lp-2",
                filename: "DSCF9812_GFX100_Alpine_Meadow_Uncompressed_JPEG.JPG",
                uti: "public.jpeg",
                creationDate: date(2026, 8, 9, 11, 5, 19),
                pixelWidth: 11648, pixelHeight: 8736,
                totalBytes: 68_400_000, primaryBytes: 68_400_000,
                albums: [albPortfolio],
                hasLocation: true,
                nasBackupPath: "/Volumes/Media/Photos/2026/08/09/DSCF9812.JPG",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-lp-3",
                category: .largePhotos,
                primaryAssetId: "mock-lp-3",
                filename: "DSC08804_A7CR_61MP_City_Skyline_Panorama.JPG",
                uti: "public.jpeg",
                creationDate: date(2025, 10, 14, 18, 41, 2),
                pixelWidth: 9504, pixelHeight: 6336,
                totalBytes: 41_800_000, primaryBytes: 41_800_000,
                isFavorite: true, hasLocation: true,
                nasBackupPath: "/Volumes/Media/Photos/2025/10/14/DSC08804.JPG",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-lp-4",
                category: .largePhotos,
                primaryAssetId: "mock-lp-4",
                filename: "Retina_Display_Dashboard_Capture_5K.PNG",
                uti: "public.png",
                creationDate: date(2026, 12, 1, 9, 30, 10),
                pixelWidth: 5120, pixelHeight: 2880,
                totalBytes: 28_400_000, primaryBytes: 28_400_000,
                isScreenshot: true,
                nasBackupVerified: false
            ),
            MediaItem(
                id: "mock-lp-5",
                category: .largePhotos,
                primaryAssetId: "mock-lp-5",
                filename: "IMG_9012_Beach_LivePhoto_48MP.HEIC",
                uti: "public.heic",
                creationDate: date(2026, 5, 17, 15, 19, 44),
                pixelWidth: 8064, pixelHeight: 6048,
                totalBytes: 15_200_000, primaryBytes: 15_200_000,
                isLivePhoto: true,
                nasBackupPath: "/Volumes/Media/Photos/2026/05/17/IMG_9012.HEIC",
                nasBackupVerified: true
            ),

            // --- Standalone RAWs ---
            MediaItem(
                id: "mock-sraw-1",
                category: .standaloneRaw,
                primaryAssetId: "mock-sraw-1",
                filename: "L1002941_Monochrom_Street.DNG",
                uti: "com.adobe.raw-image",
                creationDate: date(2026, 10, 18, 16, 40, 21),
                pixelWidth: 9528, pixelHeight: 6328,
                totalBytes: 72_100_000, primaryBytes: 72_100_000,
                albums: [albPortfolio],
                nasBackupPath: "/Volumes/Media/Photos/2026/10/18/L1002941.DNG",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-sraw-2",
                category: .standaloneRaw,
                primaryAssetId: "mock-sraw-2",
                filename: "IMG_0294_ProRAW_48MP.DNG",
                uti: "com.adobe.raw-image",
                creationDate: date(2026, 10, 4, 12, 11, 8),
                pixelWidth: 8064, pixelHeight: 6048,
                totalBytes: 22_800_000, primaryBytes: 22_800_000,
                nasBackupPath: "/Volumes/Media/Photos/2026/10/04/IMG_0294.DNG",
                nasBackupVerified: true
            ),
            MediaItem(
                id: "mock-sraw-3",
                category: .standaloneRaw,
                primaryAssetId: "mock-sraw-3",
                filename: "DSC_0722_Studio_Edit.NEF",
                uti: "com.nikon.ne-raw-image",
                creationDate: date(2025, 4, 29, 13, 55, 0),
                pixelWidth: 6048, pixelHeight: 4032,
                totalBytes: 54_600_000, primaryBytes: 54_600_000,
                isFavorite: true, hasUserAdjustments: true,
                albums: [albPortfolio, albFamily],
                nasBackupVerified: false
            )
        ]

        // --- Bursts (Native Apple Burst + Camera Rapid-Fire Sequences) ---
        let nativeBase = date(2026, 9, 5, 14, 10, 0)
        var nativeFrames: [BurstFrame] = []
        for i in 0..<10 {
            let fname = String(format: "IMG_61%02d.JPG", i)
            let bytes = Int64(4_200_000 + i * 190_000)
            nativeFrames.append(BurstFrame(
                id: "mock-nb-f\(i)",
                filename: fname,
                uti: "public.jpeg",
                creationDate: nativeBase.addingTimeInterval(Double(i) * 0.12),
                bytes: bytes,
                pixelWidth: 4032, pixelHeight: 3024,
                isAutoPick: i == 4,
                isUserPick: i == 7,
                isSuggestedKeep: i == 4 || i == 7,
                isFavorite: i == 7,
                nasBackupPath: "/Volumes/Media/Photos/2026/09/05/\(fname)",
                sharpnessScore: i == 4 ? 912.4 : Double(210 + i * 35),
                qualityScore: i == 4 ? 94.2 : (i == 7 ? 89.5 : Double(52 + i * 3)),
                facesCount: 1
            ))
        }
        if let nb = BurstEngine.buildNativeBurstItem(burstIdentifier: "MOCK-BURST-1", frames: nativeFrames, albums: [albFamily]) {
            items.append(nb)
        }

        let rapidBase = date(2026, 11, 20, 11, 22, 15)
        var rapidShots: [BurstShotInput] = []
        for i in 0..<12 {
            let rawName = String(format: "DSC092%02d.ARW", i)
            let jpgName = String(format: "DSC092%02d.JPG", i)
            let bytes = Int64(64_500_000 + (i % 3) * 1_100_000)
            rapidShots.append(BurstShotInput(
                primaryAssetId: "mock-rf-raw-\(i)",
                companionAssetId: "mock-rf-jpg-\(i)",
                filename: rawName,
                companionFilename: jpgName,
                uti: "com.sony.arw-raw-image",
                creationDate: rapidBase.addingTimeInterval(Double(i) * 0.25),
                totalBytes: bytes,
                pixelWidth: 9504, pixelHeight: 6336,
                isFavorite: i == 5,
                albums: [albKyoto],
                nasBackupPath: "/Volumes/Media/Photos/2026/11/20/\(rawName)"
            ))
        }
        items.append(contentsOf: BurstEngine.detectRapidFireSequences(shots: rapidShots, maxGapSec: 2.0, minFrames: 4))

        let prorawBase = date(2026, 8, 22, 18, 5, 0)
        var prorawShots: [BurstShotInput] = []
        for i in 0..<8 {
            let dngName = String(format: "IMG_74%02d.DNG", i)
            let bytes = Int64(21_400_000 + i * 350_000)
            prorawShots.append(BurstShotInput(
                primaryAssetId: "mock-pr-raw-\(i)",
                filename: dngName,
                uti: "com.adobe.raw-image",
                creationDate: prorawBase.addingTimeInterval(Double(i) * 0.8),
                totalBytes: bytes,
                pixelWidth: 8064, pixelHeight: 6048,
                nasBackupPath: "/Volumes/Media/Photos/2026/08/22/\(dngName)"
            ))
        }
        items.append(contentsOf: BurstEngine.detectRapidFireSequences(shots: prorawShots, maxGapSec: 2.0, minFrames: 4))

        let stats = AuditSnapshot.computeStats(
            items: items,
            totalImages: 151_168,
            totalVideos: 4_608,
            nasAvailable: true
        )
        return AuditSnapshot(scannedAt: date(2026, 12, 30, 6, 40, 0), thresholds: thresholds, items: items, stats: stats)
    }

    public static func makeSampleReceipts() -> [ActionReceipt] {
        let now = Date()
        return [
            ActionReceipt(
                id: "rcpt-001",
                createdAt: now.addingTimeInterval(-3600 * 18),
                dryRun: true,
                canary: false,
                outcomes: [
                    ActionItemOutcome(id: "mock-raw-1", filename: "DSC08492.ARW", action: .stripRaw, status: .simulated, detail: "Would extract verified JPEG, preserve albums & move RAW+JPEG original to Recently Deleted.", bytesReclaimed: 62_400_000),
                    ActionItemOutcome(id: "mock-vid-1", filename: "Coastal_Master.MOV", action: .archiveAndDelete, status: .simulated, detail: "Would export to /Volumes/AllRaws/Archive/2026/ and verify SHA-256.", bytesReclaimed: 3_420_000_000),
                    ActionItemOutcome(id: "mock-raw-2", filename: "DSCF0482.RAF", action: .stripRaw, status: .skipped, detail: "Skipped edited item (enable 'Include edited items' to override).")
                ]
            ),
            ActionReceipt(
                id: "rcpt-002",
                createdAt: now.addingTimeInterval(-3600 * 2),
                dryRun: false,
                canary: true,
                outcomes: [
                    ActionItemOutcome(id: "mock-lp-2", filename: "DSCF9812.JPG", action: .downscale, status: .applied, detail: "Downscaled 11648×8736 → 4096×3072 HEIC (EXIF/GPS/albums preserved). Original moved to Recently Deleted.", bytesReclaimed: 61_800_000)
                ]
            )
        ]
    }

    /// Generates clean geometric studio preview artwork via CoreGraphics (zero real photos).
    public static func generateSyntheticThumbnail(
        seed: String,
        accentHex: UInt32? = nil,
        badgeText: String? = nil,
        size: CGSize = CGSize(width: 480, height: 320),
        frameOffset: Int = 0
    ) -> CGImage? {
        let w = max(64, Int(size.width))
        let h = max(64, Int(size.height))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Deterministic hash from seed
        var hash: UInt64 = 5381
        for b in seed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(b)
        }
        let hueA = CGFloat((hash % 360)) / 360.0
        let hueB = CGFloat(((hash / 7 + 42) % 360)) / 360.0

        func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: colorSpace, components: [r, g, b, a])!
        }

        func hsbToRGB(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            let i = Int(h * 6)
            let f = h * 6 - CGFloat(i)
            let p = v * (1 - s)
            let q = v * (1 - f * s)
            let t = v * (1 - (1 - f) * s)
            switch i % 6 {
            case 0: return (v, t, p)
            case 1: return (q, v, p)
            case 2: return (p, v, t)
            case 3: return (p, q, v)
            case 4: return (t, p, v)
            default: return (v, p, q)
            }
        }

        let c1 = hsbToRGB(hueA, 0.42, 0.34)
        let c2 = hsbToRGB(hueB, 0.50, 0.16)
        let gradColors = [rgba(c1.0, c1.1, c1.2), rgba(c2.0, c2.1, c2.2)] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: CGFloat(h)),
                end: CGPoint(x: CGFloat(w), y: 0),
                options: []
            )
        }

        // Studio horizon / mountains silhouette
        let shift = CGFloat(frameOffset) * 10.0
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: CGFloat(h) * 0.40))
        path.addLine(to: CGPoint(x: CGFloat(w) * 0.28 + shift, y: CGFloat(h) * 0.58))
        path.addLine(to: CGPoint(x: CGFloat(w) * 0.55 + shift * 0.5, y: CGFloat(h) * 0.36))
        path.addLine(to: CGPoint(x: CGFloat(w) * 0.80 - shift * 0.4, y: CGFloat(h) * 0.64))
        path.addLine(to: CGPoint(x: CGFloat(w), y: CGFloat(h) * 0.44))
        path.addLine(to: CGPoint(x: CGFloat(w), y: 0))
        path.closeSubpath()
        ctx.setFillColor(rgba(0.06, 0.08, 0.11, 0.55))
        ctx.addPath(path)
        ctx.fillPath()

        // Sun / focal disc
        let sunX = CGFloat(w) * (0.25 + CGFloat(hash % 50) / 100.0) + shift * 0.6
        let sunY = CGFloat(h) * (0.62 + CGFloat((hash / 11) % 20) / 100.0)
        let sunR = min(CGFloat(w), CGFloat(h)) * 0.13
        let sunColor: CGColor
        if let hex = accentHex {
            sunColor = rgba(
                CGFloat((hex >> 16) & 0xFF) / 255.0,
                CGFloat((hex >> 8) & 0xFF) / 255.0,
                CGFloat(hex & 0xFF) / 255.0,
                0.75
            )
        } else {
            sunColor = rgba(0.95, 0.84, 0.65, 0.45)
        }
        ctx.setFillColor(sunColor)
        ctx.fillEllipse(in: CGRect(x: sunX - sunR, y: sunY - sunR, width: sunR * 2, height: sunR * 2))

        // Subtle rule-of-thirds grid lines
        ctx.setStrokeColor(rgba(1, 1, 1, 0.06))
        ctx.setLineWidth(1)
        ctx.strokeLineSegments(between: [
            CGPoint(x: CGFloat(w) / 3, y: 0), CGPoint(x: CGFloat(w) / 3, y: CGFloat(h)),
            CGPoint(x: CGFloat(w) * 2 / 3, y: 0), CGPoint(x: CGFloat(w) * 2 / 3, y: CGFloat(h)),
            CGPoint(x: 0, y: CGFloat(h) / 3), CGPoint(x: CGFloat(w), y: CGFloat(h) / 3),
            CGPoint(x: 0, y: CGFloat(h) * 2 / 3), CGPoint(x: CGFloat(w), y: CGFloat(h) * 2 / 3)
        ])

        _ = badgeText
        return ctx.makeImage()
    }
}
