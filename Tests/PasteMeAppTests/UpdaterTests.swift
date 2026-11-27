import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PasteMeApp
import PasteMeCore

/// 自动检查更新：什么时候真的去查、查到的新版本什么时候放进菜单。手动检查和安装要弹窗，不在这里测。
@MainActor
@Suite final class UpdaterTests {
    let suiteName = "PasteMeTests.Updater.\(UUID().uuidString)"
    let settings: PasteMeCore.Settings
    var requests = 0
    var reply: UpdateRelease? = UpdaterTests.release("0.2.0")

    init() throws {
        settings = PasteMeCore.Settings(defaults: try #require(UserDefaults(suiteName: suiteName)))
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    func makeUpdater(variant: AppVariant = .release) -> Updater {
        Updater(settings: settings, toast: Toast(), current: AppVersion("0.1.0"), variant: variant) { [unowned self] in
            requests += 1
            return reply
        }
    }

    static func release(_ version: String, signed: Bool = true) -> UpdateRelease {
        let dmg = URL(string: "https://github.com/Skjz/pasteMe/releases/download/v\(version)/PasteMe-\(version).dmg")!
        return UpdateRelease(
            version: AppVersion(version)!, notes: "", page: URL(string: "https://github.com/Skjz/pasteMe/releases")!,
            dmg: dmg, signature: signed ? dmg.appendingPathExtension("sig") : nil
        )
    }

    @Test func aNewVersionGoesIntoTheMenuAndWaitsADay() async {
        let updater = makeUpdater()
        updater.checkIfDue()
        await updater.checking?.value
        #expect(requests == 1)
        #expect(updater.available?.version == AppVersion("0.2.0"))
        #expect(settings.lastUpdateCheck != nil)

        // 一天之内不再查。
        updater.checkIfDue()
        await updater.checking?.value
        #expect(requests == 1)
    }

    @Test func skippedAndOlderVersionsStayOutOfTheMenu() async {
        settings.skippedUpdateVersion = "0.2.0"
        let updater = makeUpdater()
        updater.checkIfDue()
        await updater.checking?.value
        #expect(requests == 1 && updater.available == nil)

        reply = Self.release("0.1.0")
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await updater.checking?.value
        #expect(requests == 2 && updater.available == nil)
    }

    @Test func unsignedReleasesAreNotAnnounced() async {
        // 没有 .sig 的发布可能不是发布者传的：自动检查不提示、不放进菜单。
        reply = Self.release("0.2.0", signed: false)
        let updater = makeUpdater()
        updater.checkIfDue()
        await updater.checking?.value
        #expect(requests == 1 && updater.available == nil)
    }

    static let steps: [Updater.InstallStep?] = [
        .downloading(received: 0, total: nil),
        .downloading(received: 1_200_000, total: 3_033_655),
        .checking,
        .installing,
    ]

    static func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    @Test func everyStepFitsTheWindowSizedForTheFirst() {
        // 窗口按第一步定下大小以后不再变（UpdateWindow），后面每一步都要一样高。
        let version = AppVersion("0.2.1")!
        let heights = Self.steps.map { Self.height(UpdateProgressContent(step: $0, version: version) {}) }
        #expect(Set(heights).count == 1, "\(heights)")
    }

    @Test func detailTextsAreNotCutOff() {
        // 在虚拟机里的 macOS 14 上看到过「完成后 PasteMe 会重新…」：说明比一行长，窗口又不长高。
        // 同一句话在 macOS 27 上排得下一行，在 14 上要两行，所以留两行、并检查每一句都不超过两行。
        func natural(_ text: String) -> CGFloat {
            Self.height(Text(text).font(.callout).frame(width: UpdateProgressContent.textWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true))
        }
        for step in Self.steps {
            let text = UpdateProgressContent.detailText(for: step)
            #expect(natural(text) <= Self.height(UpdateProgressContent.detail(text).frame(width: UpdateProgressContent.textWidth)), "\(text)")
        }
        // 量法本身认得出放不下的文字。
        let long = String(repeating: "检查安装包并替换应用，", count: 8)
        #expect(natural(long) > Self.height(UpdateProgressContent.detail(long).frame(width: UpdateProgressContent.textWidth)))
    }

    @Test func turnedOffOrDevelopmentBuildsNeverAsk() async {
        settings.checksForUpdates = false
        let updater = makeUpdater()
        updater.checkIfDue()
        await updater.checking?.value

        settings.checksForUpdates = true
        let development = makeUpdater(variant: .development)
        development.checkIfDue()
        await development.checking?.value

        #expect(requests == 0)
        #expect(settings.lastUpdateCheck == nil)
    }

    @Test func aFailedCheckTriesAgainNextTime() async {
        let updater = Updater(settings: settings, toast: Toast(), current: AppVersion("0.1.0"), variant: .release) {
            throw UpdateError.badResponse(403)
        }
        updater.checkIfDue()
        await updater.checking?.value
        #expect(settings.lastUpdateCheck == nil)
        #expect(updater.available == nil)
    }

    // MARK: - 菜单栏的圆点（#85）

    @Test func theBadgeFollowsTheAvailableVersionAndGoesAwayWhenSkipped() async {
        let updater = makeUpdater()
        var changes = 0
        updater.onBadgeChange = { changes += 1 }
        #expect(!updater.showsBadge)
        updater.checkIfDue()
        await updater.checking?.value
        #expect(updater.showsBadge && changes == 1)

        updater.skip(UpdaterTests.release("0.2.0"))
        #expect(!updater.showsBadge && changes == 2)
        #expect(settings.skippedUpdateVersion == "0.2.0")
    }

    @Test func theIconShowsPauseAndUpdateTogether() {
        let states = [
            StatusIcon.State(paused: false, pasteStack: false, updateAvailable: false),
            StatusIcon.State(paused: true, pasteStack: false, updateAvailable: false),
            StatusIcon.State(paused: false, pasteStack: false, updateAvailable: true),
            StatusIcon.State(paused: true, pasteStack: true, updateAvailable: true),
        ]
        #expect(states.map(\.accessibilityDescription) == [
            "PasteMe", "PasteMe：已暂停记录", "PasteMe：有新版本", "PasteMe：已暂停记录，有新版本",
        ])
        let images = states.map { StatusIcon.image(for: $0) }
        #expect(images.allSatisfy { $0?.isTemplate == true })
        #expect(Set(images.compactMap { $0.map(ObjectIdentifier.init) }).count == 4)
        #expect(images[3]?.accessibilityDescription == "PasteMe：已暂停记录，有新版本")
    }

