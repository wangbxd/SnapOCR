import Combine
import CoreML
import CoreText
import CryptoKit
import Foundation
import UIKit

/// V0.8.5: On-demand offline neural engine (LaMa-Dilated CoreML) & subset font pack manager.
/// Zero main-bundle bloat: models and font packs are downloaded on demand with SHA-256 verification.
struct OfflineFontPackSpec: Identifiable, Equatable {
    let id: String
    let displayName: String
    let filename: String
    let downloadURL: URL?
    let expectedSHA256: String
    let approxSizeMB: Double
}

struct OfflineModelManifestItem: Codable, Equatable {
    let filename: String
    let url: String
    let sha256: String
    let sizeMB: Double

    enum CodingKeys: String, CodingKey {
        case filename, url, sha256
        case sizeMB = "size_mb"
    }
}

struct OfflineFontManifestItem: Codable, Equatable {
    let id: String
    let displayName: String
    let filename: String
    let url: String
    let sha256: String
    let sizeMB: Double

    enum CodingKeys: String, CodingKey {
        case id, filename, url, sha256
        case displayName = "display_name"
        case sizeMB = "size_mb"
    }
}

struct OfflineAssetManifest: Codable, Equatable {
    let version: String
    let iosLama: OfflineModelManifestItem?
    let androidLama: OfflineModelManifestItem?
    let fonts: [OfflineFontManifestItem]?

    enum CodingKeys: String, CodingKey {
        case version, fonts
        case iosLama = "ios_lama"
        case androidLama = "android_lama"
    }
}

@MainActor
final class OfflineNeuralEngine: ObservableObject {
    static let shared = OfflineNeuralEngine()

    static let manifestURL = URL(string: "https://github.com/wangbxd/SnapOCR/releases/download/offline-assets-v1/offline-assets-manifest.json")!
    static let lamaModelFilename = "LaMa-Dilated-512-FP16.mlmodelc"
    private static let enabledKey = "snapocr.offlineLama.enabled"

