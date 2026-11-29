import SwiftUI
import UIKit

struct PlayerGestures: UIViewRepresentable {
    var enabled: Bool
    let tap: () -> Void
    let doubleTap: (Double) -> Void
    let pan: (CGPoint, CGFloat, Bool, Bool) -> Void
    let pinch: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .clear
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.single))
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.double(_:)))
        double.numberOfTapsRequired = 2; single.require(toFail: double)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.zoom(_:)))
        for gesture in [single, double, pan, pinch] { view.addGestureRecognizer(gesture) }
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.owner = self
        view.gestureRecognizers?.forEach { if $0.isEnabled != enabled { $0.isEnabled = enabled } }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }
    final class Coordinator: NSObject {
        var owner: PlayerGestures
        init(_ owner: PlayerGestures) { self.owner = owner }
        @objc func single() { owner.tap() }
        @objc func double(_ gesture: UITapGestureRecognizer) {
            owner.doubleTap(gesture.location(in: gesture.view).x / max(1, gesture.view?.bounds.width ?? 1))
        }
        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            owner.pan(gesture.translation(in: gesture.view), gesture.view?.bounds.width ?? 1,
                      gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed,
                      gesture.state == .cancelled || gesture.state == .failed)
        }
        @objc func zoom(_ gesture: UIPinchGestureRecognizer) { if gesture.state == .ended { owner.pinch(gesture.scale > 1) } }
    }
}
