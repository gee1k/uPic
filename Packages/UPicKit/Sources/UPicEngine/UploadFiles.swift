import UPicLocalization
import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import UPicDomain
import Darwin

/// File copying and hashing use bounded buffers. Image processing is explicit and uses ImageIO.
/// Cancellation is checked between chunks and ImageIO calls; a synchronous system call must return first.
/// Scripts never receive filesystem paths.
public enum UploadFiles {
    public static func describe(_ url: URL, name: String) throws -> UploadFileInfo {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256(), md5 = Insecure.MD5(), size: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty else { break }
            try Task.checkCancellation()
            sha.update(data: block); md5.update(data: block); size += Int64(block.count)
        }
        try Task.checkCancellation()
        return UploadFileInfo(name: name, size: size,
            mimeType: mimeType(forExtension: (name as NSString).pathExtension),
            sha256: sha.finalize().map { String(format: "%02x", $0) }.joined(),
            md5: md5.finalize().map { String(format: "%02x", $0) }.joined())
    }

    public static func stage(_ source: URL, directory: URL, id: UUID, options: ImageOptions) throws -> URL {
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
        let outputDescriptor = openat(directoryDescriptor, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let writer = FileHandle(fileDescriptor: outputDescriptor, closeOnDealloc: true)
        defer { try? writer.close() }
        do {
            while true {
                try Task.checkCancellation()
                guard let block = try reader.read(upToCount: 1024 * 1024), !block.isEmpty else { break }
                try Task.checkCancellation()
                try writer.write(contentsOf: block)
            }
            try Task.checkCancellation()
            try writer.synchronize(); try writer.close()
            try Task.checkCancellation()
            return try transform(destination, options: options)
        }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
    }

    private static func transform(_ url: URL, options: ImageOptions) throws -> URL {
        try Task.checkCancellation()
        guard options.maximumDimension != nil || options.jpegQuality != nil || options.convertHEICToJPEG || options.removeLocation else { return url }
        if let limit = options.maximumDimension, limit < 1 { throw UPicError.message(L10n.tr("图片最大尺寸必须大于零。")) }
        if let quality = options.jpegQuality, !quality.isFinite || !(0...1).contains(quality) {
            throw UPicError.message(L10n.tr("JPEG 质量必须在 0 到 1 之间。"))
        }
        let decodedSource = CGImageSourceCreateWithURL(url as CFURL, nil)
        try Task.checkCancellation()
        guard let source = decodedSource,
              let type = CGImageSourceGetType(source) else {
            if imageExtensions.contains(url.pathExtension.lowercased()) || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                throw UPicError.message(L10n.tr("无法读取图片，已停止上传以免跳过图片处理设置。"))
            }
            return url
        }
        try Task.checkCancellation()
        let sourceType = UTType(type as String)
        let isHEIC = [UTType.heic.identifier, UTType.heif.identifier, "public.heics", "public.heifs"].contains(type as String)
            || sourceType?.conforms(to: .heic) == true || sourceType?.conforms(to: .heif) == true
        let converting = options.convertHEICToJPEG && isHEIC
        let outputType = converting ? UTType.jpeg.identifier : type as String
        let quality = outputType == UTType.jpeg.identifier ? options.jpegQuality : nil
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw UPicError.message(L10n.tr("无法读取图片。")) }
        let originalProperties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        try Task.checkCancellation()
        let width = (originalProperties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (originalProperties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        if options.maximumDimension != nil && (width < 1 || height < 1) { throw UPicError.message(L10n.tr("无法读取图片尺寸。")) }
        let resizing = options.maximumDimension.map { max(width, height) > $0 } ?? false
        guard converting || quality != nil || resizing || options.removeLocation else { return url }
        // Never silently flatten an animated image into its first frame.
        guard count == 1 else { throw UPicError.message(L10n.tr("此目标启用了图片处理，但文件包含多帧图像。请使用保留原图的目标上传。")) }
        // A transformed ImageIO thumbnail may have alpha storage even when
        // the source is opaque. Decide using the original image, before resize.
        if converting, try sourceHasAlpha(source, properties: originalProperties) {
            throw UPicError.message(L10n.tr("此 HEIC 图片包含透明通道，转换为 JPEG 会丢失透明度。请关闭 HEIC 转换后上传。"))
        }

        let image: CGImage?
        if resizing, let limit = options.maximumDimension {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: limit, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        } else { image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) }
        try Task.checkCancellation()
        guard let image else { throw UPicError.message(L10n.tr("无法读取图片。")) }
        let ext = converting ? "jpg" : (url.pathExtension.isEmpty ? (UTType(outputType)?.preferredFilenameExtension ?? "image") : url.pathExtension)
        let output = url.deletingPathExtension().appendingPathExtension("processed.\(ext)")
        // ImageIO may create its output before decoding/finalization fails. Never leave that file behind.
        guard !FileManager.default.fileExists(atPath: output.path) else { throw CocoaError(.fileWriteFileExists) }
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: output) } }
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, outputType as CFString, 1, nil) else {
            throw UPicError.message(L10n.tr("此图片格式暂不支持处理，请关闭该目标的图片处理选项。"))
        }
        try Task.checkCancellation()
        // ExcludeGPS alone does not remove location hidden in MakerNote/custom XMP. For the
        // privacy option, encode pixels with structural properties only, carrying no source metadata.
        var properties = options.removeLocation ? [:] : originalProperties
        properties[kCGImagePropertyOrientation] = resizing ? 1 : (originalProperties[kCGImagePropertyOrientation] ?? 1)
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        if resizing {
            properties[kCGImagePropertyPixelWidth] = image.width; properties[kCGImagePropertyPixelHeight] = image.height
            if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = image.width; exif[kCGImagePropertyExifPixelYDimension] = image.height
                properties[kCGImagePropertyExifDictionary] = exif
            }
            if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1; properties[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        try Task.checkCancellation()
        if options.removeLocation || resizing {
            CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        } else { CGImageDestinationAddImageFromSource(writer, source, 0, properties as CFDictionary) }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(writer) else {
            throw UPicError.message(L10n.tr("无法保存处理后的图片。"))
        }
        try Task.checkCancellation()
        try FileManager.default.removeItem(at: url)
        try Task.checkCancellation()
        complete = true
        return output
    }

    /// ImageIO does not require every source to provide HasAlpha. If absent,
    /// inspect the untransformed pixels; decoding failure must not grant a
    /// conversion that could discard transparency.
    static func sourceHasAlpha(_ source: CGImageSource, properties: [CFString: Any]) throws -> Bool {
        try Task.checkCancellation()
        if let hasAlpha = properties[kCGImagePropertyHasAlpha] as? NSNumber { return hasAlpha.boolValue }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw UPicError.message(L10n.tr("无法读取图片。"))
        }
        try Task.checkCancellation()
        return [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(image.alphaInfo)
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
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              !Task.isCancelled,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 400,
                kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary), !Task.isCancelled else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.65] as CFDictionary)
        guard !Task.isCancelled, CGImageDestinationFinalize(destination), !Task.isCancelled else { return nil }
        return data as Data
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
        guard safe(field), safe(info.name), body.fields?.keys.allSatisfy(safe) ?? true else {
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
        try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(info.name)\"\r\nContent-Type: \(info.mimeType)\r\n\r\n")
        while true {
            try Task.checkCancellation()
            guard let data = try reader.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            try Task.checkCancellation()
            try writer.write(contentsOf: data)
        }
        try write("\r\n--\(boundary)--\r\n")
        try Task.checkCancellation()
        try writer.synchronize(); try writer.close()
        try Task.checkCancellation()
        complete = true
    }
}
