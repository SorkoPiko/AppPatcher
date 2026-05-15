import SwiftUI
import UniformTypeIdentifiers

struct FileInputField: View {
    @Binding var filePath: String
    @State private var showPicker = false

    var body: some View {
        HStack {
            TextField("File path...", text: $filePath)
                .textFieldStyle(.roundedBorder)

            Button("Browse…") {
                showPicker = true
            }
        }
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.item]
        ) { result in
            if let url = try? result.get() {
                filePath = url.path
            }
        }
    }
}
