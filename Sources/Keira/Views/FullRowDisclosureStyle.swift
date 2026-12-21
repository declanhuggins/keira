import SwiftUI

/// Keep only the header tappable. Controls inside an open section handle
/// their own clicks, even when the disclosure is embedded in a grouped Form.
struct FullRowDisclosureStyle: DisclosureGroupStyle {
  var trailingChevron = false

  func makeBody(configuration: Configuration) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      DisclosureRowButton(isExpanded: configuration.$isExpanded, trailingChevron: trailingChevron) {
        configuration.label
        if trailingChevron { Spacer(minLength: 0) }
      }
      if configuration.isExpanded {
        configuration.content
      }
    }
  }
}

struct DisclosureRowButton<Label: View>: View {
  @Binding var isExpanded: Bool
  var trailingChevron = false
  @ViewBuilder let label: Label
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var chevron: some View {
    Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
      .font(.caption.weight(.semibold))
      .frame(width: 12, height: 14)
      .foregroundStyle(.secondary)
      .accessibilityHidden(true)
  }

  var body: some View {
    Button {
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
        isExpanded.toggle()
      }
    } label: {
      HStack(spacing: 7) {
        if !trailingChevron { chevron }
        label
        if trailingChevron { chevron }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
  }
}
