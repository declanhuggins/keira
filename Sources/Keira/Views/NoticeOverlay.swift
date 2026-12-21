import SwiftUI

struct NoticeOverlay: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let notice: UserNotice?
  let dismiss: () -> Void
  var toolbarRoom: CGFloat = 0

  var body: some View {
    ZStack {
      if let notice {
        NoticeToast(notice: notice, dismiss: dismiss, toolbarRoom: toolbarRoom)
          .id(notice.message)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
          .onAppear {
            AccessibilityNotification.Announcement(notice.message).post()
          }
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, LibraryShellMetrics.unifiedToolbarHeight + 12)
    .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.18), value: notice)
  }
}

struct NoticeToast: View {
  let notice: UserNotice
  let dismiss: () -> Void
  var toolbarRoom: CGFloat = 0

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
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.leading, 13)
    .padding(.trailing, persistent ? 10 : 16)
    .padding(.vertical, persistent ? 12 : 9)
    .keiraGlassSurface(cornerRadius: persistent ? 16 : 19)
    .shadow(color: .black.opacity(0.14), radius: 9, y: 3)
    // Measure the actual glass before the outer width cap. Moving the same
    // toast keeps its dismissal timer and accessibility announcement intact.
    .visualEffect { content, geometry in
      content.offset(y: Self.toolbarOffset(size: geometry.size, room: toolbarRoom))
    }
    // Constrain the proposal outside the glass so a short message hugs its text.
    .frame(maxWidth: persistent ? 390 : 420)
    .allowsHitTesting(persistent)
  }

  nonisolated static func toolbarOffset(size: CGSize, room: CGFloat) -> CGFloat {
    let height = LibraryShellMetrics.unifiedToolbarHeight
    guard size.width <= room, size.height <= height - 8 else { return 0 }
    return (height - size.height) / 2 - (height + 12)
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
