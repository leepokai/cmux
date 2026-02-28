import SwiftUI
import WebKit

struct EditorPanelView: View {
    @ObservedObject var panel: EditorPanel
    let isFocused: Bool
    @State private var focusFlashOpacity: Double = 0.0
    @State private var focusFlashAnimationGeneration: Int = 0

    var body: some View {
        EditorWebViewRepresentable(panel: panel)
            .overlay {
                RoundedRectangle(cornerRadius: FocusFlashPattern.ringCornerRadius)
                    .stroke(cmuxAccentColor().opacity(focusFlashOpacity), lineWidth: 3)
                    .shadow(color: cmuxAccentColor().opacity(focusFlashOpacity * 0.35), radius: 10)
                    .padding(FocusFlashPattern.ringInset)
                    .allowsHitTesting(false)
            }
            .onChange(of: panel.focusFlashToken) { _ in
                triggerFocusFlashAnimation()
            }
    }

    private func triggerFocusFlashAnimation() {
        focusFlashAnimationGeneration &+= 1
        let generation = focusFlashAnimationGeneration
        focusFlashOpacity = 0

        for segment in FocusFlashPattern.segments {
            let curve: Animation = segment.curve == .easeIn ? .easeIn(duration: segment.duration) : .easeOut(duration: segment.duration)
            withAnimation(curve.delay(segment.delay)) {
                if focusFlashAnimationGeneration == generation {
                    focusFlashOpacity = segment.targetOpacity
                }
            }
        }
    }
}

struct EditorWebViewRepresentable: NSViewRepresentable {
    let panel: EditorPanel

    func makeNSView(context: Context) -> WKWebView {
        let webView = panel.webView
        webView.translatesAutoresizingMaskIntoConstraints = false
        panel.loadEditorHTML()
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
