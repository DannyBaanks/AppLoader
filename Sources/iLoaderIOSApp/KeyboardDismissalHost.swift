import SwiftUI
import UIKit

/// A single observer per AppLoader window also covers forms presented in sheets.
struct KeyboardDismissalHost: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ uiView: Host, context: Context) {}

    final class Host: UIView, UIGestureRecognizerDelegate {
        private weak var editing: UITextField?
        private lazy var outsideTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            return tap
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            stopTracking()
            isUserInteractionEnabled = false
            guard window != nil else { return }
            center.addObserver(self, selector: #selector(began(_:)),
                               name: UITextField.textDidBeginEditingNotification, object: nil)
            center.addObserver(self, selector: #selector(ended(_:)),
                               name: UITextField.textDidEndEditingNotification, object: nil)
        }

        @objc private func began(_ notification: Notification) {
            guard let field = notification.object as? UITextField,
                  let window, field.window === window else { return }
            editing = field
            if outsideTap.view == nil { window.addGestureRecognizer(outsideTap) }
        }

        @objc private func ended(_ notification: Notification) {
            guard let field = notification.object as? UITextField, field === editing else { return }
            stopTracking()
        }

        private func stopTracking() {
            outsideTap.view?.removeGestureRecognizer(outsideTap)
            editing = nil
        }

        @objc private func dismissKeyboard() {
            editing?.resignFirstResponder()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // Leave caret placement, text selection and direct field switching to UIKit.
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

extension View {
    /// SwiftUI owns the input accessory view. Publish the button in each
    /// presentation's keyboard toolbar, including sheets with a number pad.
    func keyboardDoneButton() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Listo") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
                .accessibilityHint("Oculta el teclado")
            }
        }
    }
}
