import SwiftUI
import UIKit

extension View {
    /// Swiping from the left edge goes back, also with the navigation bar
    /// hidden: UIKit turns the gesture off then. For the first screen of a
    /// `NavigationStack`, which is there as long as the stack is.
    func swipeBackWithHiddenBar() -> some View {
        background(SwipeBack().accessibilityHidden(true))
    }
}

private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        /// How far from the left edge of the stack a swipe may start on iPad.
        private static let edgeWidth: CGFloat = 24

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = self
            if #available(iOS 26.0, *) {
                navigationController?.interactiveContentPopGestureRecognizer?.delegate = self
            }
        }

        /// The system's edge gesture starts at the edge of the window, which is
        /// the sidebar on iPad. There, iOS 26's gesture for swiping anywhere in
        /// the page takes over, kept to the page's own edge so that the graph
        /// and wide content still move under the finger.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isContentGesture(gesture) else { return true }
            guard let page = navigationController?.view else { return false }
            return page.convert(page.bounds, to: nil).minX > 0 && touch.location(in: page).x <= Self.edgeWidth
        }

        /// On the first screen, or while a screen is still moving, the gesture
        /// would leave the stack stuck.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController else { return false }
            if isContentGesture(gesture), let pan = gesture as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: stack.view)
                guard velocity.x > abs(velocity.y) else { return false }
            }
            return stack.viewControllers.count > 1 && stack.transitionCoordinator == nil
        }

        /// Dragging the graph or scrolling doesn't start at the edge. Swiping
        /// back does. Holding a link or text there still works: the gesture for
        /// the page doesn't give up while a finger rests.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            !(isContentGesture(gesture) && other is UILongPressGestureRecognizer)
        }

        private func isContentGesture(_ gesture: UIGestureRecognizer) -> Bool {
            if #available(iOS 26.0, *) {
                return gesture === navigationController?.interactiveContentPopGestureRecognizer
            }
            return false
        }
    }
}
