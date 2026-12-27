import Foundation

nonisolated func insertEveryNChars(_ string: String, char: String, n: Int) -> String {
    let characters = Array(string)
    var result: [String] = []
    
    for i in stride(from: 0, to: characters.count, by: n) {
        let end = min(i + n, characters.count)
        result.append(String(characters[i..<end]))
    }
    
    return result.joined(separator: char)
}

/// Runs codesign and returns whether it succeeded, along with everything it printed.
nonisolated func runCodesign(_ args: [String]) -> (success: Bool, output: String) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    task.arguments = args
    
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe
    
    do {
        try task.run()
        // Read before waiting, otherwise codesign blocks once the pipe buffer is full
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    } catch {
        return (false, "\(error)")
    }
}

nonisolated func logCodesignOutput(_ output: String, log: (String) -> Void) {
    for line in output.split(separator: "\n") {
        log("[codesign] \(line)")
    }
}

/// Patches the app and returns where it is afterwards, or nil if it was left unpatched.
nonisolated func patch(appPath: String, plistName: String?, backup: Bool, zwnj: Bool, electron: Bool, logCallback: ((String) -> Void)? = nil) -> URL? {
    let log = logCallback ?? { _ in }
    let fileManager = FileManager.default
    let path = URL(fileURLWithPath: appPath).standardizedFileURL
    var hadErrors = false
    
    // Check everything up front, so that a bad input never leaves a half-patched app
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: path.path, isDirectory: &isDirectory) else {
        log("[ERROR] \(path.path) doesn't exist. If it was patched before, its name now contains invisible characters, so select it with Browse")
        return nil
    }
    guard isDirectory.boolValue, path.pathExtension == "app" else {
        log("[ERROR] \(path.path) is not an app")
        return nil
    }
    
    let mainPlistPath = path.appendingPathComponent("Contents/Info.plist")
    var mainPlistData: [String: Any] = [:]
    
    do {
        let plistData = try Data(contentsOf: mainPlistPath)
        if let plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] {
            mainPlistData = plist
        }
    } catch {
        log("[ERROR] Error reading main plist: \(error)")
        return nil
    }
    
    guard let oldName = mainPlistData["CFBundleExecutable"] as? String else {
        log("[ERROR] No executable in Info.plist")
        return nil
    }
    
    let newName = plistName ?? oldName
    guard !newName.contains("/") else {
        log("[ERROR] The plist name can't contain a slash")
        return nil
    }
    
    let macosPath = path.appendingPathComponent("Contents/MacOS")
    let oldExecPath = macosPath.appendingPathComponent(oldName)
    let newExecPath = macosPath.appendingPathComponent(newName)
    
    guard fileManager.fileExists(atPath: oldExecPath.path) else {
        log("[ERROR] Executable \(oldName) not found")
        return nil
    }
    
    var finalPath = path
    if zwnj {
        // Drop any ZWNJs from an earlier patch, so they don't pile up
        let appName = String(String.UnicodeScalarView(
            path.deletingPathExtension().lastPathComponent.unicodeScalars.filter { $0 != "\u{200C}" }
        ))
        let newAppName = insertEveryNChars(appName, char: "\u{200C}", n: 5)
        finalPath = path.deletingLastPathComponent().appendingPathComponent("\(newAppName).app")
        
        if newAppName == appName {
            log("[INFO] \(appName) is too short for ZWNJ, keeping its file name")
        }
        if finalPath.path != path.path && fileManager.fileExists(atPath: finalPath.path) {
            log("[ERROR] A patched copy of \(appName) already exists in this folder (its name contains invisible characters). Move it somewhere else first, and check it for saves before deleting it, since some games store them inside the app")
            return nil
        }
    }
    
    var oldIdentifier = ""
    if let identifier = mainPlistData["CFBundleIdentifier"] as? String {
        oldIdentifier = identifier
    } else {
        log("[WARN] Bundle identifier couldn't be found")
    }
    
    let newIdentifier = "com.sorkopiko.\(newName)"
    
    if backup {
        let timestamp = Int(Date().timeIntervalSince1970)
        let backupPath = path.deletingLastPathComponent().appendingPathComponent("\(path.deletingPathExtension().lastPathComponent)-\(timestamp).app")
        
        do {
            try fileManager.copyItem(at: path, to: backupPath)
            log("[INFO] App backup saved to \(backupPath.path)")
        } catch {
            log("[ERROR] Failed to create backup, app not patched: \(error)")
            return nil
        }
    }
    
    if newName != oldName {
        log("[INFO] Renaming \(oldName) to \(newName)...")
        do {
            try fileManager.moveItem(at: oldExecPath, to: newExecPath)
        } catch {
            log("[ERROR] Failed to rename executable, app not patched: \(error)")
            return nil
        }
    }
    
    do {
        if mainPlistData["CFBundleName"] != nil {
            mainPlistData["CFBundleName"] = newName
        }
        mainPlistData["CFBundleExecutable"] = newName
        if mainPlistData["CFBundleIdentifier"] != nil {
            mainPlistData["CFBundleIdentifier"] = newIdentifier
        }
        
        let updatedPlistData = try PropertyListSerialization.data(fromPropertyList: mainPlistData, format: .binary, options: 0)
        try updatedPlistData.write(to: mainPlistPath)
    } catch {
        log("[ERROR] Error updating main plist, app not patched: \(error)")
        if newName != oldName {
            try? fileManager.moveItem(at: newExecPath, to: oldExecPath)
        }
        return nil
    }
    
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
        
        for suffix in helperSuffixes {
            let oldHelperPath = frameworksPath.appendingPathComponent("\(oldName)\(suffix).app")
            let newHelperPath = frameworksPath.appendingPathComponent("\(newName)\(suffix).app")
            
            if fileManager.fileExists(atPath: oldHelperPath.path) {
                log("[INFO] Processing helper: \(oldHelperPath.lastPathComponent)")
                
                if newName != oldName {
                    do {
                        try fileManager.moveItem(at: oldHelperPath, to: newHelperPath)
                    } catch {
                        log("[ERROR] Failed to rename helper app: \(error)")
                        hadErrors = true
                        continue
                    }
                }
                
                let helperExecPath = newHelperPath.appendingPathComponent("Contents/MacOS/\(oldName)\(suffix)")
                let newHelperExecPath = newHelperPath.appendingPathComponent("Contents/MacOS/\(newName)\(suffix)")
                
                if newName != oldName && fileManager.fileExists(atPath: helperExecPath.path) {
                    do {
                        try fileManager.moveItem(at: helperExecPath, to: newHelperExecPath)
                    } catch {
                        log("[ERROR] Failed to rename helper executable: \(error)")
                        hadErrors = true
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
                                bundleId = bundleId.replacingOccurrences(of: oldIdentifier, with: newIdentifier, options: [.caseInsensitive, .anchored])
                                helperPlist["CFBundleIdentifier"] = bundleId
                            }
                            
                            let updatedPlistData = try PropertyListSerialization.data(fromPropertyList: helperPlist, format: .binary, options: 0)
                            try updatedPlistData.write(to: helperPlistPath)
                        }
                    } catch {
                        log("[ERROR] Error updating plist for \(helperPlistPath.path): \(error)")
                        hadErrors = true
                    }
                }
            }
        }
    }
    
    if finalPath.path != path.path {
        do {
            try fileManager.moveItem(at: path, to: finalPath)
        } catch {
            log("[ERROR] Failed to apply ZWNJ: \(error)")
            hadErrors = true
            finalPath = path
        }
    }
    
    log("[INFO] Renaming complete!")
    
    // This has to happen before signing: codesign rejects Finder info and resource forks,
    // and it stores the signatures of nested non-binary files in extended attributes
    log("[INFO] Removing extended attributes...")
    clearXattrs(at: finalPath, log: log)
    
    log("[INFO] Signing application...")
    
    // Nested code has to be signed too: helpers were changed above, and some apps ship
    // with nested signatures that are already broken, which makes a plain sign fail
    var signResult = runCodesign(["--force", "--deep", "--sign", "-", finalPath.path])
    if !signResult.success {
        logCodesignOutput(signResult.output, log: log)
        log("[WARN] Failed to sign application, trying again for all architectures...")
        signResult = runCodesign(["-f", "-s", "-", "--timestamp=none", "--all-architectures", "--deep", finalPath.path])
    }
    
    if signResult.success {
        let verifyResult = runCodesign(["--verify", "--deep", "--strict", finalPath.path])
        if !verifyResult.success {
            logCodesignOutput(verifyResult.output, log: log)
            log("[WARN] Application was signed, but its signature doesn't verify, so it might not launch")
        }
    } else {
        // Keep the old signature, since Apple silicon never launches unsigned code
        logCodesignOutput(signResult.output, log: log)
        let extraItems = ((try? fileManager.contentsOfDirectory(atPath: finalPath.path)) ?? []).filter { $0 != "Contents" }
        if !extraItems.isEmpty {
            log("[INFO] Apps can't be signed with extra items next to Contents: \(extraItems.sorted().joined(separator: ", ")). These can be saves or mods, so back them up before moving them")
        }
        log("[ERROR] Failed to sign application, so it might not launch")
        hadErrors = true
    }
    
    log(hadErrors ? "[ERROR] Patching finished with errors, see above" : "[INFO] Application patched!")
    return finalPath
}
