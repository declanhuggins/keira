import SwiftUI

struct EditorModePicker: View {
    @Binding var interactive: Bool

    var body: some View {
        Picker("Canvas Mode", selection: $interactive) {
            Text("Edit").tag(false)
            Text("Interactive").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
        .help("Edit layers or test pointer interaction inside this preview")
    }
}
