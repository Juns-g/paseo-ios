// Adapted from monocode-native/mobile/src/features/sessions/attachments.ts and Composer.tsx (MIT, Copyright (c) 2026 Nick and contributors).
import ImageIO
import PaseoCore
import PhotosUI
import SwiftUI
import UIKit

/// A photo held in the composer until it is sent: already scaled and JPEG-encoded.
struct ImageAttachment: Identifiable, @unchecked Sendable {
    let id = UUID()
    let outgoing: OutgoingImage
    let thumbnail: UIImage
    /// Decoded size, for the message's total.
    let base64Bytes: Int
}

enum ImageAttachments {
    /// A message carries at most this many photos.
    static let maxCount = 10
    /// Per photo, as it travels as base64.
    static let maxFileBytes = 10 * 1024 * 1024
    /// The whole message's, under the link's request limit with room for the text.
    static let maxTotalBase64 = 24 * 1024 * 1024
    /// A photo's longer side; larger ones are scaled down.
    static let maxSide = 2048
    static let jpegQuality = 0.85

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Loads, scales and encodes picked photos off the main actor. Returns what could be attached
    /// and the first problem met, if any.
    static func load(_ items: [PhotosPickerItem], held: [ImageAttachment]) async -> (added: [ImageAttachment], problem: String?) {
        let room = max(0, maxCount - held.count)
        var problem: String?
        if items.count > room { problem = "一条消息最多带 \(maxCount) 张图片。" }
        var total = held.reduce(0) { $0 + $1.base64Bytes }
        var added: [ImageAttachment] = []
        for item in items.prefix(room) {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw Failure(errorDescription: "无法读取所选图片。")
                }
                let image = try await Task.detached(priority: .userInitiated) { try encode(data) }.value
                if image.base64Bytes > maxFileBytes { throw Failure(errorDescription: "图片超过 10 MB 的限制。") }
                if total + image.base64Bytes > maxTotalBase64 {
                    throw Failure(errorDescription: "这些图片太大，无法一起发送。请移除一些后重试。")
                }
                total += image.base64Bytes
                added.append(image)
            } catch {
                problem = problem ?? error.localizedDescription
            }
        }
        return (added, problem)
    }

    /// Scaled down so the longer side is at most `maxSide`, then JPEG at `jpegQuality`.
    private static func encode(_ data: Data) throws -> ImageAttachment {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw Failure(errorDescription: "无法读取所选图片。")
        }
        func scaled(_ side: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ] as CFDictionary)
        }
        guard let full = scaled(maxSide), let jpeg = UIImage(cgImage: full).jpegData(compressionQuality: jpegQuality) else {
            throw Failure(errorDescription: "无法处理所选图片。")
        }
        let thumb = scaled(240).map { UIImage(cgImage: $0) } ?? UIImage(cgImage: full)
        let base64 = jpeg.base64EncodedString()
        return ImageAttachment(
            outgoing: OutgoingImage(data: base64, mimeType: "image/jpeg"),
            thumbnail: thumb,
            base64Bytes: base64.utf8.count
        )
    }
}

/// The held photos as a row of thumbnail chips, each with a remove button.
struct AttachmentStrip: View {
    let images: [ImageAttachment]
    let onRemove: (ImageAttachment) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    Image(uiImage: image.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                Haptics.play(.light)
                                onRemove(image)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 6, y: -6)
                            .accessibilityLabel("移除图片")
                        }
                        .padding(.top, 6)
                        .padding(.trailing, 6)
                        .accessibilityLabel("已添加的图片")
                }
            }
            .padding(.horizontal, 8)
        }
    }
}
