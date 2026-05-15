import SwiftUI

struct HelpPopup<ImageView: View>: View {
    let text: String
    let image: ImageView
    @State private var showHelp: Bool = false
    
    var body: some View {
        Button(action: { showHelp.toggle() }) {
            image
                .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showHelp) {
            Text(text)
                .padding()
        }
    }
}
