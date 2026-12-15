import AppKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import PasteMeApp
import PasteMeCore

/// 检查更新、自动安装和手动安装。提示框换成只记标题和正文、不弹窗的 `runAlert`，提示换成不开窗口的 `Toast`，下载、安装、重启都是假的。
@MainActor
@Suite final class UpdaterTests {
    let suiteName = "PasteMeTests.Updater.\(UUID().uuidString)"
    let settings: PasteMeCore.Settings
    var requests = 0
    var reply: UpdateRelease? = UpdaterTests.release("0.2.0")
    /// 不为 nil 时查最新发布失败（断网）。
    var failure: Error?
    /// 只记下提示、不开窗口：并行跑的测试各开一个真的提示窗口的话，会在屏幕下方叠成一摞。
    let toast = Toast(showsWindow: false)
    /// 弹过的提示框的标题。测试不弹真的提示框（`Updater.runAlert`），点的总是第一个按钮。
    var alerts: [String] = []
    /// 弹过的提示框的正文，和 `alerts` 一一对应。
    var alertDetails: [String] = []
    /// 为 true 时查最新发布停在 `latestGate`，直到测试放行。
    var holdsLatest = false
    var latestGate: CheckedContinuation<Void, Never>?

    init() throws {
        settings = PasteMeCore.Settings(defaults: try #require(UserDefaults(suiteName: suiteName)))
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    func makeUpdater(variant: AppVariant = .release) -> Updater {
        let updater = Updater(settings: settings, toast: toast, current: AppVersion("0.1.0"), variant: variant) { [unowned self] in
            requests += 1
            return reply
        }
        recordAlerts(of: updater)
        return updater
    }

    func recordAlerts(of updater: Updater) {
        updater.runAlert = { [unowned self] alert in
            alerts.append(alert.messageText)
            alertDetails.append(alert.informativeText)
            return .alertFirstButtonReturn
        }
    }

    /// 等到 `done()` 为真，最多等五秒。
    func wait(until done: () -> Bool) async {
        for _ in 0..<500 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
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
        let updater = Updater(settings: settings, toast: toast, current: AppVersion("0.1.0"), variant: .release) {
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

        // 圆点和斜杠真的画出来了：比较像素，不只是不同的对象（Codex 审计 PR #95）。
        func pixels(_ image: NSImage?) -> Data? {
            guard let image, let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 36, height: 36))
            NSGraphicsContext.restoreGraphicsState()
            return rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * 36) }
        }
        let drawn = images.map(pixels)
        #expect(drawn.allSatisfy { $0 != nil })
        #expect(Set(drawn.compactMap { $0 }).count == 4)
        // 有圆点的右上角比没有的多了不透明的像素。
        func topRightAlpha(_ data: Data?) -> Int {
            guard let data else { return 0 }
            let bytesPerRow = data.count / 36
            var sum = 0
            for row in 0..<6 { for column in 30..<36 { sum += Int(data[row * bytesPerRow + column * 4 + 3]) } }
            return sum
        }
        #expect(topRightAlpha(drawn[2]) > topRightAlpha(drawn[0]))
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
        /// 每次重启的 `interactive`：true 是用户点的安装，false 是自动安装。
        var relaunchModes: [Bool] = []
        var downloadError: Error?
        var installError: Error?
        var unavailableReason: String?
        var inApplications = true
        /// 下载停在这里，直到测试放行。
        var downloadGate: CheckedContinuation<Void, Never>?
        var holdsDownload = false
        /// 安装时调用，测试在这里改文件或者改空闲状态。
        var duringInstall: @Sendable () -> Void = {}
        var installDelay: TimeInterval = 0
        /// 为 true 时换应用停在 `installGate`，直到测试放行，最多等五秒。`installStarted` 说已经开始换了。
        /// 等了五秒还没放行时 `installGateTimedOut` 为 true：测试没能在换应用的中途做完要做的事。
        var holdsInstall = false
        let installGate = DispatchSemaphore(value: 0)
        let installStarted = Flag(false)
        let installGateTimedOut = Flag(false)
        let installFinished = Flag(false)
        var lastDMG: URL?
        var installedVersion: AppVersion?
        /// 每次下载的版本，按开始的顺序。
        var downloadedVersions: [AppVersion] = []
        /// 重启时调用，测试在这里看退出流程会看到的状态。
        var onRelaunch: @MainActor () -> Void = {}
    }

    func makeAutoUpdater(_ fake: FakeInstall) -> Updater {
        let actions = Updater.Actions(
            download: { release, directory, _ in
                fake.downloads += 1
                fake.downloadedVersions.append(release.version)
                if fake.holdsDownload {
                    await withCheckedContinuation { fake.downloadGate = $0 }
                }
                if let error = fake.downloadError { throw error }
                let file = directory.appendingPathComponent("PasteMe-\(release.version).dmg")
                let data = Data("dmg \(release.version)".utf8)
                try data.write(to: file)
                fake.lastDMG = file
                return VerifiedDownload(file: file, sha256: Data(SHA256.hash(data: data)))
            },
            install: { _, _ in
                fake.installs += 1
                fake.installStarted.value = true
                if fake.holdsInstall, fake.installGate.wait(timeout: .now() + 5) == .timedOut {
                    fake.installGateTimedOut.value = true
                }
                fake.duringInstall()
                if fake.installDelay > 0 { Thread.sleep(forTimeInterval: fake.installDelay) }
                fake.installFinished.value = true
                if let error = fake.installError { throw error }
            },
            inspect: { _, _ in },
            whatsNew: { _ in nil },
            relaunch: { interactive in
                fake.relaunches += 1
                fake.relaunchModes.append(interactive)
                fake.onRelaunch()
            },
            unavailableReason: { fake.unavailableReason },
            isInApplicationsFolder: { fake.inApplications },
            installedVersion: { fake.installedVersion }
        )
        let updater = Updater(settings: settings, toast: toast, current: AppVersion("0.1.0"), variant: .release, actions: actions) { [unowned self] in
            requests += 1
            if holdsLatest {
                await withCheckedContinuation { latestGate = $0 }
            }
            if let failure { throw failure }
            return reply
        }
        updater.idleCheckInterval = nil
        recordAlerts(of: updater)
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
        #expect(fake.downloads == 1 && updater.hasPendingInstall)
        // 下载好了也不提示：没有圆点，也没有「可以更新了」。
        #expect(!updater.showsBadge && toast.shown.isEmpty)

        // 面板开着、Paste Stack 开着、刚按过键时都不装。
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 0)

        idle = true
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 1 && fake.relaunches == 1)
        #expect(settings.updatedFromVersion == "0.1.0")
        #expect(!updater.hasPendingInstall)

        // 同一个版本不会再下一次。
        #expect(fake.downloads == 1)
    }

    @Test func idleMeansEverythingClosedNothingRunningAndNoInputForAWhile() {
        let long = Updater.idleThreshold
        #expect(Updater.isIdle(panelVisible: false, pasteStackActive: false, busy: false, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: true, pasteStackActive: false, busy: false, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: false, pasteStackActive: true, busy: false, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: false, pasteStackActive: false, busy: true, secondsSinceInput: long))
        #expect(!Updater.isIdle(panelVisible: false, pasteStackActive: false, busy: false, secondsSinceInput: long - 1))
        // 暂停记录时也不算：重新打开后会马上恢复记录（Codex 第三轮审查）。
        #expect(!Updater.isIdle(panelVisible: false, pasteStackActive: false, recordingPaused: true, busy: false, secondsSinceInput: long))
    }

    /// 装的途中用户回来了：换好应用但不重启，等下次空闲。
    @Test func aUserWhoComesBackDuringTheInstallIsNotInterrupted() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        let idle = Flag(true)
        updater.isIdle = { idle.value }
        fake.duringInstall = { idle.value = false }
        await check(updater)
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 1 && fake.relaunches == 0 && updater.installedAwaitingRelaunch)
        // 已经换好了，再查到同一版本也不提示。
        await check(updater)
        #expect(!updater.showsBadge && fake.downloads == 1)

        idle.value = true
        updater.tick()
        #expect(fake.relaunches == 1)
    }

    @Test func neverIdleMeansInstallingOnQuit() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        await updater.installBeforeQuit()
        #expect(fake.installs == 1 && fake.relaunches == 0)
        #expect(settings.updatedFromVersion == "0.1.0")
        #expect(!updater.hasPendingInstall)
    }

    /// 下载好以后关掉自动安装：丢掉安装包，退出时不装，回到普通的提示。
    @Test func turningAutoInstallOffAfterTheDownloadInstallsNothing() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        #expect(updater.hasPendingInstall)

        settings.installsUpdatesAutomatically = false
        await updater.installBeforeQuit()
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 0 && settings.updatedFromVersion == nil)
        #expect(!updater.hasPendingInstall && updater.showsBadge)
    }

    @Test func cancellingTheAutomaticInstallDropsTheDownload() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        let dmg = try #require(fake.lastDMG)
        updater.cancelAutomaticInstall()
        #expect(!updater.hasPendingInstall && updater.showsBadge)
        #expect(!FileManager.default.fileExists(atPath: dmg.path))
    }

    /// 下载还没完时跳过了这个版本：下载完以后不留着装。
    @Test func skippingWhileDownloadingDropsTheDownload() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.holdsDownload = true
        let updater = makeAutoUpdater(fake)
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await updater.checking?.value
        await wait { fake.downloadGate != nil }
        try #require(fake.downloadGate != nil)

        updater.skip(Self.release("0.2.0"))
        fake.downloadGate?.resume()
        await updater.autoTask?.value
        #expect(!updater.hasPendingInstall && !updater.showsBadge)
        await updater.installBeforeQuit()
        #expect(fake.installs == 0)
    }

    /// 从「下载」文件夹打开的副本虽然换得了，也不自动装，照旧提示。
    @Test func aCopyOutsideTheApplicationsFolderGetsTheNotice() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.inApplications = false
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(fake.downloads == 0 && updater.showsBadge)
    }

    @Test func applicationsFolderMeansTheSystemOneOrTheUsersOwn() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(UpdateInstaller.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/PasteMe.app"), home: home))
        #expect(UpdateInstaller.isInApplicationsFolder(URL(fileURLWithPath: "/Users/someone/Applications/PasteMe.app"), home: home))
        #expect(!UpdateInstaller.isInApplicationsFolder(URL(fileURLWithPath: "/Users/someone/Downloads/PasteMe.app"), home: home))
        #expect(!UpdateInstaller.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Utilities/PasteMe.app"), home: home))
    }

    @Test func aMacThatCannotReplaceTheAppFallsBackToTheNotice() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.unavailableReason = "PasteMe 不是从「应用程序」文件夹打开的"
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(fake.downloads == 0 && updater.showsBadge)
    }

    /// 签名不对：不装、不重试，自动检查也不再提示这个版本；警告存进设置，等用户回来再弹。
    @Test func aBadSignatureIsNotInstalledRetriedOrOffered() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.userIsBack = { _ in false }
        await check(updater)
        #expect(fake.installs == 0 && !updater.hasPendingInstall)
        #expect(settings.refusedAutoInstallVersions == ["0.2.0"])
        #expect(settings.refusalWarningVersion == "0.2.0" && settings.refusalWarningReason == nil)
        #expect(!updater.showsBadge)
        // 用户不在时不弹警告，下次打开也还记着。
        updater.tick()
        #expect(settings.refusalWarningVersion == "0.2.0")

        await check(updater)
        #expect(fake.downloads == 1 && !updater.showsBadge)
    }

    @Test func aWrongAppFoundOnQuitIsRemembered() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.installError = UpdateError.unexpectedApp("版本不是 0.2.0")
        let updater = makeAutoUpdater(fake)
        await check(updater)
        await updater.installBeforeQuit()
        #expect(settings.refusedAutoInstallVersions == ["0.2.0"])
        #expect(settings.refusalWarningVersion == "0.2.0" && settings.refusalWarningReason == "版本不是 0.2.0")
        #expect(settings.updatedFromVersion == nil)
    }

    /// 等空闲时安装包被换过：安装前核对 SHA-256，对不上就不装，下次检查再试。
    @Test func aDownloadChangedWhileWaitingIsNotInstalled() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        try Data("something else".utf8).write(to: try #require(fake.lastDMG))
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 0 && fake.relaunches == 0)
        #expect(settings.refusedAutoInstallVersions.isEmpty && settings.updatedFromVersion == nil)
        #expect(updater.showsBadge)
    }

    /// 退出时装得太久（挂载卡住）：最多等这么久就退出，不等安装做完。不量时间：并行跑测试时主线程上排队就要好几秒，
    /// 改成看返回时安装还在做。
    @Test func installingOnQuitGivesUpAfterTheTimeout() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.installDelay = 30
        let updater = makeAutoUpdater(fake)
        await check(updater)
        await updater.installBeforeQuit(timeout: 0.2)
        #expect(fake.installs == 1 && !fake.installFinished.value)
        // 装到哪一步不知道：留着「从哪个版本更新」，下次打开时版本没变就不会说「已更新到」。
        #expect(settings.updatedFromVersion == "0.1.0")
    }

    @Test func networkFailuresShowTheBadgeAndTryAgainNextCheck() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.downloadError = URLError(.notConnectedToInternet)
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.showsBadge && settings.refusedAutoInstallVersions.isEmpty && settings.refusalWarningVersion == nil)

        fake.downloadError = nil
        await check(updater)
        #expect(fake.downloads == 2 && updater.hasPendingInstall)
    }

    @Test func skippedVersionsAreNotInstalled() async {
        settings.installsUpdatesAutomatically = true
        settings.skippedUpdateVersion = "0.2.0"
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(fake.downloads == 0)
    }

    /// 新版本启动时用户可能还不在电脑前：等用户回来再说「已更新到」，只说一次。说出来以前退出了，下次打开接着等。
    @Test func theNewVersionSaysItWasUpdatedOnceTheUserIsBack() {
        settings.updatedFromVersion = "0.0.9"
        let updater = makeAutoUpdater(FakeInstall())
        var back = false
        updater.userIsBack = { _ in back }
        updater.resumeAfterLaunch()
        #expect(updater.pendingAnnouncement == AppVersion("0.1.0"))
        updater.tick()
        #expect(updater.pendingAnnouncement != nil)
        #expect(settings.updatedFromVersion == "0.0.9")
        #expect(toast.shown.isEmpty)

        back = true
        updater.tick()
        #expect(updater.pendingAnnouncement == nil)
        #expect(settings.updatedFromVersion == nil)
        // 真的说了，能点开发布说明；之后不再说。
        #expect(toast.shown == [.init(message: "已更新到 PasteMe 0.1.0", detail: "点这里看这一版的发布说明", clickable: true)])
        updater.tick()
        #expect(toast.shown.count == 1)

        // 版本没变（退出时安装超时了）就不说。
        settings.updatedFromVersion = "0.1.0"
        updater.resumeAfterLaunch()
        #expect(updater.pendingAnnouncement == nil)
    }

    // MARK: - Codex 第二轮审计（PR #95）

    /// 等着装 0.2.0 的时候查到了 0.3.0：换成新的，不装旧的。
    @Test func aNewerReleaseReplacesTheStagedOne() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        let old = fake.lastDMG
        reply = Self.release("0.3.0")
        await check(updater)
        #expect(fake.downloadedVersions == [AppVersion("0.2.0")!, AppVersion("0.3.0")!])
        #expect(updater.hasPendingInstall && !updater.showsBadge)
        #expect(old.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
        // 同一个版本再查到不重下。
        await check(updater)
        #expect(fake.downloads == 2)
    }

    /// 等着装的时候用户自己装了一样新或更新的版本：不拿待装的换回去。
    @Test func aNewerAppOnDiskIsNotReplaced() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        fake.installedVersion = AppVersion("0.2.0")
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 0 && fake.relaunches == 0 && !updater.hasPendingInstall)
        await updater.installBeforeQuit()
        #expect(fake.installs == 0)
    }

    /// 下载途中关掉再打开自动安装：旧的下载晚完成时不会冲掉新的。
    @Test func aCancelledDownloadFinishingLateChangesNothing() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.holdsDownload = true
        let updater = makeAutoUpdater(fake)
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await updater.checking?.value
        await wait { fake.downloadGate != nil }
        try #require(fake.downloadGate != nil)
        let first = fake.downloadGate
        fake.downloadGate = nil

        updater.cancelAutomaticInstall()
        fake.holdsDownload = false
        await check(updater)
        #expect(updater.hasPendingInstall)
        let staged = fake.lastDMG

        first?.resume()
        // 等旧的下载写完文件、认出自己被取消、删掉自己的目录。
        for _ in 0..<500 {
            if let late = fake.lastDMG, late != staged, !FileManager.default.fileExists(atPath: late.path) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let late = try #require(fake.lastDMG)
        #expect(late != staged && !FileManager.default.fileExists(atPath: late.path))
        #expect(updater.hasPendingInstall && updater.isAutoInstalling)
        // 待装的还是新的那份。
        #expect(updater.pending?.download.file == staged)
        #expect(staged.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    /// 下载途中跳过了这个版本，下载又失败在签名上：不记拒绝、不弹警告。
    @Test func aSkippedVersionThatFailsItsSignatureIsNotRefused() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.holdsDownload = true
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await updater.checking?.value
        await wait { fake.downloadGate != nil }
        try #require(fake.downloadGate != nil)
        updater.skip(Self.release("0.2.0"))
        fake.downloadGate?.resume()
        await updater.autoTask?.value
        #expect(settings.refusedAutoInstallVersions.isEmpty && settings.refusalWarningVersion == nil)
    }

    /// 换好了、在等空闲重启时关掉了自动安装：不再重启。
    @Test func turningAutoInstallOffWhileWaitingToRelaunchCancelsTheRelaunch() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        let idle = Flag(true)
        updater.isIdle = { idle.value }
        fake.duringInstall = { idle.value = false }
        await check(updater)
        updater.tick()
        await updater.autoTask?.value
        #expect(updater.installedAwaitingRelaunch)

        settings.installsUpdatesAutomatically = false
        updater.cancelAutomaticInstall()
        idle.value = true
        updater.tick()
        #expect(fake.relaunches == 0)
    }

    /// 正在换应用时退出：等它做完再退出，不换到一半。
    @Test func quittingWaitsForAnInstallInProgress() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.installDelay = 0.3
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { false }
        await check(updater)
        updater.isIdle = { true }
        updater.tick()
        #expect(updater.needsTimeBeforeQuit && !updater.hasPendingInstall)
        await updater.installBeforeQuit(timeout: 30)
        #expect(fake.installFinished.value)
    }

    /// 同一个版本的「可以更新了」只说一次；查到的版本记进设置，重启后马上再查，不等一天（#85 的圆点不会消失）。
    @Test func theAvailableVersionSurvivesARestart() async {
        let updater = makeAutoUpdater(FakeInstall())
        await check(updater)
        #expect(settings.notifiedUpdateVersion == "0.2.0")
        #expect(settings.availableUpdateVersion == "0.2.0")
        #expect(toast.shown.map(\.message) == ["PasteMe 0.2.0 可以更新了"])

        let restarted = makeAutoUpdater(FakeInstall())
        settings.lastUpdateCheck = Date()
        let before = requests
        restarted.resumeAfterLaunch()
        await restarted.checking?.value
        #expect(requests == before + 1 && restarted.showsBadge)
        // 同一个版本重启后不再说一次。
        #expect(toast.shown.count == 1)

        // 已经装上了（版本不比现在的新）就不查，清掉记录。
        settings.availableUpdateVersion = "0.1.0"
        let current = makeAutoUpdater(FakeInstall())
        current.resumeAfterLaunch()
        #expect(current.checking == nil && settings.availableUpdateVersion == nil)
    }

    /// 被拒绝的版本自动检查不进菜单，跳过以后圆点也去掉、记录也清掉。
    @Test func skippingClearsTheRememberedVersion() async {
        let updater = makeAutoUpdater(FakeInstall())
        await check(updater)
        updater.skip(Self.release("0.2.0"))
        #expect(settings.availableUpdateVersion == nil && !updater.showsBadge)
    }

    // MARK: - Codex 第三轮审查（PR #95）

    /// 自动安装换好应用后重启：重启会调用 `NSApp.terminate`，这时退出流程不能还看到安装任务，不然它等自己，一直等到超时。
    @Test func relaunchingAfterTheInstallLeavesNothingForQuitToWaitFor() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        var waitsAtRelaunch: Bool?
        fake.onRelaunch = { waitsAtRelaunch = updater.needsTimeBeforeQuit }
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.relaunches == 1 && waitsAtRelaunch == false)
    }

    /// 正在换应用时用户退出：做完以后不再重新打开，即使这时还算空闲。
    @Test func quittingDuringTheInstallDoesNotRelaunch() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.installDelay = 0.3
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        updater.tick()
        await updater.installBeforeQuit(timeout: 30)
        await updater.autoTask?.value
        #expect(fake.installFinished.value && fake.relaunches == 0)
    }

    /// 换好了在等重启时关掉了自动检查，或者跳过了这个版本：不再重启。菜单也不再提示装已经换好的版本。
    @Test func turningChecksOffOrSkippingWhileWaitingToRelaunchCancelsIt() async {
        settings.installsUpdatesAutomatically = true
        for change in ["checks off", "skip"] {
            settings.checksForUpdates = true
            settings.skippedUpdateVersion = nil
            let fake = FakeInstall()
            let updater = makeAutoUpdater(fake)
            let idle = Flag(true)
            updater.isIdle = { idle.value }
            fake.duringInstall = { idle.value = false }
            await check(updater)
            updater.tick()
            await updater.autoTask?.value
            #expect(updater.installedAwaitingRelaunch && updater.available == nil)

            if change == "skip" {
                updater.skip(Self.release("0.2.0"))
            } else {
                settings.checksForUpdates = false
            }
            idle.value = true
            updater.tick()
            #expect(fake.relaunches == 0 && !updater.installedAwaitingRelaunch, "\(change)")
            #expect(!updater.showsBadge, "\(change)")
        }
    }

    /// 下载好了等着装 0.2.0，之后的检查不再给出它（发布被撤回、签名没了）：不装它。
    @Test func aStagedVersionTheLatestCheckNoLongerOffersIsDropped() async {
        settings.installsUpdatesAutomatically = true
        for later in [nil, Self.release("0.2.0", signed: false)] {
            let fake = FakeInstall()
            reply = Self.release("0.2.0")
            let updater = makeAutoUpdater(fake)
            await check(updater)
            #expect(updater.hasPendingInstall)
            reply = later
            await check(updater)
            #expect(!updater.hasPendingInstall && !updater.isAutoInstalling)
            await updater.installBeforeQuit()
            #expect(fake.installs == 0)
        }
    }

    /// 系统让 PasteMe 退出（`willQuit`）时安装任务还在：做完以后不重新打开。
    @Test func anInstallFinishingAfterTheQuitStartedDoesNotRelaunch() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        updater.tick()
        updater.willQuit()
        await updater.autoTask?.value
        #expect(fake.installs == 1 && fake.relaunches == 0)
    }

    /// 等着装 0.2.0 时用户自己装了 0.3.0，然后退出：退出时也不拿 0.2.0 换回去。
    @Test func quittingDoesNotDowngradeANewerAppOnDisk() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.hasPendingInstall)
        fake.installedVersion = AppVersion("0.3.0")
        await updater.installBeforeQuit()
        #expect(fake.installs == 0 && !updater.hasPendingInstall)
        #expect(settings.updatedFromVersion == nil)
    }

    /// 磁盘上已经是查到的版本了（换好了在等重启、或者用户自己装了）：不再提示安装它。
    @Test func aVersionAlreadyOnDiskIsNotOffered() async {
        let fake = FakeInstall()
        fake.installedVersion = AppVersion("0.2.0")
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.available == nil && !updater.showsBadge)
    }

    /// 「用户回来了」看的是开始等以后有没有过操作：离开前的最后几下不算。
    @Test func theUserIsBackOnlyAfterInputSinceTheEvent() {
        let now = Date()
        let event = now.addingTimeInterval(-30)
        #expect(!Updater.isBack(secondsSinceInput: 35, since: event, now: now))
        #expect(Updater.isBack(secondsSinceInput: 10, since: event, now: now))
    }

    /// 自动安装被拒绝后，从拒绝的那一刻开始等用户回来。
    @Test func aRefusalWaitsForInputAfterIt() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        var asked: [Date] = []
        updater.userIsBack = { since in
            asked.append(since)
            return false
        }
        let before = Date()
        await check(updater)
        updater.tick()
        #expect(asked.last.map { $0 >= before } == true)
        #expect(settings.refusalWarningVersion != nil)
    }

    /// 断网时重启：记着的新版本这次没查成，下一次每小时的检查接着查，圆点不会消失一天。
    @Test func aFailedCheckAfterARestartTriesAgainWithinTheHour() async {
        settings.availableUpdateVersion = "0.2.0"
        settings.lastUpdateCheck = Date()
        failure = URLError(.notConnectedToInternet)
        let updater = makeAutoUpdater(FakeInstall())
        updater.resumeAfterLaunch()
        await updater.checking?.value
        #expect(settings.lastUpdateCheck == nil && !updater.showsBadge)

        failure = nil
        updater.checkIfDue()
        await updater.checking?.value
        #expect(updater.showsBadge)
    }

    /// 连点两下「安装并重新打开」再点取消：取消的是真正在下载的那个，不会接着装。
    @Test func cancellingAfterClickingInstallTwiceInstallsNothing() async throws {
        let fake = FakeInstall()
        fake.holdsDownload = true
        let updater = makeAutoUpdater(fake)
        let release = Self.release("0.2.0")
        updater.startInstall(release)
        updater.startInstall(release)
        await wait { fake.downloadGate != nil }
        try #require(fake.downloadGate != nil, "\(alerts)")
        updater.cancelInstall()
        fake.downloadGate?.resume()
        await wait { updater.installTask == nil }
        #expect(updater.installTask == nil && !updater.isInstalling)
        #expect(fake.downloads == 1 && fake.installs == 0 && fake.relaunches == 0)
    }

    /// 下载读完、验签、写盘的那一刻点了取消：下载照样返回了，也不往下装。
    @Test func cancellingAtTheEndOfTheDownloadInstallsNothing() async throws {
        let fake = FakeInstall()
        fake.holdsDownload = true
        let updater = makeAutoUpdater(fake)
        updater.startInstall(Self.release("0.2.0"))
        // 临时文件夹建不了时下载不会开始，只弹一个（测试里不弹的）提示框：不在这里一直等。
        await wait { fake.downloadGate != nil }
        try #require(fake.downloadGate != nil, "\(alerts)")
        updater.cancelInstall()
        fake.downloadGate?.resume()
        await wait { updater.installTask == nil }
        #expect(updater.installTask == nil && !updater.isInstalling)
        #expect(fake.installs == 0 && fake.relaunches == 0)
    }

    // MARK: - Codex 第四轮审查（PR #95）

    /// 手动安装 0.2.0 时签名不对：后台下好、等着装的同一版也不装了，自动检查不再提示它；警告当场弹过，不再存着。
    @Test func aManualRefusalDropsTheSameStagedVersion() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.hasPendingInstall)
        fake.downloadError = UpdateError.badSignature
        updater.startInstall(Self.release("0.2.0"))
        await updater.installTask?.value
        #expect(alerts == ["PasteMe 0.2.0 没有通过签名校验"])
        #expect(!updater.hasPendingInstall && !updater.isAutoInstalling && updater.available == nil)
        #expect(settings.refusedAutoInstallVersions == ["0.2.0"] && settings.refusalWarningVersion == nil)
        await updater.installBeforeQuit()
        #expect(fake.installs == 0)
    }

    /// 0.2.0 自动安装被拒绝（安装包里的应用不对）、警告还没弹，这时手动装 0.3.0 也被拒绝：记下 0.3.0 不再自动装，
    /// 0.2.0 那条警告和它的原因留着。之后的自动检查不再下载 0.3.0，也就不会拿它的警告换掉 0.2.0 的；
    /// 用户回来时弹的是 0.2.0 的（Codex 第五、六轮审查）。
    @Test func aManualRefusalKeepsAnotherVersionsWarning() async {
        settings.installsUpdatesAutomatically = true
        settings.refusedAutoInstallVersions = ["0.2.0"]
        settings.refusalWarningVersion = "0.2.0"
        settings.refusalWarningReason = "版本不是 0.2.0"
        reply = Self.release("0.3.0")
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.userIsBack = { _ in false }
        updater.startInstall(Self.release("0.3.0"))
        await updater.installTask?.value
        #expect(alerts == ["PasteMe 0.3.0 没有通过签名校验"])
        #expect(settings.refusedAutoInstallVersions == ["0.2.0", "0.3.0"] && settings.refusalWarningVersion == "0.2.0")

        await check(updater)
        #expect(fake.downloads == 1)
        updater.userIsBack = { _ in true }
        updater.tick()
        #expect(alerts == ["PasteMe 0.3.0 没有通过签名校验", "PasteMe 0.2.0 的安装包不对"])
        #expect(settings.refusalWarningVersion == nil && settings.refusalWarningReason == nil)
    }

    /// 手动检查也一样：等着装的 0.2.0 不再被给出（撤回、签名没了）时不装它。
    @Test func aManualCheckDropsAStagedVersionItNoLongerOffers() async {
        settings.installsUpdatesAutomatically = true
        for later in [nil, Self.release("0.2.0", signed: false)] {
            let fake = FakeInstall()
            reply = Self.release("0.2.0")
            let updater = makeAutoUpdater(fake)
            await check(updater)
            #expect(updater.hasPendingInstall)
            reply = later
            updater.checkNow()
            await updater.checking?.value
            #expect(!updater.hasPendingInstall && !updater.isAutoInstalling)
            await updater.installBeforeQuit()
            #expect(fake.installs == 0)
        }
        #expect(alerts == ["PasteMe 0.1.0 已经是最新版本", "PasteMe 0.2.0 没有通过签名校验"])
    }

    /// 检查还没查回来时 Mac 空闲了：先不装等着的版本，查回来的结果可能不再给出它。
    @Test func noInstallStartsWhileACheckIsRunning() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.hasPendingInstall)
        updater.isIdle = { true }
        holdsLatest = true
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await wait { latestGate != nil }
        try #require(latestGate != nil)
        updater.tick()
        reply = nil
        holdsLatest = false
        latestGate?.resume()
        await updater.checking?.value
        await updater.autoTask?.value
        #expect(!updater.hasPendingInstall)
        updater.tick()
        await updater.autoTask?.value
        #expect(fake.installs == 0 && fake.relaunches == 0)
    }

    /// 跳过换好了、在等重启的版本：回到普通的提示，之后查到只能手动装的版本时照样有圆点。
    @Test func skippingAVersionWaitingToRelaunchShowsTheNextOneNormally() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        let idle = Flag(true)
        updater.isIdle = { idle.value }
        fake.duringInstall = { idle.value = false }
        await check(updater)
        updater.tick()
        await updater.autoTask?.value
        #expect(updater.installedAwaitingRelaunch)
        updater.skip(Self.release("0.2.0"))
        #expect(!updater.isAutoInstalling)

        reply = Self.release("0.3.0")
        fake.unavailableReason = "PasteMe 不是从「应用程序」文件夹打开的"
        await check(updater)
        #expect(updater.available?.version == AppVersion("0.3.0") && updater.showsBadge)
    }

    /// 点了「安装并重新打开」、任务还没开始跑时 Mac 正好空闲：不同时开始自动安装，只装一次；装完以后按钮照样能用。
    @Test func clickingInstallRightBeforeAnIdleTickInstallsOnce() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        updater.isIdle = { true }
        updater.startInstall(Self.release("0.2.0"))
        updater.tick()
        await updater.installTask?.value
        await updater.autoTask?.value
        #expect(fake.installs == 1 && fake.relaunchModes == [true])
        #expect(updater.installTask == nil)
    }

    /// 新版本启动后用户操作过，之后一次自动安装被拒绝：拒绝的警告等新的操作，「已更新到」不跟着推迟。
    @Test func aRefusalDoesNotDelayTheUpdatedNotice() async throws {
        settings.updatedFromVersion = "0.0.9"
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.userIsBack = { _ in false }
        updater.resumeAfterLaunch()
        try await Task.sleep(for: .milliseconds(20))
        let input = Date()
        try await Task.sleep(for: .milliseconds(20))
        await check(updater)
        #expect(settings.refusalWarningVersion != nil)

        updater.userIsBack = { since in since < input }
        updater.tick()
        #expect(toast.shown.map(\.message) == ["已更新到 PasteMe 0.1.0"])
        #expect(settings.refusalWarningVersion != nil && alerts.isEmpty)
    }

    /// 重启后复查发现记着的 0.2.0 已经撤回：记录也清掉，之后启动不再马上去查。
    @Test func aWithdrawnVersionIsForgottenAfterTheRestartCheck() async {
        settings.availableUpdateVersion = "0.2.0"
        reply = nil
        let updater = makeAutoUpdater(FakeInstall())
        updater.resumeAfterLaunch()
        await updater.checking?.value
        #expect(requests == 1 && settings.availableUpdateVersion == nil)
    }

    // MARK: - Codex 第五轮审查（PR #95）

    /// 正在换应用时跳过了这个版本：装完不重新打开，回到普通的提示，之后只能手动装的版本照常有圆点。
    @Test func skippingWhileTheAppIsBeingReplacedShowsTheNextOneNormally() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.holdsInstall = true
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { true }
        await check(updater)
        updater.tick()
        await wait { fake.installStarted.value }
        try #require(fake.installStarted.value)
        #expect(updater.isAutoInstalling && !updater.hasPendingInstall)
        updater.skip(Self.release("0.2.0"))
        fake.installGate.signal()
        await updater.autoTask?.value
        // 跳过是在换应用的中途做的，不是等超时以后。
        try #require(!fake.installGateTimedOut.value)
        #expect(fake.relaunches == 0 && !updater.isAutoInstalling)

        reply = Self.release("0.3.0")
        fake.unavailableReason = "PasteMe 不是从「应用程序」文件夹打开的"
        await check(updater)
        #expect(updater.available?.version == AppVersion("0.3.0") && updater.showsBadge)
    }

    /// 反过来：0.3.0 自动安装被拒绝、警告还没弹，旧的更新窗口里手动装 0.2.0 也被拒绝：0.3.0 还记着，
    /// 之后的自动检查不再下载、提示它，0.3.0 的警告也留着。
    @Test func aManualRefusalOfAnOlderVersionKeepsTheNewerOneRefused() async {
        settings.installsUpdatesAutomatically = true
        settings.refusedAutoInstallVersions = ["0.3.0"]
        settings.refusalWarningVersion = "0.3.0"
        reply = Self.release("0.3.0")
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.userIsBack = { _ in false }
        updater.startInstall(Self.release("0.2.0"))
        await updater.installTask?.value
        #expect(settings.refusedAutoInstallVersions == ["0.3.0", "0.2.0"] && settings.refusalWarningVersion == "0.3.0")

        await check(updater)
        #expect(fake.downloads == 1 && !updater.showsBadge)
    }

    /// 0.2.0 自动安装被拒绝、警告还没弹，用户又手动装 0.2.0，被拒绝时当场弹了警告：之后不再弹第二次。
    @Test func aManualRefusalOfTheSameVersionReplacesItsPendingWarning() async {
        settings.refusedAutoInstallVersions = ["0.2.0"]
        settings.refusalWarningVersion = "0.2.0"
        settings.refusalWarningReason = "版本不是 0.2.0"
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.startInstall(Self.release("0.2.0"))
        await updater.installTask?.value
        updater.tick()
        #expect(alerts == ["PasteMe 0.2.0 没有通过签名校验"])
        #expect(settings.refusalWarningVersion == nil && settings.refusalWarningReason == nil)
    }

    /// 检查还没查回来时退出：不装下载好的，查回来的结果可能不再给出它。
    @Test func quittingWhileACheckIsRunningInstallsNothing() async throws {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let updater = makeAutoUpdater(fake)
        await check(updater)
        #expect(updater.hasPendingInstall)
        holdsLatest = true
        settings.lastUpdateCheck = nil
        updater.checkIfDue()
        await wait { latestGate != nil }
        try #require(latestGate != nil)
        #expect(!updater.needsTimeBeforeQuit)
        updater.willQuit()
        await updater.installBeforeQuit()
        #expect(fake.installs == 0)
        reply = nil
        holdsLatest = false
        latestGate?.resume()
        await updater.checking?.value
        #expect(fake.installs == 0 && !updater.hasPendingInstall)
    }

    // MARK: - Codex 第六轮审查（PR #95）

    /// 手动装 0.3.0 被拒绝，发布者撤掉了 0.3.0，查到的又是 0.2.0，手动装它也被拒绝：两个都记着，
    /// 自动检查不再推荐 0.2.0，没有圆点。
    @Test func versionsRefusedByHandOneAfterAnotherStayOutOfTheMenu() async {
        let fake = FakeInstall()
        fake.downloadError = UpdateError.badSignature
        let updater = makeAutoUpdater(fake)
        updater.startInstall(Self.release("0.3.0"))
        await updater.installTask?.value
        reply = Self.release("0.2.0")
        updater.startInstall(Self.release("0.2.0"))
        await updater.installTask?.value
        #expect(settings.refusedAutoInstallVersions == ["0.3.0", "0.2.0"])
        await check(updater)
        #expect(updater.available == nil && !updater.showsBadge)
    }

    /// 自动安装换好了应用，重新打开用的 shell 没启动起来（`relaunch` 回来了，PasteMe 接着运行）：不再算正在自动安装，
    /// 之后只能手动装的版本照常有圆点。换完马上重新打开、等下次空闲再重新打开都一样。
    @Test(arguments: [true, false])
    func aRelaunchThatDidNotQuitShowsTheNextVersionNormally(idleRightAfterTheInstall: Bool) async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        let idle = Flag(true)
        if !idleRightAfterTheInstall { fake.duringInstall = { idle.value = false } }
        let updater = makeAutoUpdater(fake)
        updater.isIdle = { idle.value }
        await check(updater)
        updater.tick()
        await updater.autoTask?.value
        if !idleRightAfterTheInstall {
            #expect(updater.installedAwaitingRelaunch)
            idle.value = true
            updater.tick()
        }
        #expect(fake.relaunches == 1 && !updater.isAutoInstalling)

        reply = Self.release("0.3.0")
        fake.installedVersion = AppVersion("0.2.0")
        fake.unavailableReason = "PasteMe 不是从「应用程序」文件夹打开的"
        await check(updater)
        #expect(updater.available?.version == AppVersion("0.3.0") && updater.showsBadge)
    }

    /// 安装包里的应用不对、警告还没弹就退出了：下次打开（新的 `Updater`，同一份设置）用户在时马上弹出这一版、这个原因的警告，
    /// 只弹一次，弹完清掉记录；不再自动装的版本还记着。
    @Test func aPendingWarningIsShownAfterARestartWithItsReason() async {
        settings.installsUpdatesAutomatically = true
        let fake = FakeInstall()
        fake.installError = UpdateError.unexpectedApp("版本不是 0.2.0")
        let updater = makeAutoUpdater(fake)
        updater.userIsBack = { _ in false }
        await check(updater)
        await updater.installBeforeQuit()
        #expect(alerts.isEmpty && settings.refusalWarningVersion == "0.2.0")

        let restarted = makeAutoUpdater(FakeInstall())
        restarted.userIsBack = { _ in true }
        restarted.resumeAfterLaunch()
        #expect(alerts == ["PasteMe 0.2.0 的安装包不对"])
        #expect(alertDetails.count == 1 && alertDetails.first?.hasPrefix("版本不是 0.2.0，") == true)
        // 上次查到的 0.2.0 还记着：启动时马上再查一次，查到的是被拒绝的版本，不进菜单。
        await restarted.checking?.value
        restarted.tick()
        #expect(alerts == ["PasteMe 0.2.0 的安装包不对"])
        #expect(restarted.available == nil)
        #expect(settings.refusalWarningVersion == nil && settings.refusalWarningReason == nil)
        #expect(settings.refusedAutoInstallVersions == ["0.2.0"])
    }
}

/// 测试里在后台线程改、在主线程读的开关。
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) { stored = value }

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
