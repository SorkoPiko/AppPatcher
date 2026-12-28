import XCTest
@testable import AppPatcher

final class PatcherTests: XCTestCase {
    private let fileManager = FileManager.default
    private var folder: URL!
    private var logs: [String] = []
    
    /// A tiny program that exits with 0, compiled once for all tests.
    private static let program: URL = {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AppPatcherTests-\(UUID().uuidString)")
        let source = base.appendingPathExtension("c")
        try! "int main(void) { return 0; }".write(to: source, atomically: true, encoding: .utf8)
        let result = run("/usr/bin/xcrun", ["clang", "-o", base.path, source.path])
        precondition(result == 0, "Could not compile the test program")
        return base
    }()
    
    override func setUpWithError() throws {
        folder = fileManager.temporaryDirectory.appendingPathComponent("AppPatcherTests-\(UUID().uuidString)")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        logs = []
    }
    
    override func tearDownWithError() throws {
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try fileManager.removeItem(at: folder)
    }
    
    // MARK: - Signing
    
    func testSignsAppWithUnsignedNestedCode() throws {
        let app = try makeApp()
        let plugin = app.appendingPathComponent("Contents/PlugIns/api.bundle")
        try makeBundle(at: plugin, executable: "libapi.dylib", identifier: "com.example.api")
        XCTAssertTrue(runCodesign(["--remove-signature", plugin.path]).success)
        XCTAssertFalse(runCodesign(["-f", "-s", "-", app.path]).success, "A plain sign should fail for this app")
        
        let patched = try XCTUnwrap(patchApp(app, name: "Renamed"))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(try launch(patched), 0)
    }
    
    func testFinderInfoDoesNotPreventSigning() throws {
        let app = try makeApp()
        let info = [UInt8](repeating: 0, count: 8) + [0x10] + [UInt8](repeating: 0, count: 23)
        for item in [app, app.appendingPathComponent("Contents/MacOS/Dummy")] {
            XCTAssertEqual(setxattr(item.path, "com.apple.FinderInfo", info, info.count, 0, 0), 0)
        }
        XCTAssertFalse(runCodesign(["--force", "--deep", "--sign", "-", app.path]).success, "Finder info should block signing")
        
        assertPatchedCleanly(try XCTUnwrap(patchApp(app)))
    }
    
