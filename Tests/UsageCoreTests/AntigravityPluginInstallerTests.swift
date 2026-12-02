import Darwin
import Foundation
import XCTest
@testable import UsageCore

final class AntigravityPluginInstallerTests: XCTestCase {
    private func makeBundle(
        at root: URL,
        version: String,
        serverMarker: String = "console.log('server');",
        includeAppHTML: Bool = true
    ) throws {
        let fm = FileManager.default
        let distDir = root.appendingPathComponent("dist", isDirectory: true)
        let assetsDir = root.appendingPathComponent("assets", isDirectory: true)
        let skillsDir = root.appendingPathComponent("skills/usage-monitor", isDirectory: true)
        try fm.createDirectory(at: distDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)

        try "{\"name\":\"antigravity-usage-monitor\",\"version\":\"\(version)\"}\n"
            .write(to: root.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        try "{\"mcpServers\":{\"usage\":{\"command\":\"node\",\"args\":[\"${PLUGIN_ROOT}/dist/server.mjs\"]}}}\n"
            .write(to: root.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
        try serverMarker
            .write(to: distDir.appendingPathComponent("server.mjs"), atomically: true, encoding: .utf8)
        if includeAppHTML {
            try "<!doctype html><html><body>v\(version)</body></html>\n"
                .write(to: distDir.appendingPathComponent("app.html"), atomically: true, encoding: .utf8)
        }
        try "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>\n"
            .write(to: assetsDir.appendingPathComponent("logo.svg"), atomically: true, encoding: .utf8)
        try "# Skill v\(version)\n"
            .write(to: skillsDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    func testFreshInstallUpdatePermissionsAndCleanUninstall() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-plugin-inst-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let pluginsDir = tmp.appendingPathComponent(".gemini/config/plugins", isDirectory: true)
        let targetDir = pluginsDir.appendingPathComponent("antigravity-usage-monitor", isDirectory: true)
        let siblingPlugin = pluginsDir.appendingPathComponent("other-plugin", isDirectory: true)
        let bundleV1 = tmp.appendingPathComponent("bundle-v1", isDirectory: true)
        let bundleV2 = tmp.appendingPathComponent("bundle-v2", isDirectory: true)
        try makeBundle(at: bundleV1, version: "0.2.0", serverMarker: "// v0.2.0")
        try makeBundle(at: bundleV2, version: "0.2.1", serverMarker: "// v0.2.1")

        let installerV1 = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: bundleV1,
            nodeDetector: { true }
        )

        let before = installerV1.status()
        XCTAssertFalse(before.isInstalled)
        XCTAssertNil(before.installedVersion)
        XCTAssertEqual(before.bundledVersion, "0.2.0")
        XCTAssertTrue(before.isBundledAvailable)
        XCTAssertFalse(before.needsUpdate)
        XCTAssertTrue(before.nodeAvailable)
        XCTAssertEqual(before.installPath, targetDir.path)

        try installerV1.installOrUpdate()

        // Create a sibling plugin to ensure uninstall never touches unrelated directories.
        try fm.createDirectory(at: siblingPlugin, withIntermediateDirectories: true)
        try "keep".write(to: siblingPlugin.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)

        let afterV1 = installerV1.status()
        XCTAssertTrue(afterV1.isInstalled)
        XCTAssertEqual(afterV1.installedVersion, "0.2.0")
        XCTAssertFalse(afterV1.needsUpdate)

        let parentPerms = (try fm.attributesOfItem(atPath: pluginsDir.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let targetPerms = (try fm.attributesOfItem(atPath: targetDir.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let serverPerms = (try fm.attributesOfItem(atPath: targetDir.appendingPathComponent("dist/server.mjs").path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(parentPerms & 0o777, 0o700)
        XCTAssertEqual(targetPerms & 0o777, 0o700)
        XCTAssertEqual(serverPerms & 0o777, 0o600)

        // Upgrade to v0.2.1
        let installerV2 = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: bundleV2,
            nodeDetector: { false }
        )
        let pendingUpdate = installerV2.status()
        XCTAssertTrue(pendingUpdate.isInstalled)
        XCTAssertEqual(pendingUpdate.installedVersion, "0.2.0")
        XCTAssertEqual(pendingUpdate.bundledVersion, "0.2.1")
        XCTAssertTrue(pendingUpdate.needsUpdate)
        XCTAssertFalse(pendingUpdate.nodeAvailable)

        try installerV2.installOrUpdate()
        let afterV2 = installerV2.status()
        XCTAssertTrue(afterV2.isInstalled)
        XCTAssertEqual(afterV2.installedVersion, "0.2.1")
        XCTAssertFalse(afterV2.needsUpdate)
        let serverContent = try String(contentsOf: targetDir.appendingPathComponent("dist/server.mjs"), encoding: .utf8)
        XCTAssertEqual(serverContent, "// v0.2.1")

        // Ensure no leftover staging or backup folders remain
        let entries = try fm.contentsOfDirectory(atPath: pluginsDir.path)
        XCTAssertFalse(entries.contains(where: { $0.hasPrefix(".staging-") || $0.hasPrefix(".backup-") }))

        // Create plugin_data, plugin-data, and sibling plugin data to verify thorough yet scoped uninstall
        let pluginDataDir = tmp.appendingPathComponent(".gemini/antigravity/plugin_data/antigravity-usage-monitor", isDirectory: true)
        let cliDataDir = tmp.appendingPathComponent(".gemini/antigravity/plugin-data/antigravity-usage-monitor", isDirectory: true)
        let siblingDataDir = tmp.appendingPathComponent(".gemini/antigravity/plugin_data/other-plugin", isDirectory: true)
        try fm.createDirectory(at: pluginDataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cliDataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: siblingDataDir, withIntermediateDirectories: true)
        try "{}".write(to: pluginDataDir.appendingPathComponent("preferences.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: cliDataDir.appendingPathComponent("usage-monitor-ledger-v1.json"), atomically: true, encoding: .utf8)
        try "keep".write(to: siblingDataDir.appendingPathComponent("keep.json"), atomically: true, encoding: .utf8)

        // Uninstall must remove targetDir + own plugin_data/plugin-data and leave sibling plugin & sibling data untouched
        try installerV2.uninstall()
        XCTAssertFalse(installerV2.status().isInstalled)
        XCTAssertFalse(fm.fileExists(atPath: pluginDataDir.path))
        XCTAssertFalse(fm.fileExists(atPath: cliDataDir.path))
        XCTAssertTrue(fm.fileExists(atPath: siblingPlugin.appendingPathComponent("marker.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: siblingDataDir.appendingPathComponent("keep.json").path))
    }

    func testRejectsMissingBundledFilesAndSymlinkAttacks() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-plugin-sec-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let incompleteBundle = tmp.appendingPathComponent("incomplete", isDirectory: true)
        try makeBundle(at: incompleteBundle, version: "0.2.0", includeAppHTML: false)
        let validBundle = tmp.appendingPathComponent("valid", isDirectory: true)
        try makeBundle(at: validBundle, version: "0.2.0")

        let pluginsDir = tmp.appendingPathComponent("plugins", isDirectory: true)
        let targetDir = pluginsDir.appendingPathComponent("antigravity-usage-monitor", isDirectory: true)

        let incompleteInstaller = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: incompleteBundle,
            nodeDetector: { true }
        )
        XCTAssertFalse(incompleteInstaller.status().isBundledAvailable)
        XCTAssertThrowsError(try incompleteInstaller.installOrUpdate()) { error in
            XCTAssertEqual(error as? AntigravityPluginInstallerError, .invalidBundledPlugin(missingFile: "dist/app.html"))
        }

        // Symlinked plugins parent directory must be rejected
        let decoyDir = tmp.appendingPathComponent("decoy", isDirectory: true)
        try fm.createDirectory(at: decoyDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: pluginsDir, withDestinationURL: decoyDir)

        let symParentInstaller = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: validBundle,
            nodeDetector: { true }
        )
        XCTAssertThrowsError(try symParentInstaller.installOrUpdate()) { error in
            guard case .symlinkRejected = error as? AntigravityPluginInstallerError else {
                return XCTFail("Expected symlinkRejected, got \(error)")
            }
        }
        try fm.removeItem(at: pluginsDir)

        // Symlinked target directory must be rejected on both installOrUpdate and uninstall
        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: targetDir, withDestinationURL: decoyDir)

        XCTAssertThrowsError(try symParentInstaller.installOrUpdate()) { error in
            guard case .symlinkRejected = error as? AntigravityPluginInstallerError else {
                return XCTFail("Expected symlinkRejected on target install, got \(error)")
            }
        }
        XCTAssertThrowsError(try symParentInstaller.uninstall()) { error in
            guard case .symlinkRejected = error as? AntigravityPluginInstallerError else {
                return XCTFail("Expected symlinkRejected on target uninstall, got \(error)")
            }
        }
        XCTAssertTrue(fm.fileExists(atPath: decoyDir.path), "Decoy directory must never be deleted through symlink")
    }

    func testAtomicSwapRollsBackPreviousVersionOnStep2Failure() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-plugin-rb-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let pluginsDir = tmp.appendingPathComponent("plugins", isDirectory: true)
        let targetDir = pluginsDir.appendingPathComponent("antigravity-usage-monitor", isDirectory: true)
        let bundleV1 = tmp.appendingPathComponent("bundle-v1", isDirectory: true)
        let bundleV2 = tmp.appendingPathComponent("bundle-v2", isDirectory: true)
        try makeBundle(at: bundleV1, version: "0.2.0", serverMarker: "// intact-v1")
        try makeBundle(at: bundleV2, version: "0.3.0", serverMarker: "// failed-v2")

        let installerV1 = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: bundleV1,
            nodeDetector: { true }
        )
        try installerV1.installOrUpdate()

        // Inject a failure specifically on step 2 (renaming .staging-* -> targetDir)
        let failingV2 = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: bundleV2,
            nodeDetector: { true },
            renameOperation: { oldPath, newPath in
                if URL(fileURLWithPath: oldPath).lastPathComponent.hasPrefix(".staging-") {
                    errno = EIO
                    return -1
                }
                return Darwin.rename(oldPath, newPath)
            }
        )

        XCTAssertThrowsError(try failingV2.installOrUpdate())

        // Previous v0.2.0 must be completely restored and staging folder cleaned up
        let after = installerV1.status()
        XCTAssertTrue(after.isInstalled)
        XCTAssertEqual(after.installedVersion, "0.2.0")
        let serverText = try String(contentsOf: targetDir.appendingPathComponent("dist/server.mjs"), encoding: .utf8)
        XCTAssertEqual(serverText, "// intact-v1")
        let entries = try fm.contentsOfDirectory(atPath: pluginsDir.path)
        XCTAssertFalse(entries.contains(where: { $0.hasPrefix(".staging-") || $0.hasPrefix(".backup-") }))
    }

    func testLocateNodeBinaryFindsExecutableInCustomPATH() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-node-loc-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let fakeNode = tmp.appendingPathComponent("node")
        try "#!/bin/sh\necho v22.0.0\n".write(to: fakeNode, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeNode.path)

        let located = AntigravityPluginInstaller.locateNodeBinary(
            environmentPath: tmp.path,
            homeDirectory: tmp
        )
        XCTAssertEqual(located?.path, fakeNode.path)
    }

    func testLocateNodeSkipsEphemeralFnmMultishellsPrefersSemVerAndDetectsBrokenConfig() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("aum-node-fnm-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        // Deterministic locateNodeBinary test: skip ephemeral fnm_multishells, prefer v26 over v9, reject < 20
        let fakeHome = tmp.appendingPathComponent("fake-home", isDirectory: true)
        let fnmV9 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v9.11.2/installation/bin/node")
        let fnmV26 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v26.8.2/installation/bin/node")
        let ephemeralDir = fakeHome.appendingPathComponent(".local/state/fnm_multishells/88888_456/bin", isDirectory: true)
        let ephemeralNode = ephemeralDir.appendingPathComponent("node")
        try fm.createDirectory(at: fnmV9.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: fnmV26.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: ephemeralDir, withIntermediateDirectories: true)
        try "#!/bin/sh\necho v9.11.2\n".write(to: fnmV9, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho v26.8.2\n".write(to: fnmV26, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho v26.8.2\n".write(to: ephemeralNode, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fnmV9.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fnmV26.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ephemeralNode.path)

        let detected = AntigravityPluginInstaller.locateNodeBinary(
            environmentPath: ephemeralDir.path,
            homeDirectory: fakeHome,
            systemSearchPaths: []
        )
        XCTAssertEqual(detected?.path, fnmV26.path)

        let oldHome = tmp.appendingPathComponent("old-home", isDirectory: true)
        let oldNode = oldHome.appendingPathComponent(".nvm/versions/node/v18.20.4/bin/node")
        try fm.createDirectory(at: oldNode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho v18.20.4\n".write(to: oldNode, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldNode.path)
        XCTAssertNil(
            AntigravityPluginInstaller.locateNodeBinary(
                environmentPath: "",
                homeDirectory: oldHome,
                systemSearchPaths: []
            )
        )

        let fakeNode = tmp.appendingPathComponent("stable-bin/node")
        try fm.createDirectory(at: fakeNode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho v24.1.0\n".write(to: fakeNode, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeNode.path)

        let bundleV1 = tmp.appendingPathComponent("b1", isDirectory: true)
        let bundleV2 = tmp.appendingPathComponent("b2", isDirectory: true)
        try makeBundle(at: bundleV1, version: "0.3.0")
        try makeBundle(at: bundleV2, version: "0.3.1")
        let targetDir = tmp.appendingPathComponent("plugins/antigravity-usage-monitor", isDirectory: true)

        let inst1 = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: bundleV1,
            nodeDetector: { true },
            nodeLocator: { fakeNode },
            swapOperation: { a, b in Darwin.renamex_np(a, b, UInt32(RENAME_SWAP)) }
        )
        try inst1.installOrUpdate()
        let inst2 = AntigravityPluginInstaller(
            installDirectory: targetDir,
            bundledSourceDirectory: bundleV2,
            nodeDetector: { true },
            nodeLocator: { fakeNode },
            swapOperation: { a, b in Darwin.renamex_np(a, b, UInt32(RENAME_SWAP)) }
        )
        try inst2.installOrUpdate()

        let healthy = inst2.status()
        XCTAssertEqual(healthy.installedVersion, "0.3.1")
        XCTAssertEqual(healthy.configuredNodePath, fakeNode.path)
        XCTAssertFalse(healthy.configuredNodeBroken)
        let rawCfg = try String(contentsOf: targetDir.appendingPathComponent("mcp_config.json"), encoding: .utf8)
        XCTAssertFalse(rawCfg.contains("\\/"), "mcp_config.json must not escape forward slashes")

        // Removing the bound binary makes configuredNodeBroken = true
        try fm.removeItem(at: fakeNode)
        let broken = inst2.status()
        XCTAssertTrue(broken.configuredNodeBroken)
    }
}
