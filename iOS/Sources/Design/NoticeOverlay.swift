import SwiftUI

struct NoticeOverlay: ViewModifier {
    @Binding var notice: AppNotice?

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let notice {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: symbol(for: notice.kind))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(tint(for: notice.kind))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(notice.title).font(.headline)
                        Text(notice.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark") { self.notice = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                }
                .padding(16)
                .keiraGlass(cornerRadius: 22, tint: tint(for: notice.kind).opacity(0.16), interactive: true)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: notice.id) {
                    try? await Task.sleep(for: .seconds(notice.kind == .error ? 8 : 5))
                    guard !Task.isCancelled else { return }
                    withAnimation(.snappy) { self.notice = nil }
                }
            }
        }
        .animation(.snappy, value: notice)
    }

    private func symbol(for kind: AppNotice.Kind) -> String {
        switch kind {
        case .success: "checkmark.circle.fill"
        case .information: "info.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    private func tint(for kind: AppNotice.Kind) -> Color {
        switch kind {
        case .success: KEIRATheme.auroraCyan
        case .information: KEIRATheme.motionViolet
        case .error: KEIRATheme.hearthCopper
        }
    }
}

extension View {
    func noticeOverlay(_ notice: Binding<AppNotice?>) -> some View {
        modifier(NoticeOverlay(notice: notice))
    }
}
