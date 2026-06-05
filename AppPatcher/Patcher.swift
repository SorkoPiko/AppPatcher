import Foundation

func insertEveryNChars(_ string: String, char: String, n: Int) -> String {
    let characters = Array(string)
    var result: [String] = []
    
    for i in stride(from: 0, to: characters.count, by: n) {
        let end = min(i + n, characters.count)
        result.append(String(characters[i..<end]))
    }
    
    return result.joined(separator: char)
}

func runCodesign(_ args: [String], check: Bool = true) -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    task.arguments = args
    
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe
    
    do {
        try task.run()
        task.waitUntilExit()
        
        if check && task.terminationStatus != 0 {
            return false
        }
        return true
    } catch {
        return false
    }
}

func runXattr(path: String, check: Bool = true) -> String? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
    task.arguments = ["-cr", path]

    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe

    do {
        try task.run()
        task.waitUntilExit()
        if check && task.terminationStatus != 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)!
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    } catch {
        return "\(error)"
    }
}

func patch(appPath: String, plistName: String?, backup: Bool, zwnj: Bool, electron: Bool, logCallback: ((String) -> Void)? = nil) {
    let log = logCallback ?? { _ in }
    let fileManager = FileManager.default
    let path = URL(fileURLWithPath: appPath)

    guard path.startAccessingSecurityScopedResource() else { return }
    defer { path.stopAccessingSecurityScopedResource() }

    var newName = plistName ?? ""
    
    if backup {
        let timestamp = Int(Date().timeIntervalSince1970)
        let backupPath = path.deletingLastPathComponent().appendingPathComponent("\(path.deletingPathExtension().lastPathComponent)-\(timestamp).app")
        
        do {
            try fileManager.copyItem(at: path, to: backupPath)
            log("[INFO] App backup saved to \(backupPath.path)")
        } catch {
            log("[ERROR] Failed to create backup: \(error)")
        }
    }
    
    let mainPlistPath = path.appendingPathComponent("Contents/Info.plist")
    var mainPlistData: [String: Any] = [:]
    
    if fileManager.fileExists(atPath: mainPlistPath.path) {
        do {
            let plistData = try Data(contentsOf: mainPlistPath)
            if let plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] {
                mainPlistData = plist
            }
        } catch {
            log("[ERROR] Error reading main plist: \(error)")
        }
    }
    
    guard let oldName = mainPlistData["CFBundleExecutable"] as? String else {
        log("[ERROR] No executable in Info.plist")
        return
    }
    
    if newName.isEmpty {
        newName = oldName
    }
    
    var oldIdentifier = ""
    if let identifier = mainPlistData["CFBundleIdentifier"] as? String {
        oldIdentifier = identifier
    } else {
        log("[WARN] Bundle identifier couldn't be found")
    }
    
    let newIdentifier = "com.sorkopiko.\(newName)"
    
    log("[INFO] Renaming \(oldName) to \(newName)...")
    
    let macosPath = path.appendingPathComponent("Contents/MacOS")
    let oldExecPath = macosPath.appendingPathComponent(oldName)
    let newExecPath = macosPath.appendingPathComponent(newName)
    
    if fileManager.fileExists(atPath: oldExecPath.path) {
        do {
            try fileManager.moveItem(at: oldExecPath, to: newExecPath)
        } catch {
            log("[ERROR] Failed to rename executable: \(error)")
        }
    } else {
        log("[ERROR] Executable \(oldName) not found")
    }
    
    var finalPath = path
    
    if electron {
        let frameworksPath = path.appendingPathComponent("Contents/Frameworks")
        var helperSuffixes: [String] = []
        
        do {
            let frameworks = try fileManager.contentsOfDirectory(at: frameworksPath, includingPropertiesForKeys: nil)
            for framework in frameworks {
                let frameworkName = framework.deletingPathExtension().lastPathComponent
                if frameworkName.hasPrefix(oldName) {
                    let suffix = String(frameworkName.dropFirst(oldName.count))
                    helperSuffixes.append(suffix)
                }
            }
        } catch {
            log("[WARN] Could not list frameworks: \(error)")
        }
        
        let resourcePlistPath = path.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        var resourcePlist: [String: Any] = [:]
        
        if fileManager.fileExists(atPath: resourcePlistPath.path) {
            do {
                let plistData = try Data(contentsOf: resourcePlistPath)
                if let plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] {
                    resourcePlist = plist
                }
            } catch {
                log("[WARN] Could not read CodeResources: \(error)")
            }
        }
        
        for suffix in helperSuffixes {
            let oldHelperPath = frameworksPath.appendingPathComponent("\(oldName)\(suffix).app")
            let newHelperPath = frameworksPath.appendingPathComponent("\(newName)\(suffix).app")
            
            if fileManager.fileExists(atPath: oldHelperPath.path) {
                log("[INFO] Processing helper: \(oldHelperPath.lastPathComponent)")
                
                do {
                    try fileManager.moveItem(at: oldHelperPath, to: newHelperPath)
                } catch {
                    log("[ERROR] Failed to rename helper app: \(error)")
                    continue
                }
                
                let oldLocalPath = "Frameworks/\(oldName)\(suffix).app"
                let newLocalPath = "Frameworks/\(newName)\(suffix).app"
                
                if var files2 = resourcePlist["files2"] as? [String: Any] {
                    if let fileEntry = files2[oldLocalPath] {
                        files2[newLocalPath] = fileEntry
                        resourcePlist["files2"] = files2
                    }
                }
                
                let helperExecPath = newHelperPath.appendingPathComponent("Contents/MacOS/\(oldName)\(suffix)")
                let newHelperExecPath = newHelperPath.appendingPathComponent("Contents/MacOS/\(newName)\(suffix)")
                
                if fileManager.fileExists(atPath: helperExecPath.path) {
                    do {
                        try fileManager.moveItem(at: helperExecPath, to: newHelperExecPath)
                    } catch {
                        log("[ERROR] Failed to rename helper executable: \(error)")
                    }
                }
                
                let helperPlistPath = newHelperPath.appendingPathComponent("Contents/Info.plist")
                if fileManager.fileExists(atPath: helperPlistPath.path) {
                    do {
                        let helperPlistData = try Data(contentsOf: helperPlistPath)
                        if var helperPlist = try PropertyListSerialization.propertyList(from: helperPlistData, options: [], format: nil) as? [String: Any] {
                            
                            if helperPlist["CFBundleName"] != nil {
                                helperPlist["CFBundleName"] = "\(newName)\(suffix)"
                            }
                            if helperPlist["CFBundleExecutable"] != nil {
                                helperPlist["CFBundleExecutable"] = "\(newName)\(suffix)"
                            }
                            if var bundleId = helperPlist["CFBundleIdentifier"] as? String {
                                bundleId = bundleId.replacingOccurrences(of: oldIdentifier.lowercased(), with: newIdentifier.lowercased())
                                helperPlist["CFBundleIdentifier"] = bundleId
                            }
                            
                            let updatedPlistData = try PropertyListSerialization.data(fromPropertyList: helperPlist, format: .binary, options: 0)
                            try updatedPlistData.write(to: helperPlistPath)
                        }
                    } catch {
                        log("[ERROR] Error updating plist for \(helperPlistPath.path): \(error)")
                    }
                }
            }
        }
        
        do {
            let updatedResourceData = try PropertyListSerialization.data(fromPropertyList: resourcePlist, format: .binary, options: 0)
            try updatedResourceData.write(to: resourcePlistPath)
        } catch {
            log("[WARN] Could not write CodeResources: \(error)")
        }
    }
    
    do {
        if mainPlistData["CFBundleName"] != nil {
            mainPlistData["CFBundleName"] = newName
        }
        if mainPlistData["CFBundleExecutable"] != nil {
            mainPlistData["CFBundleExecutable"] = newName
        }
        if mainPlistData["CFBundleIdentifier"] != nil {
            mainPlistData["CFBundleIdentifier"] = newIdentifier
        }
        
        let updatedPlistData = try PropertyListSerialization.data(fromPropertyList: mainPlistData, format: .binary, options: 0)
        try updatedPlistData.write(to: mainPlistPath)
    } catch {
        log("[ERROR] Error updating main plist: \(error)")
    }
    
    if zwnj {
        let appName = path.deletingPathExtension().lastPathComponent
        let newAppName = insertEveryNChars(appName, char: "\u{200C}", n: 5)
        
        let newPathWithZwnj = path.deletingLastPathComponent().appendingPathComponent("\(newAppName).app")
        
        do {
            try fileManager.moveItem(at: path, to: newPathWithZwnj)
            finalPath = newPathWithZwnj
        } catch {
            log("[ERROR] Failed to apply ZWNJ: \(error)")
        }
    }
    
    log("[INFO] Renaming complete!")
    
    log("[INFO] Signing application...")
    
    let signSuccess = runCodesign(["-f", "-v", "-s", "-", finalPath.path]) ||
        runCodesign(["--force", "--deep", "--sign", "-", finalPath.path]) ||
        runCodesign(["-f", "-s", "-", "--timestamp=none", "--all-architectures", "--deep", finalPath.path])
    
    if !signSuccess {
        log("[WARN] Failed to sign application, clearing signature...")
        if !runCodesign(["--remove-signature", finalPath.path]) {
            log("[ERROR] Failed to clear signature")
        }
    }
    
    log("[INFO] Removing quarantine attributes...")
    clearXattrs(at: finalPath, log: log)
    
    log("[INFO] Application patched!")
}