    func testKeepsSignaturesStoredInExtendedAttributes() throws {
        let app = try makeApp()
        let plugins = app.appendingPathComponent("Contents/PlugIns")
        try fileManager.createDirectory(at: plugins, withIntermediateDirectories: true)
        try "text".write(to: plugins.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        
        assertPatchedCleanly(try XCTUnwrap(patchApp(app)))
    }
    
    func testFailedSigningIsReportedAndKeepsTheOldSignature() throws {
        let app = try makeApp()
        let save = app.appendingPathComponent("Saving/world.txt")
        try fileManager.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "save".write(to: save, atomically: true, encoding: .utf8)
        
        let patched = try XCTUnwrap(patchApp(app, name: "Renamed"))
        
        XCTAssertTrue(logged("[ERROR] Failed to sign application"))
        XCTAssertTrue(logged("[codesign]"))
        XCTAssertTrue(logged("next to Contents: Saving"))
        XCTAssertFalse(logged("[INFO] Application patched!"))
        XCTAssertEqual(try launch(patched), 0)
        XCTAssertEqual(try String(contentsOf: patched.appendingPathComponent("Saving/world.txt"), encoding: .utf8), "save")
    }
    
    func testNestedBundleThatCannotBeSignedAgain() throws {
        let app = try makeApp()
        let nested = app.appendingPathComponent("Contents/Frameworks/Nested.app")
        try makeBundle(at: nested, executable: "Nested", identifier: "com.example.nested")
        XCTAssertTrue(runCodesign(["-f", "-s", "-", nested.path]).success)
        try "save".write(to: nested.appendingPathComponent("save.dat"), atomically: true, encoding: .utf8)
        
        let patched = try XCTUnwrap(patchApp(app, name: "Renamed"))
        
        XCTAssertFalse(logged("[ERROR]"), logs.joined(separator: "\n"))
        XCTAssertEqual(logs.last, "[WARN] Application patched with warnings, see above")
        XCTAssertTrue(runCodesign(["-d", patched.path, "-v"]).output.contains("Identifier=com.sorkopiko.Renamed"))
        XCTAssertEqual(try launch(patched), 0)
    }
    
    func testFailedVerificationIsNotReportedAsSuccess() throws {
        let app = try makeApp()
        let resources = app.appendingPathComponent("Contents/Resources")
        try fileManager.createDirectory(at: resources, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(atPath: resources.appendingPathComponent("link").path, withDestinationPath: "/etc/hosts")
        
        XCTAssertNotNil(patchApp(app))
        XCTAssertTrue(logged("doesn't verify"), logs.joined(separator: "\n"))
        XCTAssertEqual(logs.last, "[WARN] Application patched with warnings, see above")
    }
    
    func testLargeCodesignOutputDoesNotHang() {
        let result = runCodesign(["-d", "-vvvvvv", "/usr/bin/vim", "/usr/bin/ssh", "/bin/zsh", "/bin/bash"])
        XCTAssertTrue(result.success)
        XCTAssertGreaterThan(result.output.utf8.count, 65536, "Has to be larger than a pipe buffer")
    }
    
    // MARK: - Renaming
    
    func testRenamesExecutableAndPlist() throws {
        let patched = try XCTUnwrap(patchApp(try makeApp(), name: "Renamed"))
        
        XCTAssertEqual(try contents(of: patched, "Contents/MacOS"), ["Renamed"])
        let plist = try readPlist(patched)
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "Renamed")
        XCTAssertEqual(plist["CFBundleName"] as? String, "Renamed")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.sorkopiko.Renamed")
    }
    
    func testKeepsNameWithoutOverride() throws {
        let patched = try XCTUnwrap(patchApp(try makeApp()))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(try contents(of: patched, "Contents/MacOS"), ["Dummy"])
        XCTAssertEqual(try readPlist(patched)["CFBundleIdentifier"] as? String, "com.sorkopiko.Dummy")
    }
    
    func testRenamesElectronHelpers() throws {
        let app = try makeApp()
        for suffix in [" Helper", " Helper (GPU)"] {
            try makeBundle(at: app.appendingPathComponent("Contents/Frameworks/Dummy\(suffix).app"), executable: "Dummy\(suffix)", identifier: "com.example.Dummy.helper")
        }
        
        let patched = try XCTUnwrap(patchApp(app, name: "Renamed", electron: true))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(try contents(of: patched, "Contents/Frameworks"), ["Renamed Helper (GPU).app", "Renamed Helper.app"])
        let helper = patched.appendingPathComponent("Contents/Frameworks/Renamed Helper.app")
        XCTAssertEqual(try contents(of: helper, "Contents/MacOS"), ["Renamed Helper"])
        let plist = try readPlist(helper)
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "Renamed Helper")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.sorkopiko.Renamed.helper")
    }
    
    func testElectronHelpersWithoutOverride() throws {
        let app = try makeApp()
        try makeBundle(at: app.appendingPathComponent("Contents/Frameworks/Dummy Helper.app"), executable: "Dummy Helper", identifier: "com.example.Dummy.helper")
        
        let patched = try XCTUnwrap(patchApp(app, electron: true))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(try readPlist(patched.appendingPathComponent("Contents/Frameworks/Dummy Helper.app"))["CFBundleIdentifier"] as? String, "com.sorkopiko.Dummy.helper")
    }
    
    func testElectronHelpersMissedByAnEarlierPatch() throws {
        let app = try makeApp()
        try makeBundle(at: app.appendingPathComponent("Contents/Frameworks/Dummy Helper (GPU).app"), executable: "Dummy Helper (GPU)", identifier: "com.example.Dummy.helper")
        let first = try XCTUnwrap(patchApp(app, name: "Renamed"))
        
        let second = try XCTUnwrap(patchApp(first, name: "Renamed", electron: true))
        
        assertPatchedCleanly(second)
        XCTAssertEqual(try contents(of: second, "Contents/Frameworks"), ["Renamed Helper (GPU).app"])
    }
    
