import SwiftUI
import LinksortKit

/// Chakra `Input` look: 40pt, 1pt `gray.200` border, radius md, accent focus ring,
/// red border when invalid.
struct LSTextField: View {
    let placeholder: String
    @Binding var text: String
    var isSecure = false
    var isInvalid = false
    var mono = false
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType? = nil
    var autocapitalization: TextInputAutocapitalization = .sentences
    var submitLabel: SubmitLabel = .done
    var onSubmit: (() -> Void)? = nil
    var trailing: AnyView? = nil
    /// For a form that moves the focus from field to field.
    var focus: FocusState<Bool>.Binding? = nil

    @FocusState private var ownFocus: Bool
    private var focused: Bool { focus?.wrappedValue ?? ownFocus }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isSecure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .font(mono ? .lsMono : .lsBody)
            .foregroundStyle(Theme.Colors.gray800)
            .keyboardType(keyboard)
            .textContentType(contentType)
            .textInputAutocapitalization(autocapitalization)
            .autocorrectionDisabled(mono || keyboard == .emailAddress || keyboard == .URL)
            .submitLabel(submitLabel)
            .onSubmit { onSubmit?() }
            .focused(focus ?? $ownFocus)
            if let trailing { trailing }
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Layout.buttonHeight)
        .background(Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(isInvalid ? Theme.Colors.red800 : (focused ? Theme.Colors.accent : Theme.Colors.gray200), lineWidth: isInvalid || focused ? 2 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { (focus ?? $ownFocus).wrappedValue = true }
    }
}

/// Multiline Chakra `Textarea`.
struct LSTextArea: View {
    let placeholder: String
    @Binding var text: String
    var isInvalid = false
    var minHeight: CGFloat = 80

    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.lsBody)
                    .foregroundStyle(Theme.Colors.gray400)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            TextEditor(text: $text)
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .focused($focused)
        }
        .frame(minHeight: minHeight)
        .background(Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(isInvalid ? Theme.Colors.red800 : (focused ? Theme.Colors.accent : Theme.Colors.gray200), lineWidth: isInvalid || focused ? 2 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }
}

/// Chakra `FormControl` + `FormLabel` + `FormErrorMessage` + `FormHelperText`.
struct FormField<Content: View>: View {
    let label: String
    var isRequired = false
    var error: String? = nil
    var helper: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                Text(label)
                    .font(.lsBodyMedium)
                    .foregroundStyle(Theme.Colors.gray800)
                if isRequired {
                    Text("*").foregroundStyle(Theme.Colors.red800).font(.lsBodyMedium)
                }
            }
            content()
            if let error, !error.isEmpty {
                Text(error)
                    .font(.lsSm)
                    .foregroundStyle(Theme.Colors.red800)
                    .accessibilityIdentifier("field-error")
                    .accessibilityHint("Form error")
            } else if let helper {
                Text(helper)
                    .font(.lsSm)
                    .foregroundStyle(Theme.Colors.gray600)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// An error about the form as a whole, for above its submit button.
struct FormError: View {
    let text: String?

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.red800)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("form-error")
                .padding(.bottom, 16)
        }
    }
}

/// Chakra `Switch`.
struct LSSwitch: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .tint(Theme.Colors.brand500)
    }
}
