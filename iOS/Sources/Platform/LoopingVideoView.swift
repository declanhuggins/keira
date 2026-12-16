import AVFoundation
import SwiftUI
import UIKit

struct LoopingVideoView: UIViewRepresentable {
    let url: URL
    var isMuted = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        context.coordinator.configure(url: url, view: view, muted: isMuted)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.configure(url: url, view: view, muted: isMuted)
        }
        context.coordinator.player?.isMuted = isMuted
    }

    static func dismantleUIView(_ uiView: PlayerView, coordinator: Coordinator) {
        coordinator.validationTask?.cancel()
        coordinator.player?.pause()
        coordinator.looper = nil
        coordinator.player = nil
        uiView.playerLayer.player = nil
    }

    final class Coordinator {
        fileprivate var player: AVQueuePlayer?
        fileprivate var looper: AVPlayerLooper?
        fileprivate var url: URL?
        fileprivate var validationTask: Task<Void, Never>?

        @MainActor
        func configure(url: URL, view: PlayerView, muted: Bool) {
            validationTask?.cancel()
            player?.pause()
            looper = nil
            player = nil
            self.url = url
            view.playerLayer.player = nil
            view.showStatus("Checking video…")
            validationTask = Task { @MainActor [weak self, weak view] in
                let isSafe = await LivePhotoBuilder.canSafelyDecode(videoURL: url)
                guard !Task.isCancelled, let self, let view, self.url == url else { return }
                guard isSafe else {
                    view.showStatus("This video exceeds Keira’s safe iPhone playback limits or uses an unsupported codec.")
                    return
                }
                let item = AVPlayerItem(url: url)
                let player = AVQueuePlayer()
                player.isMuted = muted
                player.actionAtItemEnd = .none
                self.player = player
                self.looper = AVPlayerLooper(player: player, templateItem: item)
                view.playerLayer.player = player
                view.showStatus(nil)
                player.play()
            }
        }
    }
}

final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private let statusLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspectFill
        prepareStatusLabel()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        playerLayer.videoGravity = .resizeAspectFill
        prepareStatusLabel()
    }

    func showStatus(_ message: String?) {
        statusLabel.text = message
        statusLabel.isHidden = message == nil
    }

    private func prepareStatusLabel() {
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}