    func testElectronHelperWithDifferentExecutableName() throws {
        let app = try makeApp()
        try makeBundle(at: app.appendingPathComponent("Contents/Frameworks/Dummy Helper.app"), executable: "Electron Helper", identifier: "com.example.Dummy.helper")
        
        let patched = try XCTUnwrap(patchApp(app, name: "Renamed", electron: true))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(try launch(patched.appendingPathComponent("Contents/Frameworks/Renamed Helper.app")), 0)
    }
    
    func testElectronWithoutHelpersWarns() throws {
        XCTAssertNotNil(patchApp(try makeApp(), electron: true))
        XCTAssertTrue(logged("[WARN] No Electron helpers found"))
    }
    
    // MARK: - ZWNJ
    
    func testZwnjIsNotAddedTwice() throws {
        let first = try XCTUnwrap(patchApp(try makeApp("DummyGame"), zwnj: true))
        XCTAssertEqual(scalars(first), scalars("Dummy\u{200C}Game.app"))
        
        let second = try XCTUnwrap(patchApp(first, zwnj: true))
        assertPatchedCleanly(second)
        XCTAssertEqual(scalars(second), scalars("Dummy\u{200C}Game.app"))
    }
    
    func testShortNameWithZwnj() throws {
        let app = try makeApp("Dummy")
        let patched = try XCTUnwrap(patchApp(app, zwnj: true))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(scalars(patched), scalars("Dummy.app"))
    }
    
    func testExistingPatchedCopyIsLeftAlone() throws {
        let patched = try XCTUnwrap(patchApp(try makeApp("DummyGame"), name: "First", zwnj: true))
        let app = try makeApp("DummyGame")
        
        try assertRefused(app, name: "Second", zwnj: true, error: "already exists")
        XCTAssertEqual(try contents(of: patched, "Contents/MacOS"), ["First"])
    }
    
