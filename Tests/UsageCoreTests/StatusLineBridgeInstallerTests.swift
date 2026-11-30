import Foundation
import XCTest
@testable import UsageCore

final class StatusLineBridgeInstallerTests: XCTestCase {
    func testDirectInstallAndUninstall() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-bridge-direct-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        try "{\"verbosity\": \"medium\"}\n".write(to: settingsURL, atomically: true, encoding: .utf8)

        let installer = StatusLineBridgeInstaller(cliConfigDirectory: tempDir)
        XCTAssertEqual(installer.status(), .notInstalled(existingCommand: nil))

        let installed = try installer.install()
        XCTAssertEqual(installed, .installedDirect)
        XCTAssertEqual(installer.status(), .installedDirect)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installer.backupSettingsURL.path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installer.bridgeScriptURL.path))

        // Run the generated bridge script with sample stdin JSON and verify atomic snapshot write
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [installer.bridgeScriptURL.path]
        let inputPipe = Pipe()
        process.standardInput = inputPipe
        try process.run()
        let samplePayload = "{\"plan_tier\":\"Pro\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.9}}}"
        inputPipe.fileHandleForWriting.write(Data(samplePayload.utf8))
        try inputPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let snapshot = QuotaEvaluator().loadSnapshot(from: installer.snapshotURL)
        XCTAssertEqual(snapshot?.planTier, "Pro")
        XCTAssertEqual(snapshot?.quota?["gemini-weekly"]?.remainingFraction, 0.9)

        // Uninstall restores settings without losing unrelated keys
        try installer.uninstall()
        XCTAssertEqual(installer.status(), .notInstalled(existingCommand: nil))
        let restoredData = try Data(contentsOf: settingsURL)
        let restoredJSON = try JSONSerialization.jsonObject(with: restoredData) as? [String: Any]
        XCTAssertEqual(restoredJSON?["verbosity"] as? String, "medium")
        XCTAssertNil(restoredJSON?["statusLine"])
    }

    func testChainsExistingCustomScriptAndRestores() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-bridge-chain-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let customScript = tempDir.appendingPathComponent("my-custom.sh")
        try "#!/bin/sh\ncat >/dev/null\necho 'CUSTOM_STATUS_OK'\n".write(to: customScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customScript.path)

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let initialSettings: [String: Any] = [
            "statusLine": [
                "type": "command",
                "command": customScript.path,
                "padding": 1,
                "stack_with_default": false,
            ]
        ]
        let initialData = try JSONSerialization.data(withJSONObject: initialSettings, options: [.prettyPrinted])
        try initialData.write(to: settingsURL)

        let installer = StatusLineBridgeInstaller(cliConfigDirectory: tempDir)
        let installed = try installer.install()
        XCTAssertEqual(installed, .installedChained(originalCommand: customScript.path))

        // Execute bridge script and verify both snapshot creation AND original stdout forwarding
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [installer.bridgeScriptURL.path]
        let inPipe = Pipe()
        let outPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        try process.run()
        inPipe.fileHandleForWriting.write(Data("{\"email\":\"test@example.com\"}".utf8))
        try inPipe.fileHandleForWriting.close()
        process.waitUntilExit()

        let output = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(output, "CUSTOM_STATUS_OK")
        XCTAssertEqual(QuotaEvaluator().loadSnapshot(from: installer.snapshotURL)?.email, "test@example.com")

        // Uninstall restores the exact original statusLine config
        try installer.uninstall()
        let restoredData = try Data(contentsOf: settingsURL)
        let restoredJSON = try JSONSerialization.jsonObject(with: restoredData) as? [String: Any]
        let restoredStatusLine = restoredJSON?["statusLine"] as? [String: Any]
        XCTAssertEqual(restoredStatusLine?["command"] as? String, customScript.path)
        XCTAssertEqual(restoredStatusLine?["padding"] as? Int, 1)
        XCTAssertEqual(restoredStatusLine?["stack_with_default"] as? Bool, false)
    }

    func testPreservesOriginalBackupPermissionsUnknownKeysAndRejectsSymlinks() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("agy-bridge-hardened-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let originalSettings: [String: Any] = [
            "theme": "dark",
            "statusLine": [
                "type": "command",
                "command": "/usr/local/bin/custom-sl",
                "padding": 2,
                "customExtraFlag": "keep-me",
            ],
        ]
        let originalData = try JSONSerialization.data(withJSONObject: originalSettings, options: [.prettyPrinted, .sortedKeys])
        try originalData.write(to: settingsURL)

        let installer = StatusLineBridgeInstaller(cliConfigDirectory: tempDir)
        let first = try installer.install()
        XCTAssertEqual(first, .installedChained(originalCommand: "/usr/local/bin/custom-sl"))

        let bakFirstContent = try Data(contentsOf: installer.backupSettingsURL)
        XCTAssertEqual(bakFirstContent, originalData)

        // Check strict file permissions (0600 for json/bak/meta, 0700 for script)
        for privateURL in [installer.settingsURL, installer.backupSettingsURL, installer.metadataURL] {
            let attrs = try fm.attributesOfItem(atPath: privateURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            XCTAssertEqual(perms & 0o777, 0o600, "Expected 0600 on \(privateURL.lastPathComponent)")
        }
        let scriptAttrs = try fm.attributesOfItem(atPath: installer.bridgeScriptURL.path)
        let scriptPerms = (scriptAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(scriptPerms & 0o777, 0o700)

        // Re-install must NOT overwrite the original .bak file
        let second = try installer.install()
        XCTAssertEqual(second, .installedChained(originalCommand: "/usr/local/bin/custom-sl"))
        let bakSecondContent = try Data(contentsOf: installer.backupSettingsURL)
        XCTAssertEqual(bakSecondContent, originalData)

        // Uninstall must restore unknown statusLine keys as well
        try installer.uninstall()
        let restoredJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        let restoredSL = restoredJSON?["statusLine"] as? [String: Any]
        XCTAssertEqual(restoredSL?["customExtraFlag"] as? String, "keep-me")
        XCTAssertEqual(restoredSL?["command"] as? String, "/usr/local/bin/custom-sl")

        // Symlink protection: refuse to install if settings.json or .bak is a symlink
        let symlinkDir = tempDir.appendingPathComponent("sym-test", isDirectory: true)
        try fm.createDirectory(at: symlinkDir, withIntermediateDirectories: true)
        let realTarget = tempDir.appendingPathComponent("real-target.json")
        try "{}".write(to: realTarget, atomically: true, encoding: .utf8)
        let symInstaller = StatusLineBridgeInstaller(cliConfigDirectory: symlinkDir)
        try fm.createSymbolicLink(at: symInstaller.settingsURL, withDestinationURL: realTarget)
        XCTAssertThrowsError(try symInstaller.install())
    }
}