    private static let stateLock = NSLock()
    private nonisolated(unsafe) static var cachedEnabled: Bool = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    private nonisolated(unsafe) static var cachedModelURL: URL? = nil

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            Self.syncState(enabled: isEnabled, modelURL: installedModelURL)
        }
    }
    @Published private(set) var isModelInstalled: Bool = false
    @Published private(set) var isCheckingManifest: Bool = false
    @Published private(set) var isDownloading: Bool = false
    @Published private(set) var downloadProgress: Double = 0
    @Published private(set) var statusMessage: String? = nil
    @Published private(set) var installedFontIDs: Set<String> = []
    @Published private(set) var manifest: OfflineAssetManifest? = nil
    @Published private(set) var cacheSizeMB: Double = 0

    private var activeDownloadTask: Task<Void, Never>?

    let availableFontPacks: [OfflineFontPackSpec] = [
        OfflineFontPackSpec(id: "heiti_sub", displayName: "高频印刷黑体（3500字子集）", filename: "SnapOCR-Heiti-Subset.otf", downloadURL: nil, expectedSHA256: "", approxSizeMB: 1.6),
        OfflineFontPackSpec(id: "songti_sub", displayName: "高频印刷宋体（3500字子集）", filename: "SnapOCR-Songti-Subset.otf", downloadURL: nil, expectedSHA256: "", approxSizeMB: 1.9),
        OfflineFontPackSpec(id: "yuanti_sub", displayName: "包装圆体（3500字子集）", filename: "SnapOCR-Yuanti-Subset.otf", downloadURL: nil, expectedSHA256: "", approxSizeMB: 1.8),
        OfflineFontPackSpec(id: "receipt_mono", displayName: "票据等宽体（数字/符号）", filename: "SnapOCR-ReceiptMono-Subset.ttf", downloadURL: nil, expectedSHA256: "", approxSizeMB: 0.9)
    ]

    private init() {
        let initialEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        self.isEnabled = initialEnabled
        refreshInstalledState()
    }

    private nonisolated static func syncState(enabled: Bool, modelURL: URL?) {
        stateLock.lock()
        cachedEnabled = enabled
        cachedModelURL = modelURL
        stateLock.unlock()
    }

    private static var modelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SnapOCR/OfflineModels", isDirectory: true)
    }

    private static var fontsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SnapOCR/OfflineFonts", isDirectory: true)
    }

    var installedModelURL: URL? {
        let candidate = Self.modelsDirectory.appendingPathComponent(Self.lamaModelFilename)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    func refreshInstalledState() {
        let url = installedModelURL
        isModelInstalled = (url != nil)
        Self.syncState(enabled: isEnabled, modelURL: url)

        var foundFonts = Set<String>()
        for spec in availableFontPacks {
            let fileURL = Self.fontsDirectory.appendingPathComponent(spec.filename)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                foundFonts.insert(spec.id)
                CTFontManagerRegisterFontsForURL(fileURL as CFURL, .process, nil)
            }
        }
        installedFontIDs = foundFonts
        cacheSizeMB = Self.directorySizeMB(Self.modelsDirectory) + Self.directorySizeMB(Self.fontsDirectory)
    }

    private static func directorySizeMB(_ dir: URL) -> Double {
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return Double(total) / (1024.0 * 1024.0)
    }

    func fetchManifest() async {
        guard !isCheckingManifest else { return }
        isCheckingManifest = true
        defer { isCheckingManifest = false }
        do {
            var req = URLRequest(url: Self.manifestURL, timeoutInterval: 15)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                statusMessage = "远端模型清单尚未发布，当前自动使用极速 PatchMatch 引擎"
                return
            }
            let decoded = try JSONDecoder().decode(OfflineAssetManifest.self, from: data)
            manifest = decoded
            statusMessage = "已同步离线资源清单 v\(decoded.version)"
        } catch {
            statusMessage = "暂未获取到离线资源清单（可继续使用内置 PatchMatch）"
        }
    }

    func startDownloadLamaModel() {
        guard !isDownloading else { return }
        activeDownloadTask = Task {
            if manifest == nil {
                await fetchManifest()
            }
            guard let item = manifest?.iosLama,
                  let remoteURL = URL(string: item.url) else {
                statusMessage = "未找到可用的 iOS LaMa 模型下载地址，请先在 GitHub Actions 发布 offline-assets-v1"
                return
            }
            let rawDest = Self.modelsDirectory.appendingPathComponent(item.filename)
            do {
                try await downloadVerifiedAsset(from: remoteURL, to: rawDest, expectedSHA256: item.sha256)
                // Compile .mlmodel natively on-device into .mlmodelc for Apple Neural Engine
                if item.filename.hasSuffix(".mlmodel") {
                    statusMessage = "正在为 Apple 神经网络引擎编译模型…"
                    let compiledTemp = try await Task.detached(priority: .userInitiated) {
                        try MLModel.compileModel(at: rawDest)
                    }.value
                    let finalURL = Self.modelsDirectory.appendingPathComponent(Self.lamaModelFilename)
                    if FileManager.default.fileExists(atPath: finalURL.path) {
                        try? FileManager.default.removeItem(at: finalURL)
                    }
                    try FileManager.default.moveItem(at: compiledTemp, to: finalURL)
                    try? FileManager.default.removeItem(at: rawDest)
                    statusMessage = "LaMa 离线消除引擎已就绪（ANE 加速）"
                    refreshInstalledState()
                }
            } catch is CancellationError {
                statusMessage = "已取消下载"
            } catch {
                statusMessage = "下载失败：\(error.localizedDescription)"
            }
        }
    }

    func startDownloadFontPack(_ spec: OfflineFontPackSpec) {
        guard !isDownloading else { return }
        activeDownloadTask = Task {
            if manifest == nil {
                await fetchManifest()
            }
            guard let item = manifest?.fonts?.first(where: { $0.id == spec.id }),
                  let remoteURL = URL(string: item.url) else {
                statusMessage = "字体包「\(spec.displayName)」尚未托管，当前使用系统字体"
                return
            }
            let dest = Self.fontsDirectory.appendingPathComponent(spec.filename)
            do {
                try await downloadVerifiedAsset(from: remoteURL, to: dest, expectedSHA256: item.sha256)
                statusMessage = "字体包「\(spec.displayName)」已安装"
            } catch is CancellationError {
                statusMessage = "已取消下载"
            } catch {
                statusMessage = "字体下载失败：\(error.localizedDescription)"
            }
        }
    }

    func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        isDownloading = false
        downloadProgress = 0
        statusMessage = "已取消下载"
    }

    /// Download a model or font file on demand with streaming progress & mandatory SHA-256 verification.
    func downloadVerifiedAsset(from remoteURL: URL, to destinationURL: URL, expectedSHA256: String) async throws {
        guard remoteURL.scheme?.lowercased() == "https" else {
            throw NSError(domain: "OfflineNeuralEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "仅支持 HTTPS 安全下载"])
        }
        let cleanExpected = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanExpected.count == 64 else {
            throw NSError(domain: "OfflineNeuralEngine", code: 2, userInfo: [NSLocalizedDescriptionKey: "缺少有效的 SHA-256 校验指纹"])
        }

        isDownloading = true
        downloadProgress = 0
        statusMessage = "正在下载离线资源…"
        defer { isDownloading = false }

        let (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(domain: "OfflineNeuralEngine", code: 3, userInfo: [NSLocalizedDescriptionKey: "资源下载失败"])
        }

        let actualSHA = try Self.sha256Hex(of: tempURL)
        guard actualSHA == cleanExpected else {
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(domain: "OfflineNeuralEngine", code: 4, userInfo: [NSLocalizedDescriptionKey: "SHA-256 校验未通过，已自动删除损坏文件"])
        }

        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        downloadProgress = 1.0
        statusMessage = "下载并校验完成"
        refreshInstalledState()
    }

    func clearCache() {
        try? FileManager.default.removeItem(at: Self.modelsDirectory)
        try? FileManager.default.removeItem(at: Self.fontsDirectory)
        statusMessage = "已清理离线引擎与字体包缓存"
        refreshInstalledState()
    }

    nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 65536)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Policy-Driven Routing (PatchMatch vs LaMa)

    nonisolated static func shouldUseNeuralInpaint(
        maskAreaRatio: Double,
        borderStdDev: Double,
        params: LocalRenderParams
    ) -> Bool {
        stateLock.lock()
        let enabled = cachedEnabled
        let hasModel = (cachedModelURL != nil)
        stateLock.unlock()

        guard enabled, hasModel else { return false }
        let clamped = params.clamped()
        return maskAreaRatio >= clamped.neuralMinMaskAreaRatio || borderStdDev >= clamped.neuralMinBorderStddev
    }

    /// Run CoreML LaMa-Dilated 512x512 ROI inference if installed & eligible.
    /// Returns nil when unavailable or on any inference error so PhotoEditAgent seamlessly falls back to PatchMatch.
    nonisolated static func inpaintROI(
        image: CGImage,
        fullMask: [Bool],
        maskBounds: (minX: Int, minY: Int, maxX: Int, maxY: Int),
        maskPixelCount: Int,
        borderStdDev: Double,
        params: LocalRenderParams
    ) throws -> UIImage? {
        let w = image.width
        let h = image.height
        let areaRatio = Double(maskPixelCount) / Double(max(1, w * h))
        guard shouldUseNeuralInpaint(maskAreaRatio: areaRatio, borderStdDev: borderStdDev, params: params) else {
            return nil
        }

        stateLock.lock()
        let modelURL = cachedModelURL
        stateLock.unlock()
        guard let modelURL else { return nil }

        try Task.checkCancellation()
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let model = try? MLModel(contentsOf: modelURL, configuration: config) else {
            return nil
        }

        // Crop padded square ROI centered on maskBounds and scale to 512x512 for LaMa-Dilated
        let bw = maskBounds.maxX - maskBounds.minX + 1
        let bh = maskBounds.maxY - maskBounds.minY + 1
        let side = min(max(w, h), max(512, Int(Double(max(bw, bh)) * 2.2)))
        let cx = (maskBounds.minX + maskBounds.maxX) / 2
        let cy = (maskBounds.minY + maskBounds.maxY) / 2
        let roiX = max(0, min(w - 1, cx - side / 2))
        let roiY = max(0, min(h - 1, cy - side / 2))
        let roiW = min(w - roiX, side)
        let roiH = min(h - roiY, side)
        guard roiW > 8, roiH > 8,
              let croppedCG = image.cropping(to: CGRect(x: roiX, y: roiY, width: roiW, height: roiH)) else {
            return nil
        }

        let netSide = 512
        guard let imageBuf = makeRGBPixelBuffer(from: croppedCG, side: netSide),
              let maskBuf = makeMaskPixelBuffer(fullMask: fullMask, imgW: w, roiX: roiX, roiY: roiY, roiW: roiW, roiH: roiH, side: netSide) else {
            return nil
        }

        let inputFeatures = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: imageBuf),
            "mask": MLFeatureValue(pixelBuffer: maskBuf)
        ])
        let output = try model.prediction(from: inputFeatures)
        guard let outBuf = output.featureValue(for: "output")?.imageBufferValue ??
                output.featureNames.compactMap({ output.featureValue(for: $0)?.imageBufferValue }).first else {
            return nil
        }

        let ciOut = CIImage(cvPixelBuffer: outBuf)
        let ciCtx = CIContext(options: nil)
        guard let outCG = ciCtx.createCGImage(ciOut, from: CGRect(x: 0, y: 0, width: netSide, height: netSide)) else {
            return nil
        }

        // Composite ONLY inside mask pixels so pixels outside mask stay 100% lossless at native resolution
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        guard let roiCtx = CGContext(
            data: nil, width: roiW, height: roiH, bitsPerComponent: 8, bytesPerRow: roiW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        roiCtx.interpolationQuality = .high
        roiCtx.draw(outCG, in: CGRect(x: 0, y: 0, width: roiW, height: roiH))

        guard let dstPtr = ctx.data?.assumingMemoryBound(to: UInt8.self),
              let srcPtr = roiCtx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for gy in maskBounds.minY...maskBounds.maxY {
            let ly = gy - roiY
            guard ly >= 0 && ly < roiH else { continue }
            for gx in maskBounds.minX...maskBounds.maxX {
                let lx = gx - roiX
                guard lx >= 0 && lx < roiW, fullMask[gy * w + gx] else { continue }
                let dOff = (gy * w + gx) * 4
                let sOff = (ly * roiW + lx) * 4
                dstPtr[dOff] = srcPtr[sOff]
                dstPtr[dOff + 1] = srcPtr[sOff + 1]
                dstPtr[dOff + 2] = srcPtr[sOff + 2]
            }
        }
        guard let finalCG = ctx.makeImage() else { return nil }
        return UIImage(cgImage: finalCG)
    }

    private nonisolated static func makeRGBPixelBuffer(from cgImage: CGImage, side: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let buffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(
                data: base, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return buffer
    }

    private nonisolated static func makeMaskPixelBuffer(
        fullMask: [Bool], imgW: Int, roiX: Int, roiY: Int, roiW: Int, roiH: Int, side: Int
    ) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_OneComponent8, nil, &pb) == kCVReturnSuccess,
              let buffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<side {
            let gy = roiY + min(roiH - 1, Int(Double(y) * Double(roiH) / Double(side)))
            let rowOff = y * stride
            for x in 0..<side {
                let gx = roiX + min(roiW - 1, Int(Double(x) * Double(roiW) / Double(side)))
                base[rowOff + x] = fullMask[gy * imgW + gx] ? 255 : 0
            }
        }
        return buffer
    }
}
