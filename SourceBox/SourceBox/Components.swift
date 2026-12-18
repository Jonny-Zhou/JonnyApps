import SwiftUI

struct AppIconView: View {
    var iconURL: String?
    var name: String
    var tint: String?
    var size: CGFloat = 56
    var cornerRadius: CGFloat = 14

    var body: some View {
        Group {
            if let iconURL, let url = URL(string: iconURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var fallback: some View {
        ZStack {
            Color(hex: tint)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

struct SourceIconView: View {
    var iconURL: String?
    var name: String
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let iconURL, let url = URL(string: iconURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var fallback: some View {
        ZStack {
            Color.white.opacity(0.28)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

struct StatePillButton: View {
    var state: AppInstallState
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if case .downloading(let progress) = state {
                    HStack(spacing: 5) {
                        ProgressView(value: progress)
                            .progressViewStyle(.circular)
                            .scaleEffect(0.65)
                            .frame(width: 14, height: 14)
                        Text("\(Int(progress * 100))%")
                    }
                } else {
                    Text(state.buttonTitle)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(background, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!state.isActionable)
    }

    private var foreground: Color {
        state.isActionable ? Color(red: 0.0, green: 0.45, blue: 0.95) : Color.secondary
    }

    private var background: Color {
        state.isActionable
            ? Color(red: 0.88, green: 0.93, blue: 1.0)
            : Color.gray.opacity(0.14)
    }
}

struct BigActionButton: View {
    var title: String
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(enabled ? Color(red: 0.0, green: 0.45, blue: 0.95) : Color.gray, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct EmptyStateView: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .padding(.horizontal, 24)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
