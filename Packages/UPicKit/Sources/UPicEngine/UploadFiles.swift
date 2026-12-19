import UPicLocalization
import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import UPicDomain
import Darwin

/// File copying and hashing use bounded buffers. Image processing is explicit and uses ImageIO.
/// Cancellation is checked between chunks and ImageIO calls; a synchronous system call must return first.
/// Scripts never receive filesystem paths.
public enum UploadFiles {
    public struct StagedUploadFile: Equatable, Sendable {
        public let url: URL
        public let originalByteCount: Int64
        public let stagedByteCount: Int64
        public let md5: String
        public let sha256: String
        public init(url: URL, originalByteCount: Int64, stagedByteCount: Int64, md5: String, sha256: String = "") {
            self.url = url
            self.originalByteCount = originalByteCount
            self.stagedByteCount = stagedByteCount
            self.md5 = md5
            self.sha256 = sha256
        }
    }

    struct ResolvedImageTarget: Equatable {
        let utTypeIdentifier: String
        let fileExtension: String
        let supportsLossyQuality: Bool
        let converting: Bool
        let flattenAlphaToWhite: Bool
    }

    public static func describe(_ url: URL, name: String) throws -> UploadFileInfo {
        let measured = try measureAndHash(url)
        return UploadFileInfo(name: name, size: measured.byteCount,
            mimeType: mimeType(forExtension: (name as NSString).pathExtension),
            sha256: measured.sha256,
            md5: measured.md5)
    }

    public static func md5(of url: URL) throws -> String {
        try measureAndHash(url).md5
    }

    private static func measureAndHash(_ url: URL) throws -> (byteCount: Int64, sha256: String, md5: String) {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        var md5 = Insecure.MD5()
        var size: Int64 = 0
        while true {
            let finished: Bool = try autoreleasepool {
                try Task.checkCancellation()
                guard let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty else { return true }
                try Task.checkCancellation()
                sha.update(data: block)
                md5.update(data: block)
                size += Int64(block.count)
                return false
            }
            if finished { break }
        }
        try Task.checkCancellation()
        let sha256Digest = sha.finalize().map { String(format: "%02x", $0) }.joined()
        let md5Digest = md5.finalize().map { String(format: "%02x", $0) }.joined()
        return (size, sha256Digest, md5Digest)
    }

    public static func stage(_ source: URL, directory: URL, id: UUID, options: ImageOptions) throws -> URL {
        try stageWithMetadata(source, directory: directory, id: id, options: options).url
    }

    public static func stageWithMetadata(_ source: URL, directory: URL, id: UUID, options: ImageOptions) throws -> StagedUploadFile {
        try stageWithMetadata(source, directory: directory, id: id, options: options,
                              supportedDestinations: supportedDestinationTypes())
    }

