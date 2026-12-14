import Foundation
import Testing
@testable import PasteMeCore

@Suite final class SettingsTests {
    let suiteName = "PasteMeTests.Settings.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func showDuringScreenSharingIsOffByDefault() {
        #expect(Settings(defaults: defaults).showDuringScreenSharing == false)
    }

    @Test func showDuringScreenSharingPersists() {
        Settings(defaults: defaults).showDuringScreenSharing = true
        // 新建一个实例，模拟重启应用后再读取。
        #expect(Settings(defaults: defaults).showDuringScreenSharing == true)

        Settings(defaults: defaults).showDuringScreenSharing = false
        #expect(Settings(defaults: defaults).showDuringScreenSharing == false)
    }

    /// #91：默认用 Liquid Glass；#86：默认不自动安装。
    @Test func glassIsOnAndAutoInstallOffByDefaultAndBothPersist() {
        #expect(Settings(defaults: defaults).usesLiquidGlass == true)
        #expect(Settings(defaults: defaults).installsUpdatesAutomatically == false)
        #expect(Settings(defaults: defaults).refusedAutoInstallVersions.isEmpty)
        #expect(Settings(defaults: defaults).updatedFromVersion == nil)
        #expect(Settings(defaults: defaults).refusalWarningVersion == nil)
        #expect(Settings(defaults: defaults).refusalWarningReason == nil)
        Settings(defaults: defaults).refusalWarningVersion = "0.4.1"
        Settings(defaults: defaults).refusalWarningReason = "版本不对"
        #expect(Settings(defaults: defaults).refusalWarningVersion == "0.4.1")
        #expect(Settings(defaults: defaults).refusalWarningReason == "版本不对")
        Settings(defaults: defaults).usesLiquidGlass = false
        Settings(defaults: defaults).installsUpdatesAutomatically = true
        Settings(defaults: defaults).refuseAutoInstall(of: "0.4.0")
        Settings(defaults: defaults).updatedFromVersion = "0.3.1"
        #expect(Settings(defaults: defaults).usesLiquidGlass == false)
        #expect(Settings(defaults: defaults).installsUpdatesAutomatically == true)
        #expect(Settings(defaults: defaults).refusedAutoInstallVersions == ["0.4.0"])
        #expect(Settings(defaults: defaults).updatedFromVersion == "0.3.1")
    }

    /// 被拒绝的版本只留最近的几个；又被拒绝一次的挪到最后，不重复记。
    @Test func refusedVersionsKeepTheLatestFew() {
        let settings = Settings(defaults: defaults)
        for minor in 0..<12 { settings.refuseAutoInstall(of: "0.\(minor).0") }
        settings.refuseAutoInstall(of: "0.5.0")
        let refused = settings.refusedAutoInstallVersions
        #expect(refused.count == Settings.refusedVersionsKept && Set(refused).count == refused.count)
        #expect(refused.last == "0.5.0" && !refused.contains("0.1.0") && refused.contains("0.11.0"))
    }

    @Test func cursorStyleIsBreatheByDefault() {
        #expect(Settings(defaults: defaults).cursorStyle == .breathe)
    }

    @Test func cursorStylePersists() {
        Settings(defaults: defaults).cursorStyle = .flow
        #expect(Settings(defaults: defaults).cursorStyle == .flow)

        Settings(defaults: defaults).cursorStyle = .breathe
        #expect(Settings(defaults: defaults).cursorStyle == .breathe)
    }

    @Test func unknownCursorStyleFallsBackToBreathe() {
        // 例如以前的版本存过、现在已经删掉的样式。
        defaults.set("plain", forKey: "cursorStyle")
        #expect(Settings(defaults: defaults).cursorStyle == .breathe)
    }

    @Test func appAliasesAreEmptyByDefault() {
        #expect(Settings(defaults: defaults).appAliases.isEmpty)
    }

    @Test func appAliasesPersistPerAppAndDropEmptyOnes() {
        let settings = Settings(defaults: defaults)
        settings.setAliases(["wx", " 绿泡泡 ", "", "WX"], for: "com.tencent.xinWeChat")
        settings.setAliases(["finder"], for: "com.apple.finder")

        #expect(Settings(defaults: defaults).appAliases == [
            "com.tencent.xinWeChat": ["wx", "绿泡泡"],
            "com.apple.finder": ["finder"],
        ])

        settings.setAliases([], for: "com.apple.finder")
        #expect(Settings(defaults: defaults).appAliases == ["com.tencent.xinWeChat": ["wx", "绿泡泡"]])
    }

    @Test func imagesAsFilesAndLinkPreviewsAreOffByDefault() {
        let settings = Settings(defaults: defaults)
        #expect(!settings.pasteImagesAsFiles)
        #expect(settings.linkPreviewMode == .off)
    }

    @Test func newSwitchesPersist() {
        Settings(defaults: defaults).pasteImagesAsFiles = true
        Settings(defaults: defaults).linkPreviewMode = .siteIcon
        #expect(Settings(defaults: defaults).pasteImagesAsFiles)
        #expect(Settings(defaults: defaults).linkPreviewMode == .siteIcon)
    }

    @Test func unknownLinkPreviewModeFallsBackToOff() {
        defaults.set("everything", forKey: "linkPreviewMode")
        #expect(Settings(defaults: defaults).linkPreviewMode == .off)
    }

    @Test func historyIsNeverClearedByDefault() {
        #expect(Settings(defaults: defaults).historyRetention == .never)
        defaults.set("forever", forKey: "historyRetention")
        #expect(Settings(defaults: defaults).historyRetention == .never)
    }

    @Test func recordSoundIsOffByDefault() {
        #expect(Settings(defaults: defaults).playsSoundOnRecord == false)
    }

    @Test func recordSoundPersists() {
        Settings(defaults: defaults).playsSoundOnRecord = true
        #expect(Settings(defaults: defaults).playsSoundOnRecord == true)

        Settings(defaults: defaults).playsSoundOnRecord = false
        #expect(Settings(defaults: defaults).playsSoundOnRecord == false)
    }

    @Test func historyRetentionPersists() {
        Settings(defaults: defaults).historyRetention = .week
        #expect(Settings(defaults: defaults).historyRetention == .week)
        Settings(defaults: defaults).historyRetention = .never
        #expect(Settings(defaults: defaults).historyRetention == .never)
    }

    @Test func filesAndFoldersOpenTheSystemWayByDefault() {
        #expect(Settings(defaults: defaults).fileApp == .systemDefault)
        #expect(Settings(defaults: defaults).folderApp == .systemDefault)
        defaults.set("sublime", forKey: "folderApp")
        #expect(Settings(defaults: defaults).folderApp == .systemDefault)
    }

    @Test func openAppsPersist() {
        Settings(defaults: defaults).folderApp = .cursor
        Settings(defaults: defaults).fileApp = .ghostty
        #expect(Settings(defaults: defaults).folderApp == .cursor)
        #expect(Settings(defaults: defaults).fileApp == .ghostty)
        Settings(defaults: defaults).folderApp = .systemDefault
        #expect(Settings(defaults: defaults).folderApp == .systemDefault)
    }

    @Test func updatesAreCheckedByDefault() {
        let settings = Settings(defaults: defaults)
        #expect(settings.checksForUpdates == true)
        #expect(settings.lastUpdateCheck == nil)
        #expect(settings.skippedUpdateVersion == nil)
    }

    @Test func updateSettingsPersist() {
        let checked = Date(timeIntervalSince1970: 1_800_000_000)
        Settings(defaults: defaults).checksForUpdates = false
        Settings(defaults: defaults).lastUpdateCheck = checked
        Settings(defaults: defaults).skippedUpdateVersion = "0.2.0"
        #expect(Settings(defaults: defaults).checksForUpdates == false)
        #expect(Settings(defaults: defaults).lastUpdateCheck == checked)
        #expect(Settings(defaults: defaults).skippedUpdateVersion == "0.2.0")
        Settings(defaults: defaults).skippedUpdateVersion = nil
        #expect(Settings(defaults: defaults).skippedUpdateVersion == nil)
    }

    @Test func accessibilityRequirementPersists() {
        #expect(Settings(defaults: defaults).accessibilityRequirement == nil)
        Settings(defaults: defaults).accessibilityRequirement = #"identifier "io.github.skjz.PasteMe""#
        #expect(Settings(defaults: defaults).accessibilityRequirement == #"identifier "io.github.skjz.PasteMe""#)
    }

    @Test func panelRepeatActionDefaultsToCyclePinboardAndPersists() {
        #expect(Settings(defaults: defaults).panelRepeatAction == .cyclePinboard)
        Settings(defaults: defaults).panelRepeatAction = .hidePanel
        #expect(Settings(defaults: defaults).panelRepeatAction == .hidePanel)

        defaults.set("unknown", forKey: "panelRepeatAction")
        #expect(Settings(defaults: defaults).panelRepeatAction == .cyclePinboard)
    }

    @Test func copyEditedToClipboardIsOnByDefaultAndPersists() {
        #expect(Settings(defaults: defaults).copyEditedToClipboard == true)
        Settings(defaults: defaults).copyEditedToClipboard = false
        #expect(Settings(defaults: defaults).copyEditedToClipboard == false)
        Settings(defaults: defaults).copyEditedToClipboard = true
        #expect(Settings(defaults: defaults).copyEditedToClipboard == true)
    }
}
