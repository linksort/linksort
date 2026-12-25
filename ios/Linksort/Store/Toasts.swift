import SwiftUI
import LinksortKit

struct Toast: Identifiable, Equatable {
    enum Status { case success, error, info }
    let id = UUID()
    let title: String
    var description: String? = nil
    var status: Status = .success
}

/// Chakra `useToast()` equivalent.
@MainActor
@Observable
final class ToastCenter {
    private(set) var toasts: [Toast] = []
    private var dismissTasks: [UUID: Task<Void, Never>] = [:]

    func show(_ title: String, description: String? = nil, status: Toast.Status = .success, duration: TimeInterval = 4) {
        let toast = Toast(title: title, description: description, status: status)
        withAnimation(.spring(duration: 0.3)) {
            toasts.append(toast)
            if toasts.count > 3 { toasts.removeFirst() }
        }
        dismissTasks[toast.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.dismiss(toast.id)
        }
    }

    func success(_ title: String) { show(title, status: .success) }

    func error(_ title: String, description: String? = nil) { show(title, description: description, status: .error, duration: 6) }

    /// Says what failed, and why.
    func error(_ title: String, because error: Error) {
        if (error as? APIError) == .cancelled { return }
        self.error(title, description: (error as? APIError)?.message ?? error.localizedDescription)
    }

    func error(_ error: Error) {
        if let api = error as? APIError {
            if api == .cancelled { return }
            show(api.message, status: .error, duration: 6)
        } else {
            show(error.localizedDescription, status: .error, duration: 6)
        }
    }

    func dismiss(_ id: UUID) {
        dismissTasks[id]?.cancel()
        dismissTasks[id] = nil
        withAnimation(.easeOut(duration: 0.2)) {
            toasts.removeAll { $0.id == id }
        }
    }
}

/// Renders toasts at the bottom of the screen (Chakra's default placement).
struct ToastOverlay: View {
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        VStack(spacing: 8) {
            ForEach(toasts.toasts) { toast in
                ToastView(toast: toast) { toasts.dismiss(toast.id) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(!toasts.toasts.isEmpty)
    }
}

struct ToastView: View {
    let toast: Toast
    let onClose: () -> Void

    private var background: Color {
        switch toast.status {
        case .success: return Theme.Colors.brand500
        case .error: return Theme.Colors.red800
        case .info: return Theme.Colors.gray800
        }
    }

    private var icon: String {
        switch toast.status {
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 18))
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title).font(.lsBodySemibold)
                if let d = toast.description { Text(d).font(.lsSm) }
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: 560)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        .onTapGesture(perform: onClose)
        .accessibilityElement(children: .combine)
    }
}