    func testZwnjOnDiskThatIgnoresIt() throws {
        let image = folder.appendingPathComponent("disk.dmg").path
        let mount = folder.appendingPathComponent("disk")
        XCTAssertEqual(Self.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "10m", "-fs", "HFS+", "-volname", "AppPatcherTests", image]), 0)
        XCTAssertEqual(Self.run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image]), 0)
        defer { XCTAssertEqual(Self.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]), 0) }
        let app = try makeApp("disk/DummyGame")
        
        let patched = try XCTUnwrap(patchApp(app, name: "Renamed", zwnj: true), logs.joined(separator: "\n"))
        
        XCTAssertTrue(logged("ignores ZWNJs"))
        XCTAssertFalse(logged("[ERROR]"), logs.joined(separator: "\n"))
        XCTAssertTrue(runCodesign(["--verify", "--deep", "--strict", patched.path]).success)
    }
    
    // MARK: - Backup and invalid input
    
    func testLinkedAppGetsARealBackup() throws {
        let app = try makeApp()
        let link = folder.appendingPathComponent("Link.app")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: app)
        
        let patched = try XCTUnwrap(patchApp(link, name: "Renamed", backup: true))
        
        assertPatchedCleanly(patched)
        XCTAssertEqual(patched.lastPathComponent, "Dummy.app")
        let name = try XCTUnwrap(contents(of: folder, "").first { $0.hasPrefix("Dummy-") })
        XCTAssertEqual(try readPlist(folder.appendingPathComponent(name))["CFBundleIdentifier"] as? String, "com.example.Dummy")
    }
    
    func testBackupIsUnmodified() throws {
        let patched = try XCTUnwrap(patchApp(try makeApp(), name: "Renamed", backup: true))
        
        assertPatchedCleanly(patched)
        let backups = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("Dummy-") }
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(try readPlist(backup)["CFBundleIdentifier"] as? String, "com.example.Dummy")
        XCTAssertTrue(runCodesign(["--verify", "--deep", "--strict", backup.path]).success)
    }
    
    func testFailedBackupStopsThePatch() throws {
        let app = try makeApp()
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        try assertRefused(app, name: "Renamed", backup: true, error: "Failed to create backup")
    }
    
    func testTakenExecutableNameStopsThePatch() throws {
        let app = try makeApp()
        try fileManager.copyItem(at: Self.program, to: app.appendingPathComponent("Contents/MacOS/Taken"))
        try assertRefused(app, name: "Taken", error: "Failed to rename executable")
    }
    
    func testMissingExecutableStopsThePatch() throws {
        let app = try makeApp()
        try fileManager.removeItem(at: app.appendingPathComponent("Contents/MacOS/Dummy"))
        try assertRefused(app, name: "Renamed", backup: true, error: "Executable Dummy not found")
        XCTAssertEqual(try contents(of: folder, ""), ["Dummy.app"], "No backup should be made")
    }
    
    func testNameWithSlashIsRefused() throws {
        try assertRefused(try makeApp(), name: "../Renamed", error: "can't contain a slash")
    }
    
    func testMissingAppIsRefused() {
        XCTAssertNil(patchApp(folder.appendingPathComponent("Missing.app")))
        XCTAssertTrue(logged("doesn't exist"))
    }
    
    func testNonAppIsRefused() {
        XCTAssertNil(patchApp(folder))
        XCTAssertTrue(logged("is not an app"))
    }
    
    // MARK: - Helpers
    
    private func patchApp(_ app: URL, name: String? = nil, backup: Bool = false, zwnj: Bool = false, electron: Bool = false) -> URL? {
        logs = []
        return patch(appPath: app.path, plistName: name, backup: backup, zwnj: zwnj, electron: electron, logCallback: { self.logs.append($0) })
    }
    
    private func assertPatchedCleanly(_ app: URL, line: UInt = #line) {
        XCTAssertEqual(logs.last, "[INFO] Application patched!", logs.joined(separator: "\n"), line: line)
        XCTAssertFalse(logged("[ERROR]") || logged("[WARN]"), logs.joined(separator: "\n"), line: line)
        let result = runCodesign(["--verify", "--deep", "--strict", app.path])
        XCTAssertTrue(result.success, result.output, line: line)
    }
    
    /// Asserts that patching fails and leaves the app untouched.
    private func assertRefused(_ app: URL, name: String, backup: Bool = false, zwnj: Bool = false, error: String, line: UInt = #line) throws {
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let executables = try contents(of: app, "Contents/MacOS")
        
        XCTAssertNil(patchApp(app, name: name, backup: backup, zwnj: zwnj), line: line)
        
        XCTAssertTrue(logged(error), logs.joined(separator: "\n"), line: line)
        XCTAssertFalse(logged("[INFO] Application patched!"), line: line)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), plist, line: line)
        XCTAssertEqual(try contents(of: app, "Contents/MacOS"), executables, line: line)
    }
    
    private func logged(_ text: String) -> Bool {
        logs.contains { $0.contains(text) }
    }
    
    private func makeApp(_ name: String = "Dummy") throws -> URL {
        let app = folder.appendingPathComponent("\(name).app")
        try makeBundle(at: app, executable: "Dummy", identifier: "com.example.Dummy")
        XCTAssertTrue(runCodesign(["-f", "-s", "-", app.path]).success)
        return app
    }
    
    private func makeBundle(at url: URL, executable: String, identifier: String) throws {
        let macos = url.appendingPathComponent("Contents/MacOS")
        try fileManager.createDirectory(at: macos, withIntermediateDirectories: true)
        try fileManager.copyItem(at: Self.program, to: macos.appendingPathComponent(executable))
        let plist = [
            "CFBundleExecutable": executable,
            "CFBundleIdentifier": identifier,
            "CFBundleName": executable,
            "CFBundlePackageType": url.pathExtension == "app" ? "APPL" : "BNDL",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
    }
    
    private func readPlist(_ app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
    }
    
    private func contents(of url: URL, _ path: String) throws -> [String] {
        try fileManager.contentsOfDirectory(atPath: url.appendingPathComponent(path).path).sorted()
    }
    
    private func launch(_ app: URL) throws -> Int32 {
        let name = try XCTUnwrap(readPlist(app)["CFBundleExecutable"] as? String)
        return Self.run(app.appendingPathComponent("Contents/MacOS/\(name)").path, [])
    }
    
    // Swift strings can compare equal in surprising ways around ZWNJs, so compare the scalars
    private func scalars(_ url: URL) -> [UInt32] { scalars(url.lastPathComponent) }
    private func scalars(_ string: String) -> [UInt32] { string.unicodeScalars.map(\.value) }
    
    private static func run(_ path: String, _ arguments: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        do { try task.run() } catch { return -1 }
        task.waitUntilExit()
        return task.terminationStatus
    }
}
