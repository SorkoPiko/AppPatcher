import SwiftUI

struct ToggleWithHelp: View {
    let label: String
    let helpText: String
    @Binding var isOn: Bool
    @State private var showHelp: Bool = false
    
    var body: some View {
        HStack {
            Toggle(label, isOn: $isOn)
            HelpPopup(text: helpText, image: Image(systemName: "questionmark.circle"))
        }
    }
}