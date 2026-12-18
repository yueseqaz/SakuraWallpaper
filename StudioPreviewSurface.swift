import AppKit
import AVFoundation
import SwiftUI

/// AppKit supplies GIF playback, AVPlayer rendering and Finder drops inside the SwiftUI layout.
struct StudioPreviewSurface: NSViewRepresentable {
    let media: WallpaperStudioModel.Media
    let fit: WallpaperFitMode
    var playsGIF = true
    var acceptsDrop: ((URL) -> Bool)? = nil
    var performDrop: (([URL]) -> Bool)? = nil
    var dragChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> PreviewNSView { PreviewNSView(frame: .zero) }

    func updateNSView(_ view: PreviewNSView, context: Context) {
        view.configure(media, fit: fit, playsGIF: playsGIF)
        view.acceptsDrop = acceptsDrop
        view.performDrop = performDrop
        view.dragChanged = dragChanged
    }

    final class PreviewNSView: NSView {
        var acceptsDrop: ((URL) -> Bool)?
        var performDrop: (([URL]) -> Bool)?
        var dragChanged: ((Bool) -> Void)?
        private let imageView = NSImageView()
        private let playerLayer = AVPlayerLayer()
        private var fitMode = WallpaperFitMode.fill

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.addSublayer(playerLayer)
            playerLayer.isHidden = true
            imageView.imageScaling = .scaleAxesIndependently
            imageView.isHidden = true
            addSubview(imageView)
            registerForDraggedTypes([.fileURL])
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ media: WallpaperStudioModel.Media, fit: WallpaperFitMode, playsGIF: Bool) {
            if fitMode != fit { fitMode = fit; needsLayout = true }
            switch media {
            case .image(let image, let animated):
                if imageView.image !== image { imageView.image = image; needsLayout = true }
                let animates = animated && playsGIF
                if imageView.animates != animates { imageView.animates = animates }
                imageView.isHidden = false
                playerLayer.player = nil
                playerLayer.isHidden = true
            case .video(let player):
                if playerLayer.player !== player { playerLayer.player = player }
                playerLayer.videoGravity = fit == .fit ? .resizeAspect : fit == .fill ? .resizeAspectFill : .resize
                playerLayer.isHidden = false
                clearImage()
            case .none, .loading, .unavailable:
                playerLayer.player = nil
                playerLayer.isHidden = true
                clearImage()
            }
        }

        private func clearImage() {
            imageView.isHidden = true
            imageView.animates = false
            imageView.image = nil
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
            guard fitMode != .stretch, let size = imageView.image?.size, size.width > 0, size.height > 0 else {
                imageView.frame = bounds
                return
            }
            let x = bounds.width / size.width
            let y = bounds.height / size.height
            let scale = fitMode == .fill ? max(x, y) : min(x, y)
            let width = size.width * scale, height = size.height * scale
            imageView.frame = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let accepts = acceptsDrop.map { predicate in urls(from: sender).contains(where: predicate) } ?? false
            dragChanged?(accepts)
            return accepts ? .copy : []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { dragChanged?(false) }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            dragChanged?(false)
            return performDrop?(urls(from: sender)) ?? false
        }

        private func urls(from sender: NSDraggingInfo) -> [URL] {
            sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }
    }
}

struct StudioThumbnail: View {
    let url: URL
    let placeholder: Color
    let iconColor: Color
    @StudioState private var image: NSImage?

    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            } else {
                Image(systemName: "photo").foregroundColor(iconColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(placeholder)
            }
        }
        .accessibilityHidden(true)
        .onAppear {
            if image == nil {
                ThumbnailProvider.shared.requestThumbnail(for: url, size: NSSize(width: 224, height: 92)) { image = $0 }
            }
        }
    }
}
