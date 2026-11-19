// iOS 15 support (iPhone XS on iOS 15.3.1): each helper uses the iOS 16 API when it exists and a
// UIKit or NavigationView fallback otherwise, so the iPad on iOS 16 keeps the same views.

import SwiftUI
import UIKit

/// NavigationStack on iOS 16, a stack-style NavigationView on iOS 15.
struct CompatStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack { content }
        } else {
            NavigationView { content }.navigationViewStyle(.stack)
        }
    }
}

/// Shadows SwiftUI's LabeledContent (iOS 16 only) for the uses in this app.
struct LabeledContent<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        if #available(iOS 16, *) {
            SwiftUI.LabeledContent { content } label: { Text(title) }
        } else {
            HStack {
                Text(title)
                Spacer()
                content.foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        }
    }
}

extension LabeledContent where Content == Text {
    init(_ title: String, value: String) {
        self.init(title) { Text(value) }
    }
}

/// ShareLink on iOS 16, a button opening the share sheet on iOS 15.
struct ShareButton<Label: View>: View {
    let url: URL
    @ViewBuilder var label: Label

    var body: some View {
        if #available(iOS 16, *) {
            ShareLink(item: url) { label }
        } else {
            Button { UIKitPresenter.share(url) } label: { label }
        }
    }
}

/// A text field that grows to `lines` on iOS 16; a one-line field on iOS 15.
struct GrowingTextField: View {
    let title: String
    @Binding var text: String
    let lines: ClosedRange<Int>

    var body: some View {
        if #available(iOS 16, *) {
            TextField(title, text: $text, axis: .vertical).lineLimit(lines)
        } else {
            TextField(title, text: $text)
        }
    }
}

extension View {
    /// navigationDestination(isPresented:) on iOS 16, a hidden NavigationLink on iOS 15.
    func compatDestination<D: View>(isPresented: Binding<Bool>, @ViewBuilder destination: @escaping () -> D) -> some View {
        modifier(CompatDestination(isPresented: isPresented, destination: destination))
    }

    func compatDismissKeyboardInteractively() -> some View {
        modifier(DismissKeyboardInteractively())
    }

    /// An alert with one text field. iOS 15 shows no text field in a SwiftUI alert, so it uses
    /// UIAlertController there.
    func textFieldAlert(_ title: String, isPresented: Binding<Bool>, text: Binding<String>, placeholder: String,
                        confirm: String, plainText: Bool = false,
                        onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void = {}) -> some View {
        modifier(TextFieldAlert(title: title, isPresented: isPresented, text: text, placeholder: placeholder,
                                confirm: confirm, plainText: plainText, onConfirm: onConfirm, onCancel: onCancel))
    }
}

private struct CompatDestination<D: View>: ViewModifier {
    @Binding var isPresented: Bool
    let destination: () -> D

    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.navigationDestination(isPresented: $isPresented, destination: destination)
        } else {
            content.background(
                NavigationLink(isActive: $isPresented, destination: destination) { EmptyView() }.hidden()
            )
        }
    }
}

private struct DismissKeyboardInteractively: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.scrollDismissesKeyboard(.interactively)
        } else {
            content
        }
    }
}

private struct TextFieldAlert: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String
    let confirm: String
    let plainText: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.alert(title, isPresented: $isPresented) {
                TextField(placeholder, text: $text)
                    .textInputAutocapitalization(plainText ? .never : .sentences)
                    .autocorrectionDisabled(plainText)
                Button(confirm, action: onConfirm)
                Button("Annuler", role: .cancel, action: onCancel)
            }
        } else {
            content
                .onChange(of: isPresented) { if $0 { present() } }
                .onAppear { if isPresented { present() } }
        }
    }

    private func present() {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = placeholder
            field.text = text
            if plainText {
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
        }
        let text = $text, shown = $isPresented
        alert.addAction(UIAlertAction(title: "Annuler", style: .cancel) { _ in
            onCancel()
            shown.wrappedValue = false
        })
        alert.addAction(UIAlertAction(title: confirm, style: .default) { [weak alert] _ in
            text.wrappedValue = alert?.textFields?.first?.text ?? ""
            onConfirm()
            shown.wrappedValue = false
        })
        UIKitPresenter.present(alert)
    }
}

enum UIKitPresenter {
    static func present(_ controller: UIViewController) {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }
            .first
        guard var top = window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }

    static func share(_ url: URL) {
        present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
    }
}

extension View {
    /// Icon only on iPhone, title and icon on iPad.
    @ViewBuilder func iconOnly(_ on: Bool) -> some View {
        if on { labelStyle(.iconOnly) } else { labelStyle(.titleAndIcon) }
    }
}

/// A VStack (leading) on iPhone, an HStack (bottom) on iPad.
struct AdaptiveStack<Content: View>: View {
    let vertical: Bool
    let spacing: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        if vertical {
            VStack(alignment: .leading, spacing: spacing) { content }
        } else {
            HStack(alignment: .bottom, spacing: spacing) { content }
        }
    }
}
