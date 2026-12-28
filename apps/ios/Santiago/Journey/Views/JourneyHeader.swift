import SwiftUI

/// The head of the journeys and of a journey: a large name at the leading edge, the round ✕ at its end, and the round arrow before
/// it where there is something to go back to; on the pages without a map it is a `PageBar`. Put it in a `cardHead`: what scrolls under it blurs out.
struct JourneyHeader: View {
    let title: Text
    var onBack: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let onBack { RoundButton("chevron.backward", label: "Back", action: onBack) }
            title.font(.title2.bold())
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            CloseButton(label: "Close journey", action: onClose)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
}

extension View {
    /// A card with a head of its own in place of the navigation bar, that still goes back with a swipe from the edge.
    func ownHeader(swipesBack: Bool = true) -> some View {
        // (opened while the search of the list before it was on, the bar stays all the same, with its ‹ over the head)
        toolbar(.hidden, for: .navigationBar).navigationBarBackButtonHidden()
            .background { if swipesBack { SwipeBack().frame(
                width: 0,
                height: 0
            ).accessibilityHidden(true) } }
    }
}

/// UIKit turns the swipe off with the bar; this lets it begin wherever there is a screen to go back to.
private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Holder {
        Holder()
    }
    func updateUIViewController(_ holder: Holder, context: Context) {}

    final class Holder: UIViewController, UIGestureRecognizerDelegate {
        private weak var before: UIGestureRecognizerDelegate?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let swipe = navigationController?.interactivePopGestureRecognizer,
                  swipe.delegate !== self else { return }
            before = swipe.delegate
            swipe.delegate = self
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let swipe = navigationController?.interactivePopGestureRecognizer,
               swipe.delegate === self { swipe.delegate = before }
        }

        func gestureRecognizerShouldBegin(_ swipe: UIGestureRecognizer)
            -> Bool
        {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}