    // MARK: - 更新窗口（#88）

    @Test func theWindowListsThreeChangesAndCountsTheRest() {
        let items = (1...5).map { WhatsNew.Item(title: "第 \($0) 条") }
        let changes = UpdateOfferContent.changes(WhatsNew(version: nil, items: items))
        #expect(changes?.shown.map(\.title) == ["第 1 条", "第 2 条", "第 3 条"])
        #expect(changes?.more == 2 && changes?.fixesOnly == false)
        #expect(UpdateOfferContent.changes(WhatsNew(version: nil, items: []))?.fixesOnly == true)
        #expect(UpdateOfferContent.changes(nil) == nil)
        #expect(UpdateOfferContent.symbolName("pin") == "pin")
        #expect(UpdateOfferContent.symbolName("not.a.real.symbol") == "circle.fill")
        #expect(UpdateOfferContent.symbolName(nil) == "circle.fill")
    }

    @Test func theWindowSaysWhatInstallingWillDo() {
        #expect(UpdateOfferContent.subtitle(current: AppVersion("0.3.1"), unavailableReason: nil)
            == "你在用 0.3.1 · 装好后自动重新打开，授权不变")
        #expect(UpdateOfferContent.subtitle(current: AppVersion("0.3.1"), unavailableReason: "PasteMe 不是从「应用程序」文件夹打开的")
            == "PasteMe 不是从「应用程序」文件夹打开的，会下载安装包、核对签名后放进「下载」文件夹")
        // 点了安装，同一个窗口换成进度。
        #expect(!UpdateWindowContent.showsProgress(nil))
        #expect(UpdateWindowContent.showsProgress(.downloading(received: 0, total: nil)))
        #expect(UpdateWindowContent.showsProgress(.installing))
    }

    @Test func theOfferFitsOneScreenWithoutScrolling() {
        let items = (1...8).map { _ in WhatsNew.Item(title: "一二三四五六七八九十一二三四五六", detail: String(repeating: "长", count: 30), symbol: "pin") }
        let offer = UpdateOffer(
            release: Self.release("0.4.0"), current: AppVersion("0.3.1"),
            changes: WhatsNew(version: nil, items: items), unavailableReason: nil
        )
        let size = NSHostingView(rootView: UpdateOfferContent(offer: offer) { _ in }).fittingSize
        #expect(size.width == UpdateOfferContent.width)
        #expect(size.height < 400, "\(size)")
    }

    // MARK: - 自动安装（#86）

    final class FakeInstall: @unchecked Sendable {
        var downloads = 0
        var installs = 0
        var relaunches = 0
        var downloadError: Error?
        var installError: Error?
        var unavailableReason: String?
    }

    func makeAutoUpdater(_ fake: FakeInstall) -> Updater {
        let actions = Updater.Actions(
            download: { release, directory, _ in
                fake.downloads += 1
                if let error = fake.downloadError { throw error }
                let file = directory.appendingPathComponent("PasteMe-\(release.version).dmg")
                try Data("dmg".utf8).write(to: file)
                return file
            },
            install: { _, _ in
                fake.installs += 1
                if let error = fake.installError { throw error }
            },
            inspect: { _, _ in },
            whatsNew: { _ in nil },
            relaunch: { fake.relaunches += 1 },
            unavailableReason: { fake.unavailableReason }
        )
        let updater = Updater(settings: settings, toast: Toast(), current: AppVersion("0.1.0"), variant: .release, actions: actions) { [unowned self] in
            requests += 1
            return reply
        }
        updater.idleCheckInterval = nil
        return updater
    }

    func check(_ updater: Updater) async {
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await updater.checking?.value
        await updater.autoTask?.value
    }

    @Test func withAutoInstallOffNothingIsDownloaded() async {
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(fake.downloads == 0 && updater.showsBadge)
    }

    @Test func aNewVersionIsDownloadedQuietlyAndInstalledWhenIdle() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        var idle = false
        updater.isIdle = { idle }
        await check(updater)
        #expect(fake.downloads == 1 && updater.pending != nil)
        // 下载好了也不提示：没有圆点。
        #expect(!updater.showsBadge)

        // 面板开着、Paste Stack 开着、刚按过键时都不装。
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 0)

        idle = true
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 1 && fake.relaunches == 1)
        #expect(settings.updatedFromVersion == "0.1.0")
        #expect(updater.pending == nil)

        // 同一个版本不会再下一次。
        #expect(fake.downloads == 1)
    }

    @Test func idleMeansEverythingClosedAndNoInputForAWhile() {
        let long = Updater.idleThreshold
        #expect(Updater.isIdle(panelVisible: false, pasteStackActive: false, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: true, pasteStackActive: false, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: false, pasteStackActive: true, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: false, pasteStackActive: false, secondsSinceInput: long - 1))
    }

    @Test func neverIdleMeansInstallingOnQuit() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        updater.installBeforeQuit()
        #expect(fake.installs == 1 && fake.relaunches == 0)
        #expect(settings.updatedFromVersion == "0.1.0")
        #expect(updater.pending == nil)
    }

    @Test func aMacThatCannotReplaceTheAppFallsBackToTheNotice() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.unavailableReason = "PasteMe 不是从「应用程序」文件夹打开的"
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(fake.downloads == 0 && updater.showsBadge)
    }

    @Test func aBadSignatureIsNotInstalledOrRetriedAndWaitsToWarn() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.userIsBack = { false }
        await check(updater)
        #expect(fake.installs == 0 && updater.pending == nil)
        #expect(settings.refusedAutoInstallVersion == "0.2.0")
        #expect(updater.showsBadge)
        // 用户不在时不弹警告。
        updater.tick()
        #expect(updater.pendingWarning?.error == .badSignature)

        await check(updater)
        #expect(fake.downloads == 1)
    }

    @Test func networkFailuresShowTheBadgeAndTryAgainNextCheck() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.downloadError = URLError(.notConnectedToInternet)
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.showsBadge && settings.refusedAutoInstallVersion == nil && updater.pendingWarning == nil)

        fake.downloadError = nil
        await check(updater)
        #expect(fake.downloads == 2 && updater.pending != nil)
    }

    @Test func skippedVersionsAreNotInstalled() async {
        settings.installsUpdatesAutomatically = true
        settings.skippedUpdateVersion = "0.2.0"
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(fake.downloads == 0)
    }

    @Test func theNewVersionSaysItWasUpdatedOnce() {
        settings.updatedFromVersion = "0.0.9"
        let updater = makeAutoUpdater(FakeInstall())
        #expect(updater.announceUpdateIfNeeded() == AppVersion("0.1.0"))
        #expect(settings.updatedFromVersion == nil)
        #expect(updater.announceUpdateIfNeeded() == nil)
    }
}
