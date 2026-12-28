import Foundation

nonisolated func clearXattrs(at url: URL, log: (String) -> Void) {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) else { return }
    
    var paths = [url.path]
    for case let fileURL as URL in enumerator {
        paths.append(fileURL.path)
    }
    
    for path in paths {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { continue }
        
        var buf = [CChar](repeating: 0, count: size)
        listxattr(path, &buf, size, XATTR_NOFOLLOW)
        
        var i = 0
        while i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            if i > start {
                let name = String(cString: Array(buf[start...i]))
                // macOS manages com.apple.provenance and com.apple.macl itself and codesign accepts them
                if removexattr(path, name, XATTR_NOFOLLOW) != 0 && name != "com.apple.provenance" && name != "com.apple.macl" {
                    log("[WARN] Could not remove \(name) from \(path): \(String(cString: strerror(errno)))")
                }
            }
            i += 1
        }
    }
}
