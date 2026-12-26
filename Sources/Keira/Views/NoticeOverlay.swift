import SwiftUI

struct NoticeOverlay: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let notice: UserNotice?
  let dismiss: () -> Void
  var toolbarRoom: CGFloat = 0
  var roomWithoutTitle: CGFloat = 0

  var body: some View {
    NoticePlacement(room: toolbarRoom, roomWithoutTitle: roomWithoutTitle) {
      if let notice {
        NoticeToast(notice: notice, dismiss: dismiss)
          .id(notice.message)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
          .onAppear {
            AccessibilityNotification.Announcement(notice.message).post()
          }
      }
    }
    .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.18), value: notice)
  }
}

/// Try the centered toolbar gap first. Measure the same view again at the
/// normal width if it needs more than two lines or the toolbar is occupied.
private struct NoticePlacement: Layout {
  let room: CGFloat
  let roomWithoutTitle: CGFloat

  private func placement(_ proposal: ProposedViewSize, _ toast: LayoutSubview)
    -> (size: CGSize, top: CGFloat, proposal: ProposedViewSize)
  {
    let height = LibraryShellMetrics.unifiedToolbarHeight
    let width = min(proposal.width ?? 420, 420)
    for gap in [room, roomWithoutTitle] where gap > 0 {
      let compact = ProposedViewSize(width: min(gap, width), height: nil)
      let size = toast.sizeThatFits(compact)
      if size.width <= gap, size.height <= height - 8 {
        return (size, (height - size.height) / 2, compact)
      }
    }
    let normal = ProposedViewSize(width: width, height: nil)
    return (toast.sizeThatFits(normal), height + 12, normal)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let toast = subviews.first else { return .zero }
    let result = placement(proposal, toast)
    return CGSize(width: result.size.width, height: result.top + result.size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for toast in subviews {
      let result = placement(proposal, toast)
      toast.place(at: CGPoint(x: bounds.midX, y: bounds.minY + result.top),
                  anchor: .top, proposal: result.proposal)
    }
  }
}

/// Scanning and transient notices use the same glass, label and icon slot.
struct LibraryProgressNotice: View {
  let label: LocalizedStringKey

  var body: some View {
    HStack(spacing: 9) {
      ProgressView()
        .controlSize(.small)
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
      Text(label).font(.body.weight(.medium))
    }
    .modifier(NoticeSurface(persistent: false))
    .accessibilityElement(children: .combine)
    .allowsHitTesting(false)
  }
}

private struct NoticeSurface: ViewModifier {
  let persistent: Bool

  func body(content: Content) -> some View {
    content
      .padding(.leading, 13)
      .padding(.trailing, persistent ? 10 : 16)
      .padding(.vertical, persistent ? 12 : 5)
      .frame(minHeight: 38)
      .keiraGlassSurface(cornerRadius: persistent ? 16 : 19)
      .shadow(color: .black.opacity(0.14), radius: 9, y: 3)
  }
}

struct NoticeToast: View {
  let notice: UserNotice
  let dismiss: () -> Void

  private var persistent: Bool { notice.automaticDismissalDelay == nil }

  var body: some View {
    HStack(alignment: persistent ? .top : .center, spacing: 9) {
      Image(systemName: symbol)
        .font(.system(size: 17, weight: .medium))
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(tint)
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)

      if persistent {
        VStack(alignment: .leading, spacing: 3) {
          Text(notice.style == .warning ? "Warning" : "Error")
            .font(.headline)
            .frame(minHeight: 20)
          ViewThatFits(in: .vertical) {
            details.fixedSize(horizontal: false, vertical: true)
            ScrollView { details }.frame(height: 144)
          }
          .frame(maxHeight: 144)
          .fixedSize(horizontal: false, vertical: true)
        }

        Button(action: dismiss) {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 15))
            .symbolRenderingMode(.hierarchical)
            .frame(width: 22, height: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
        .accessibilityLabel("Dismiss notification")
      } else {
        Text(verbatim: notice.message)
          .font(.body.weight(.medium))
          .multilineTextAlignment(.center)
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .modifier(NoticeSurface(persistent: persistent))
    .frame(maxWidth: persistent ? 390 : nil)
    .allowsHitTesting(persistent)
  }

  private var details: some View {
    Text(verbatim: notice.message)
      .font(.callout)
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var symbol: String {
    switch notice.style {
    case .info: "info.circle.fill"
    case .success: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    case .error: "exclamationmark.circle.fill"
    }
  }

  private var tint: Color {
    switch notice.style {
    case .info: .accentColor
    case .success: .green
    case .warning: .orange
    case .error: .red
    }
  }
}