    static func stageWithMetadata(_ source: URL, directory: URL, id: UUID, options: ImageOptions,
                                  supportedDestinations: Set<String>) throws -> StagedUploadFile {
        try Task.checkCancellation()
        guard source.isFileURL, directory.isFileURL,
              !directory.pathComponents.contains(".."), !directory.pathComponents.contains(".") else {
            throw UPicError.message(L10n.tr("待上传文件或暂存目录的路径无效。"))
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        // O_NOFOLLOW plus fstat avoids following a source swapped for a link after a metadata check.
        let descriptor = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else {
            throw UPicError.message(L10n.tr("请选择文件，暂不支持上传文件夹或符号链接。"))
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let directoryDescriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directoryDescriptor) }
        let suffix = source.pathExtension
        guard suffix.rangeOfCharacter(from: .controlCharacters) == nil,
              !suffix.contains("/"), !suffix.contains("\\") else { throw UPicError.message(L10n.tr("文件扩展名无效。")) }
        let filename = id.uuidString + (suffix.isEmpty ? "" : "." + suffix)
        let destination = directory.appendingPathComponent(filename)
        if isOwnedTemporaryFile(source) {
            try Task.checkCancellation()
            let cloned = filename.withCString { cName in
                fclonefileat(descriptor, directoryDescriptor, cName, 0)
            }
            if cloned == 0 {
                do {
                    let clonedFD = openat(directoryDescriptor, filename, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                    if clonedFD >= 0 {
                        defer { close(clonedFD) }
                        _ = fchmod(clonedFD, 0o600)
                    }
                    try Task.checkCancellation()
                    let output = try transform(destination, options: options, supportedDestinations: supportedDestinations)
                    do {
                        let measured = try measureAndHash(output)
                        let originalBytes = (output == destination) ? measured.byteCount : Int64(attributes.st_size)
                        return StagedUploadFile(url: output, originalByteCount: originalBytes,
                                                stagedByteCount: measured.byteCount, md5: measured.md5,
                                                sha256: measured.sha256)
                    } catch {
                        try? FileManager.default.removeItem(at: output)
                        throw error
                    }
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    throw error
                }
            } else if errno == EEXIST {
                throw POSIXError(.EEXIST)
            }
        }
        let outputDescriptor = openat(directoryDescriptor, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let writer = FileHandle(fileDescriptor: outputDescriptor, closeOnDealloc: true)
        defer { try? writer.close() }
        var originalByteCount: Int64 = 0
        var originalSHA256 = SHA256()
        var originalMD5 = Insecure.MD5()
        do {
            while true {
                let finished: Bool = try autoreleasepool {
                    try Task.checkCancellation()
                    guard let block = try reader.read(upToCount: 1024 * 1024), !block.isEmpty else { return true }
                    try Task.checkCancellation()
                    try writer.write(contentsOf: block)
                    originalByteCount += Int64(block.count)
                    originalSHA256.update(data: block)
                    originalMD5.update(data: block)
                    return false
                }
                if finished { break }
            }
            try Task.checkCancellation()
            try writer.close()
            try Task.checkCancellation()
            let output = try transform(destination, options: options, supportedDestinations: supportedDestinations)
            if output == destination {
                let md5Digest = originalMD5.finalize().map { String(format: "%02x", $0) }.joined()
                let sha256Digest = originalSHA256.finalize().map { String(format: "%02x", $0) }.joined()
                return StagedUploadFile(url: output, originalByteCount: originalByteCount,
                                        stagedByteCount: originalByteCount, md5: md5Digest, sha256: sha256Digest)
            }
            do {
                let measured = try measureAndHash(output)
                return StagedUploadFile(url: output, originalByteCount: originalByteCount,
                                        stagedByteCount: measured.byteCount, md5: measured.md5, sha256: measured.sha256)
            } catch {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
        }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
    }

    private static func isOwnedTemporaryFile(_ source: URL) -> Bool {
        guard source.isFileURL,
              !source.pathComponents.contains(".."),
              !source.pathComponents.contains(".") else { return false }
        let tempDir = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let parent = source.deletingLastPathComponent()
        let parentName = parent.lastPathComponent
        if parentName.hasPrefix("uPicImport-"),
           UUID(uuidString: String(parentName.dropFirst("uPicImport-".count))) != nil,
           parent.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath() == tempDir {
            return isOrdinaryDirectory(parent)
        }
        let grandParent = parent.deletingLastPathComponent()
        let grandParentName = grandParent.lastPathComponent
        if UUID(uuidString: parentName) != nil,
           grandParentName.hasPrefix("uPicShare-"),
           UUID(uuidString: String(grandParentName.dropFirst("uPicShare-".count))) != nil,
           grandParent.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath() == tempDir {
            return isOrdinaryDirectory(grandParent) && isOrdinaryDirectory(parent)
        }
        return false
    }

    private static func isOrdinaryDirectory(_ url: URL) -> Bool {
        var attributes = stat()
        return lstat(url.path, &attributes) == 0 && attributes.st_mode & S_IFMT == S_IFDIR
    }

    static func supportedDestinationTypes() -> Set<String> {
        Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    }

    static func resolveOutputTarget(options: ImageOptions, sourceType: String, sourceExtension: String,
                                    isHEIC: Bool, hasAlpha: () throws -> Bool,
                                    resizing: Bool, supportedDestinations: Set<String>) throws -> ResolvedImageTarget {
        let sourceUTType = UTType(sourceType)
        let avifIdentifier = "public.avif"
        switch options.outputFormat {
        case .original:
            if options.convertHEICToJPEG && isHEIC {
                return ResolvedImageTarget(utTypeIdentifier: UTType.jpeg.identifier, fileExtension: "jpg",
                                           supportsLossyQuality: true, converting: true, flattenAlphaToWhite: false)
            }
            let ext = sourceExtension.isEmpty ? (sourceUTType?.preferredFilenameExtension ?? "image") : sourceExtension
            return ResolvedImageTarget(utTypeIdentifier: sourceType, fileExtension: ext,
                                       supportsLossyQuality: sourceType == UTType.jpeg.identifier,
                                       converting: false, flattenAlphaToWhite: false)
        case .jpeg:
            let already = sourceType == UTType.jpeg.identifier || sourceUTType?.conforms(to: .jpeg) == true
            let ext = already && !sourceExtension.isEmpty ? sourceExtension : "jpg"
            let flatten = already ? false : try hasAlpha()
            return ResolvedImageTarget(utTypeIdentifier: UTType.jpeg.identifier, fileExtension: ext,
                                       supportsLossyQuality: true, converting: !already, flattenAlphaToWhite: flatten)
        case .png:
            let already = sourceType == UTType.png.identifier || sourceUTType?.conforms(to: .png) == true
            let ext = already && !sourceExtension.isEmpty ? sourceExtension : "png"
            return ResolvedImageTarget(utTypeIdentifier: UTType.png.identifier, fileExtension: ext,
                                       supportsLossyQuality: false, converting: !already, flattenAlphaToWhite: false)
        case .webp:
            let already = sourceType == UTType.webP.identifier || sourceUTType?.conforms(to: .webP) == true
            if supportedDestinations.contains(UTType.webP.identifier) {
                let ext = already && !sourceExtension.isEmpty ? sourceExtension : "webp"
                return ResolvedImageTarget(utTypeIdentifier: UTType.webP.identifier, fileExtension: ext,
                                           supportsLossyQuality: true, converting: !already, flattenAlphaToWhite: false)
            }
            if already && !resizing && !options.removeLocation {
                let ext = sourceExtension.isEmpty ? "webp" : sourceExtension
                return ResolvedImageTarget(utTypeIdentifier: sourceType, fileExtension: ext,
                                           supportsLossyQuality: false, converting: false, flattenAlphaToWhite: false)
            }
            if try hasAlpha() {
                let alreadyPNG = sourceType == UTType.png.identifier || sourceUTType?.conforms(to: .png) == true
                return ResolvedImageTarget(utTypeIdentifier: UTType.png.identifier,
                                           fileExtension: alreadyPNG && !sourceExtension.isEmpty ? sourceExtension : "png",
                                           supportsLossyQuality: false, converting: !alreadyPNG, flattenAlphaToWhite: false)
            }
            let alreadyJPEG = sourceType == UTType.jpeg.identifier || sourceUTType?.conforms(to: .jpeg) == true
            return ResolvedImageTarget(utTypeIdentifier: UTType.jpeg.identifier,
                                       fileExtension: alreadyJPEG && !sourceExtension.isEmpty ? sourceExtension : "jpg",
                                       supportsLossyQuality: true, converting: !alreadyJPEG, flattenAlphaToWhite: false)
        case .avif:
            let already = sourceType == avifIdentifier || sourceUTType?.identifier == avifIdentifier
            if supportedDestinations.contains(avifIdentifier) {
                let ext = already && !sourceExtension.isEmpty ? sourceExtension : "avif"
                return ResolvedImageTarget(utTypeIdentifier: avifIdentifier, fileExtension: ext,
                                           supportsLossyQuality: true, converting: !already, flattenAlphaToWhite: false)
            }
            if already && !resizing && !options.removeLocation {
                let ext = sourceExtension.isEmpty ? "avif" : sourceExtension
                return ResolvedImageTarget(utTypeIdentifier: sourceType, fileExtension: ext,
                                           supportsLossyQuality: false, converting: false, flattenAlphaToWhite: false)
            }
            if supportedDestinations.contains(UTType.heic.identifier) {
                return ResolvedImageTarget(utTypeIdentifier: UTType.heic.identifier,
                                           fileExtension: isHEIC && !sourceExtension.isEmpty ? sourceExtension : "heic",
                                           supportsLossyQuality: true, converting: !isHEIC, flattenAlphaToWhite: false)
            }
            if try hasAlpha() {
                let alreadyPNG = sourceType == UTType.png.identifier || sourceUTType?.conforms(to: .png) == true
                return ResolvedImageTarget(utTypeIdentifier: UTType.png.identifier,
                                           fileExtension: alreadyPNG && !sourceExtension.isEmpty ? sourceExtension : "png",
                                           supportsLossyQuality: false, converting: !alreadyPNG, flattenAlphaToWhite: false)
            }
            let alreadyJPEG = sourceType == UTType.jpeg.identifier || sourceUTType?.conforms(to: .jpeg) == true
            return ResolvedImageTarget(utTypeIdentifier: UTType.jpeg.identifier,
                                       fileExtension: alreadyJPEG && !sourceExtension.isEmpty ? sourceExtension : "jpg",
                                       supportsLossyQuality: true, converting: !alreadyJPEG, flattenAlphaToWhite: false)
        }
    }

    static func requiresBitmapDecode(options: ImageOptions, target: ResolvedImageTarget, resizing: Bool) -> Bool {
        options.removeLocation || resizing || target.converting || target.flattenAlphaToWhite
    }

    private static func transform(_ url: URL, options: ImageOptions, supportedDestinations: Set<String>) throws -> URL {
        try Task.checkCancellation()
        guard options.isActive else { return url }
        if let limit = options.maximumDimension, limit < 1 { throw UPicError.message(L10n.tr("图片最大尺寸必须大于零。")) }
        if let quality = options.jpegQuality, !quality.isFinite || !(0...1).contains(quality) {
            throw UPicError.message(L10n.tr("JPEG 质量必须在 0 到 1 之间。"))
        }
        // SVGs are documents. Preserve their vector data even on systems with an SVG decoder.
        if url.pathExtension.lowercased() == "svg" { return url }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let decodedSource = CGImageSourceCreateWithURL(url as CFURL, sourceOptions)
        try Task.checkCancellation()
        guard let source = decodedSource,
              let type = CGImageSourceGetType(source) else {
            if isProcessableImage(url) {
                throw UPicError.message(L10n.tr("无法读取该图片，请检查文件是否完整或关闭图片处理后重试。"))
            }
            return url
        }
        try Task.checkCancellation()
        let sourceTypeString = type as String
        let sourceType = UTType(sourceTypeString)
        let isHEIC = [UTType.heic.identifier, UTType.heif.identifier, "public.heics", "public.heifs"].contains(sourceTypeString)
            || sourceType?.conforms(to: .heic) == true || sourceType?.conforms(to: .heif) == true
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw UPicError.message(L10n.tr("无法读取图片。")) }
        let originalProperties = (CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any]) ?? [:]
        try Task.checkCancellation()
        let width = (originalProperties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (originalProperties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        if options.maximumDimension != nil && (width < 1 || height < 1) { throw UPicError.message(L10n.tr("无法读取图片尺寸。")) }
        let resizing = options.maximumDimension.map { max(width, height) > $0 } ?? false
        var cachedAlpha: Bool?
        var alphaDecodedImage: CGImage?
        func checkSourceAlpha() throws -> Bool {
            if let cachedAlpha { return cachedAlpha }
            let inspection = try inspectSourceAlpha(source, properties: originalProperties)
            cachedAlpha = inspection.hasAlpha
            alphaDecodedImage = inspection.decodedImage
            return inspection.hasAlpha
        }
        let target = try resolveOutputTarget(options: options, sourceType: sourceTypeString,
                                             sourceExtension: url.pathExtension, isHEIC: isHEIC,
                                             hasAlpha: checkSourceAlpha, resizing: resizing,
                                             supportedDestinations: supportedDestinations)
        let quality = target.supportsLossyQuality ? options.jpegQuality : nil
        guard target.converting || quality != nil || resizing || options.removeLocation else {
            alphaDecodedImage = nil
            return url
        }
        // Never silently flatten an animated image into its first frame.
        guard count == 1 else {
            alphaDecodedImage = nil
            throw UPicError.message(L10n.tr("此目标启用了图片处理，但文件包含多帧图像。请使用保留原图的目标上传。"))
        }
        // A transformed ImageIO thumbnail may have alpha storage even when
        // the source is opaque. Decide using the original image, before resize.
        if options.outputFormat == .original && options.convertHEICToJPEG && isHEIC, try checkSourceAlpha() {
            alphaDecodedImage = nil
            throw UPicError.message(L10n.tr("此 HEIC 图片包含透明通道，转换为 JPEG 会丢失透明度。请关闭 HEIC 转换后上传。"))
        }

        let ext = target.fileExtension
        let output = url.deletingPathExtension().appendingPathExtension("processed.\(ext)")
        // ImageIO may create its output before decoding/finalization fails. Never leave that file behind.
        guard !FileManager.default.fileExists(atPath: output.path) else {
            alphaDecodedImage = nil
            throw CocoaError(.fileWriteFileExists)
        }
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: output) } }

        let needsBitmapEncode = requiresBitmapDecode(options: options, target: target, resizing: resizing)
        try autoreleasepool {
            guard let writer = CGImageDestinationCreateWithURL(output as CFURL, target.utTypeIdentifier as CFString, 1, nil) else {
                alphaDecodedImage = nil
                throw UPicError.message(L10n.tr("此图片格式暂不支持处理，请关闭该目标的图片处理选项。"))
            }
            try Task.checkCancellation()
            // ExcludeGPS alone does not remove location hidden in MakerNote/custom XMP. For the
            // privacy option, encode pixels with structural properties only, carrying no source metadata.
            var properties = options.removeLocation ? [:] : originalProperties
            properties[kCGImagePropertyOrientation] = resizing ? 1 : (originalProperties[kCGImagePropertyOrientation] ?? 1)
            if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }

            if needsBitmapEncode {
                var rawImage: CGImage?
                if resizing, let limit = options.maximumDimension {
                    alphaDecodedImage = nil
                    rawImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: limit,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCache: false] as CFDictionary)
                } else {
                    rawImage = alphaDecodedImage ?? CGImageSourceCreateImageAtIndex(source, 0, sourceOptions)
                    alphaDecodedImage = nil
                }
                try Task.checkCancellation()
                guard let decoded = rawImage else { throw UPicError.message(L10n.tr("无法读取图片。")) }
                if resizing {
                    properties[kCGImagePropertyPixelWidth] = decoded.width
                    properties[kCGImagePropertyPixelHeight] = decoded.height
                    if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                        exif[kCGImagePropertyExifPixelXDimension] = decoded.width
                        exif[kCGImagePropertyExifPixelYDimension] = decoded.height
                        properties[kCGImagePropertyExifDictionary] = exif
                    }
                    if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                        tiff[kCGImagePropertyTIFFOrientation] = 1
                        properties[kCGImagePropertyTIFFDictionary] = tiff
                    }
                }
                let outputImage: CGImage = target.flattenAlphaToWhite ? try flattenAlphaOntoWhite(decoded) : decoded
                rawImage = nil
                try Task.checkCancellation()
                CGImageDestinationAddImage(writer, outputImage, properties as CFDictionary)
            } else {
                alphaDecodedImage = nil
                try Task.checkCancellation()
                CGImageDestinationAddImageFromSource(writer, source, 0, properties as CFDictionary)
            }
            try Task.checkCancellation()
            guard CGImageDestinationFinalize(writer) else {
                throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
            }
        }
        try Task.checkCancellation()
        try FileManager.default.removeItem(at: url)
        try Task.checkCancellation()
        complete = true
        return output
    }

    private final class BandedAlphaFlattenStream {
        private let lock = NSLock()
        let image: CGImage
        let colorSpace: CGColorSpace
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let bandRows: Int
        let totalBytes: Int
        let buffer: UnsafeMutableRawPointer
        var currentBandStart = -1
        var currentBandRows = 0
        var offset = 0

        init(image: CGImage, colorSpace: CGColorSpace, width: Int, height: Int,
             bytesPerRow: Int, bandRows: Int, totalBytes: Int, buffer: UnsafeMutableRawPointer) {
            self.image = image
            self.colorSpace = colorSpace
            self.width = width
            self.height = height
            self.bytesPerRow = bytesPerRow
            self.bandRows = bandRows
            self.totalBytes = totalBytes
            self.buffer = buffer
        }

        deinit {
            free(buffer)
        }

        func readBytes(into destination: UnsafeMutableRawPointer, count: Int) -> Int {
            lock.withLock {
                let available = min(count, totalBytes - offset)
                guard available > 0 else { return 0 }
                let out = destination.assumingMemoryBound(to: UInt8.self)
                var copied = 0
                while copied < available {
                    let row = (offset + copied) / bytesPerRow
                    if row < currentBandStart || row >= currentBandStart + currentBandRows {
                        let bandStart = (row / bandRows) * bandRows
                        renderBand(startingAt: bandStart)
                    }
                    let offsetInBand = (offset + copied) - (currentBandStart * bytesPerRow)
                    let bandBytes = currentBandRows * bytesPerRow
                    let chunk = min(available - copied, bandBytes - offsetInBand)
                    memcpy(out.advanced(by: copied), buffer.advanced(by: offsetInBand), chunk)
                    copied += chunk
                }
                offset += available
                return available
            }
        }

        func skipForward(_ count: off_t) -> off_t {
            lock.withLock {
                guard count > 0 else { return 0 }
                let remaining = totalBytes - offset
                let step = Int(min(Int64(count), Int64(remaining)))
                offset += step
                return off_t(step)
            }
        }

        func rewind() {
            lock.withLock {
                offset = 0
            }
        }

        private func renderBand(startingAt row: Int) {
            let rows = min(bandRows, height - row)
            guard rows > 0 else { return }
            autoreleasepool {
                guard let context = CGContext(data: buffer, width: width, height: rows, bitsPerComponent: 8,
                                              bytesPerRow: bytesPerRow, space: colorSpace,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
                context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: rows))
                // CGContext origin is bottom-left; align pixel rows [row ..< row + rows] (top-down) into [0 ..< rows].
                let bottomY = -(height - (row + rows))
                context.draw(image, in: CGRect(x: 0, y: bottomY, width: width, height: height))
            }
            currentBandStart = row
            currentBandRows = rows
        }
    }

    static func flattenAlphaOntoWhite(_ image: CGImage,
                                      maxBandRows: Int = 256,
                                      maxBandBytes: Int = 4 * 1024 * 1024) throws -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        let (bytesPerRow, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (totalBytes, totalOverflow) = height.multipliedReportingOverflow(by: bytesPerRow)
        guard !rowOverflow, !totalOverflow, bytesPerRow > 0, totalBytes > 0 else {
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        let fallbackSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let preferredSpace: CGColorSpace
        if let cs = image.colorSpace, cs.model == .rgb, !CGColorSpaceUsesExtendedRange(cs), cs.supportsOutput {
            preferredSpace = cs
        } else {
            preferredSpace = fallbackSpace
        }
        let cappedRows = max(1, min(height, min(max(1, maxBandRows), max(1, maxBandBytes / bytesPerRow))))
        let (bandByteCount, bandOverflow) = cappedRows.multipliedReportingOverflow(by: bytesPerRow)
        guard !bandOverflow, bandByteCount > 0, let buffer = malloc(bandByteCount) else {
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        let validatedSpace: CGColorSpace
        if CGContext(data: buffer, width: width, height: cappedRows, bitsPerComponent: 8,
                     bytesPerRow: bytesPerRow, space: preferredSpace, bitmapInfo: bitmapInfo) != nil {
            validatedSpace = preferredSpace
        } else if CGContext(data: buffer, width: width, height: cappedRows, bitsPerComponent: 8,
                            bytesPerRow: bytesPerRow, space: fallbackSpace, bitmapInfo: bitmapInfo) != nil {
            validatedSpace = fallbackSpace
        } else {
            free(buffer)
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        let stream = BandedAlphaFlattenStream(
            image: image,
            colorSpace: validatedSpace,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            bandRows: cappedRows,
            totalBytes: totalBytes,
            buffer: buffer
        )
        let info = Unmanaged.passRetained(stream).toOpaque()
        var callbacks = CGDataProviderSequentialCallbacks(
            version: 0,
            getBytes: { info, dst, count in
                guard let info else { return 0 }
                return Unmanaged<BandedAlphaFlattenStream>.fromOpaque(info).takeUnretainedValue()
                    .readBytes(into: dst, count: count)
            },
            skipForward: { info, count in
                guard let info else { return 0 }
                return Unmanaged<BandedAlphaFlattenStream>.fromOpaque(info).takeUnretainedValue()
                    .skipForward(count)
            },
            rewind: { info in
                guard let info else { return }
                Unmanaged<BandedAlphaFlattenStream>.fromOpaque(info).takeUnretainedValue().rewind()
            },
            releaseInfo: { info in
                guard let info else { return }
                Unmanaged<BandedAlphaFlattenStream>.fromOpaque(info).release()
            }
        )
        guard let provider = CGDataProvider(sequentialInfo: info, callbacks: &callbacks) else {
            Unmanaged<BandedAlphaFlattenStream>.fromOpaque(info).release()
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        guard let flattened = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: validatedSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        return flattened
    }

    /// ImageIO does not require every source to provide HasAlpha. If absent,
    /// inspect the untransformed pixels; decoding failure must not grant a
    /// conversion that could discard transparency.
    static func sourceHasAlpha(_ source: CGImageSource, properties: [CFString: Any]) throws -> Bool {
        try inspectSourceAlpha(source, properties: properties).hasAlpha
    }

    static func inspectSourceAlpha(_ source: CGImageSource, properties: [CFString: Any]) throws -> (hasAlpha: Bool, decodedImage: CGImage?) {
        try Task.checkCancellation()
        if let hasAlpha = properties[kCGImagePropertyHasAlpha] as? NSNumber { return (hasAlpha.boolValue, nil) }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw UPicError.message(L10n.tr("无法读取图片。"))
        }
        try Task.checkCancellation()
        let hasAlpha = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(image.alphaInfo)
        return (hasAlpha, image)
    }

    private static let sourceTypes = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

    public static func isProcessableImage(_ url: URL) -> Bool {
        let suffix = url.pathExtension.lowercased()
        if imageExtensions.contains(suffix) { return true }
        guard let type = UTType(filenameExtension: suffix), type.conforms(to: .image),
              !type.conforms(to: .svg) else { return false }
        return sourceTypes.contains(type.identifier)
    }

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "heic", "heif", "tif", "tiff", "webp", "avif", "bmp", "ico", "dng"]

    private static func mimeType(forExtension suffix: String) -> String {
        // Common upload MIME types must not depend on a running Launch Services daemon.
        let known = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "jfif": "image/jpeg", "png": "image/png",
                     "gif": "image/gif", "webp": "image/webp", "avif": "image/avif", "heic": "image/heic",
                     "heif": "image/heif", "tif": "image/tiff", "tiff": "image/tiff", "bmp": "image/bmp",
                     "svg": "image/svg+xml", "txt": "text/plain", "json": "application/json", "pdf": "application/pdf",
                     "mp4": "video/mp4", "mov": "video/quicktime", "zip": "application/zip"]
        return known[suffix.lowercased()] ?? UTType(filenameExtension: suffix)?.preferredMIMEType ?? "application/octet-stream"
    }

    public static func thumbnail(_ url: URL) -> Data? {
        autoreleasepool {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
                  !Task.isCancelled,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 400,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false] as CFDictionary), !Task.isCancelled else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.65] as CFDictionary)
            guard !Task.isCancelled, CGImageDestinationFinalize(destination), !Task.isCancelled else { return nil }
            return data as Data
        }
    }

    public static func multipart(file: URL, info: UploadFileInfo, body: UploadBody, to output: URL,
                                 boundary: String) throws {
        try Task.checkCancellation()
        guard body.kind == .multipart, let field = body.fileField, !field.isEmpty else {
            throw UPicError.message(L10n.tr("插件未提供上传文件字段。"))
        }
        func safe(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 && $0 != "\"" && $0 != "\\" }
        }
        let filename = info.name.replacingOccurrences(of: "\"", with: "_")
        guard safe(field), safe(filename), body.fields?.keys.allSatisfy(safe) ?? true else {
            throw UPicError.message(L10n.tr("上传字段或文件名包含不支持的字符。"))
        }
        let fd = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw UPicError.message(L10n.tr("无法创建上传表单临时文件。")) }
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // Only remove an output that this call created. Install cleanup before
        // opening the source or changing protection attributes can fail.
        var complete = false
        defer {
            try? writer.close()
            if !complete { try? FileManager.default.removeItem(at: output) }
        }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var protectedURL = output; try protectedURL.setResourceValues(excluded)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: output.path)
        #endif
        func write(_ text: String) throws {
            try Task.checkCancellation()
            try writer.write(contentsOf: Data(text.utf8))
        }
        for (key, value) in (body.fields ?? [:]).sorted(by: { $0.key < $1.key }) {
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(filename)\"\r\nContent-Type: \(info.mimeType)\r\n\r\n")
        while true {
            let finished: Bool = try autoreleasepool {
                try Task.checkCancellation()
                guard let data = try reader.read(upToCount: 1024 * 1024), !data.isEmpty else { return true }
                try Task.checkCancellation()
                try writer.write(contentsOf: data)
                return false
            }
            if finished { break }
        }
        try write("\r\n--\(boundary)--\r\n")
        try Task.checkCancellation()
        try writer.close()
        try Task.checkCancellation()
        complete = true
    }

    /// Streams `{ ...fields, [fileField]: base64(fileBytes) }` into a protected temporary file.
    public static func jsonBase64(file: URL, body: UploadBody, to output: URL) throws {
        try Task.checkCancellation()
        guard body.kind == .jsonBase64, let field = body.fileField, !field.isEmpty else {
            throw UPicError.message(L10n.tr("插件未提供上传文件字段。"))
        }
        let fd = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw UPicError.message(L10n.tr("无法创建上传表单临时文件。")) }
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var complete = false
        defer {
            try? writer.close()
            if !complete { try? FileManager.default.removeItem(at: output) }
        }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var protectedURL = output; try protectedURL.setResourceValues(excluded)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: output.path)
        #endif
        func writeData(_ data: Data) throws {
            try Task.checkCancellation()
            try writer.write(contentsOf: data)
        }
        func writeString(_ text: String) throws {
            try writeData(Data(text.utf8))
        }
        func jsonEncodedString(_ value: String) throws -> Data {
            let encoded = try JSONEncoder().encode(value)
            return encoded
        }
        try writeString("{")
        var needsComma = false
        for (key, value) in (body.fields ?? [:]).sorted(by: { $0.key < $1.key }) where key != field {
            if needsComma { try writeString(",") }
            try writeData(try jsonEncodedString(key))
            try writeString(":")
            try writeData(try jsonEncodedString(value))
            needsComma = true
        }
        if needsComma { try writeString(",") }
        try writeData(try jsonEncodedString(field))
        try writeString(":\"")
        // 786,432 bytes is a multiple of 3 so intermediate base64 chunks emit no '=' padding.
        let chunkSize = 3 * 256 * 1024
        var remainderBytes: [UInt8] = []
        while true {
            let finished: Bool = try autoreleasepool {
                try Task.checkCancellation()
                guard let block = try reader.read(upToCount: chunkSize), !block.isEmpty else { return true }
                try Task.checkCancellation()
                var combined: Data
                if remainderBytes.isEmpty {
                    combined = block
                } else {
                    combined = Data(remainderBytes)
                    combined.append(block)
                    remainderBytes.removeAll(keepingCapacity: true)
                }
                let completeCount = (combined.count / 3) * 3
                if completeCount > 0 {
                    let encoded = combined.prefix(completeCount).base64EncodedData()
                    try writeData(encoded)
                }
                if completeCount < combined.count {
                    remainderBytes = Array(combined.suffix(combined.count - completeCount))
                }
                return false
            }
            if finished { break }
        }
        if !remainderBytes.isEmpty {
            try autoreleasepool {
                try writeData(Data(remainderBytes).base64EncodedData())
            }
        }
        try writeString("\"}")
        try Task.checkCancellation()
        try writer.close()
        try Task.checkCancellation()
        complete = true
    }
}
