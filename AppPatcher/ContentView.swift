import SwiftUI

let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"

struct ContentView: View {
    @State private var path: String = ""
    @State private var name: String = ""
    
    @State private var backup: Bool = true
    @State private var zwnj: Bool = true
    @State private var electron: Bool = false
    @State private var logs: [String] = []
    @State private var isPatching: Bool = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    FileInputField(filePath: $path)
                    TextField("Plist Name Override", text: $name)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 12) {
                    ToggleWithHelp(
                        label: "Backup",
                        helpText: "Create a backup of the original file before patching",
                        isOn: $backup
                    )
                    ToggleWithHelp(
                        label: "ZWNJ",
                        helpText: "Add invisible characters to the file name to prevent identification",
                        isOn: $zwnj
                    )
                    ToggleWithHelp(
                        label: "Electron",
                        helpText: "Patch an Electron-based app instead of a native one",
                        isOn: $electron
                    )
                }
                Spacer()
            }
            .disabled(isPatching)
            
            HStack(spacing: 12) {
                Button("Patch", action: patch)
                    .disabled(isPatching)
                Button("Clear Logs", action: { logs.removeAll() })
            }
            
            VStack(alignment: .leading, spacing: 8) {
                Text("Logs")
                    .font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(logs.indices, id: \.self) { index in
                            Text(logs[index])
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 200)
                .border(Color.gray.opacity(0.3))
            }

            HStack(spacing: 12) {
                Text("Made by SorkoPiko")
                HelpPopup(text: "sorkopiko", image:
                    Image("Discord")
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: ContentMode.fill)
                        .foregroundColor(.secondary)
                        .frame(width: 16, height: 16)
                )
            }

            Text("Version \(version) (Build \(buildNumber))")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: 600)
        .padding()
    }
    
    private func patch() {
        guard !path.isEmpty else {
            logs.append("[ERROR] No app path specified")
            return
        }
        
        isPatching = true
        logs.removeAll()
        logs.append("[INFO] Starting patch...")
        
        DispatchQueue.global(qos: .userInitiated).async {
            let logCallback: (String) -> Void = { message in
                DispatchQueue.main.async {
                    logs.append(message)
                }
            }
            
            let patchedApp = AppPatcher.patch(
                appPath: path,
                plistName: name.isEmpty ? nil : name,
                backup: backup,
                zwnj: zwnj,
                electron: electron,
                logCallback: logCallback
            )
            
            DispatchQueue.main.async {
                // ZWNJ renames the app, so the old path would no longer exist
                if let patchedApp = patchedApp {
                    path = patchedApp.path
                }
                isPatching = false
            }
        }
    }
}

#Preview {
    ContentView()
}
