import SwiftUI
import UIKit

/// UIKit exposes the actual menu lifetime, including scrolling and submenus.
struct PlayerMenuButton: UIViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    var symbol: String?
    var title: String?
    let accessibilityLabel: String
    let menu: () -> UIMenu
    let presentationChanged: (Bool) -> Void

    func makeUIView(context: Context) -> TrackedMenuButton {
        let button = TrackedMenuButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [])
        return button
    }
    func updateUIView(_ button: TrackedMenuButton, context: Context) {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .white
        configuration.image = symbol.flatMap { UIImage(systemName: $0) }
        configuration.title = title
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
            return result
        }
        button.configuration = configuration
        button.isEnabled = isEnabled
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityValue = title
        button.makeMenu = menu
        button.presentationChanged = presentationChanged
    }
    static func dismantleUIView(_ button: TrackedMenuButton, coordinator: ()) {
        let endPresentation = button.isPresentingMenu ? button.presentationChanged : nil
        button.presentationChanged = nil
        button.contextMenuInteraction?.dismissMenu()
        button.makeMenu = nil
        button.menu = nil
        if let endPresentation { Task { @MainActor in endPresentation(false) } }
    }
}

final class TrackedMenuButton: UIButton {
    private(set) var isPresentingMenu = false
    var makeMenu: (() -> UIMenu)?
    var presentationChanged: ((Bool) -> Void)?
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        // Build once when opened, not on every playback-clock update.
        menu = makeMenu?()
        return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
    }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        isPresentingMenu = true
        presentationChanged?(true)
    }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        let finish = { [weak self] in self?.isPresentingMenu = false; self?.presentationChanged?(false) }
        if let animator { animator.addCompletion { finish() } } else { finish() }
    }
}

struct VideoShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
