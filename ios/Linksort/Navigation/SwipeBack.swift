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

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = self
        }

        /// On the first screen, or while a screen is still moving, the gesture
        /// would leave the stack stuck.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController else { return false }
            return stack.viewControllers.count > 1 && stack.transitionCoordinator == nil
        }

        /// Dragging the graph or scrolling doesn't start at the edge. Swiping
        /// back does.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }
    }
}
