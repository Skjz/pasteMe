import AppKit
import Observation
import PasteMeCore

/// 检查更新、安装并重新打开（ADR 0010）。
///
/// 自动检查（`checkIfDue`）在启动后和每小时调用一次，距上次检查满一天才真的去查；查到新版本时不弹窗打断用户，
/// 只显示一次 Toast，菜单栏图标加一个小圆点（#85），菜单栏菜单最前面放「更新到 PasteMe x.y.z…」。手动检查（菜单栏菜单、
/// 设置的「关于」页）直接打开更新窗口（#88），已经是最新时也说一声。用户点了安装才下载：下载、验证签名、换掉应用，
/// 然后退出、由一个小脚本等进程结束后重新打开新的应用。
///
/// 打开了「自动安装更新」（#86）时，自动检查查到能安装的新版本不提示：在后台下载、验签，等 Mac 空闲时（`isIdle`）
/// 装好并重新打开，新版本启动时说一声「已更新到」；一直不空闲时在退出 PasteMe 时装（`installBeforeQuit`）。
@MainActor
@Observable
final class Updater {
    /// 查到的、还没安装也没跳过的新版本。菜单栏菜单据此显示「更新到…」。
    private(set) var available: UpdateRelease? {
        didSet { if available != oldValue { onBadgeChange() } }
    }
    /// 自动安装正在后台下载或等空闲（#86）：这时不提示，菜单栏图标也不加圆点。
    private(set) var isAutoInstalling = false {
        didSet { if isAutoInstalling != oldValue { onBadgeChange() } }
    }
    private(set) var isChecking = false
    private(set) var isInstalling = false
    /// 安装进行到哪一步，更新窗口（`UpdateWindowContent`）据此从介绍换成进度。
    private(set) var step: InstallStep?

    /// 菜单栏图标要不要加小圆点（#85）：有可以安装的新版本，又没有在后台自动安装它。
    var showsBadge: Bool { available != nil && !isAutoInstalling }
    /// `showsBadge` 可能变了，`AppDelegate` 据此换菜单栏图标。
    @ObservationIgnored var onBadgeChange: () -> Void = {}
    /// 自动安装等的空闲（#86）：面板、Paste Stack 都关着，`idleThreshold` 以上没有键盘鼠标操作。粘贴、转换都在面板开着时
    /// 或者刚按过键时发生，所以不另外看。
    nonisolated static func isIdle(panelVisible: Bool, pasteStackActive: Bool, secondsSinceInput: TimeInterval) -> Bool {
        !panelVisible && !pasteStackActive && secondsSinceInput >= idleThreshold
    }

    /// 多久没有键盘鼠标操作算空闲。
    nonisolated static let idleThreshold: TimeInterval = 5 * 60

    /// Mac 现在空闲、可以换应用重新打开了吗（#86），`AppDelegate` 按 `isIdle(panelVisible:…)` 接上。
    @ObservationIgnored var isIdle: () -> Bool = { false }
    /// 用户在电脑前（刚有过键盘鼠标操作）：自动安装失败的警告等到这时再弹，不在用户离开时弹。
    @ObservationIgnored var userIsBack: () -> Bool = { true }
    /// 等空闲时每隔多久看一次。测试设成 nil，自己调用 `tick()`。
    @ObservationIgnored var idleCheckInterval: TimeInterval? = 30

    enum InstallStep: Equatable {
        /// 正在下载 DMG：已经读到的字节数、总大小（服务器没给时为 nil）。
        case downloading(received: Int64, total: Int64?)
        /// 下载完了，正在检查安装包里的应用（换不了应用、只把安装包交给用户时）。
        case checking
        /// 下载完了，正在验证、挂载、换应用。这一步不能取消。
        case installing
    }

    /// 自动安装下载好、验过签名、等空闲时安装的安装包（#86）。
    struct PendingInstall {
        let release: UpdateRelease
        let dmg: URL
        let directory: URL
    }

    /// 下载、换应用、重新打开这几件事。测试换掉它们，不联网、不碰应用。
    struct Actions {
        /// 下载 DMG 和签名，验过签名后写进目录，返回 DMG 的位置。
        var download: @MainActor (UpdateRelease, URL, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL
        /// 在后台线程上从 DMG 里取出应用、检查、换掉正在运行的应用。
        var install: @Sendable (URL, AppVersion) throws -> Void
        /// 只检查 DMG 里的应用，不换（「下载安装包」）。
        var inspect: @Sendable (URL, AppVersion) throws -> Void
        /// 发布页上的「这一版的变化」（#88）。
        var whatsNew: @MainActor (UpdateRelease) async -> WhatsNew?
        /// 换好应用以后退出、重新打开新的。
        var relaunch: @MainActor () -> Void
        /// 这台 Mac 上换不了应用的原因，能换时为 nil。
        var unavailableReason: @MainActor () -> String?
    }

    /// 正在进行的检查，测试等它结束。
    @ObservationIgnored private(set) var checking: Task<Void, Never>?
    /// 正在进行的后台下载或安装（#86），测试等它结束。
    @ObservationIgnored private(set) var autoTask: Task<Void, Never>?
    @ObservationIgnored private(set) var pending: PendingInstall?
    /// 自动安装时签名或安装包不对，等用户回来时弹出的警告（#86）。
    @ObservationIgnored private(set) var pendingWarning: (release: UpdateRelease, error: UpdateError)?
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var offerTask: Task<Void, Never>?
    @ObservationIgnored private var window: UpdateWindow?
    @ObservationIgnored private var idleTimer: Timer?

    @ObservationIgnored private let settings: Settings
    /// 查最新的发布。测试替换它，不联网。
    @ObservationIgnored private let latest: @MainActor () async throws -> UpdateRelease?
    @ObservationIgnored private var actions: Actions
    @ObservationIgnored private let current: AppVersion?
    @ObservationIgnored private let variant: AppVariant
    @ObservationIgnored private let toast: Toast

    init(
        settings: Settings,
        toast: Toast,
        client: UpdateClient = UpdateClient(),
        installer: UpdateInstaller = UpdateInstaller(app: Bundle.main.bundleURL),
        current: AppVersion? = .current,
        variant: AppVariant = .current,
        actions: Actions? = nil,
        latest: (@MainActor () async throws -> UpdateRelease?)? = nil
    ) {
        self.settings = settings
        self.toast = toast
        self.latest = latest ?? { try await client.latest() }
        self.actions = actions ?? Actions(
            download: { release, directory, progress in try await client.download(release, into: directory, progress: progress) },
            install: { dmg, version in try installer.install(dmg: dmg, expecting: version) },
            inspect: { dmg, version in try UpdateInstaller.inspect(dmg: dmg, expecting: version) },
            whatsNew: { release in try? await client.whatsNew(for: release) },
            relaunch: { Updater.relaunch(app: installer.app) },
            unavailableReason: { installer.unavailableReason }
        )
        self.current = current
        self.variant = variant
    }

    /// 自动检查：只有发布版、打开了自动检查、距上次满一天时才查。
    func checkIfDue() {
        guard variant == .release, settings.checksForUpdates, UpdateSchedule.isDue(lastCheck: settings.lastUpdateCheck) else { return }
        checking = Task { await check(manual: false) }
    }

    /// 用户点了「检查更新…」。
    func checkNow() {
        checking = Task { await check(manual: true) }
    }

    private func check(manual: Bool) async {
        guard !isChecking, !isInstalling, let current else {
            if manual, current == nil { inform("没有版本号", "这个 PasteMe 不是打包出来的应用，查不了更新。") }
            return
        }
        isChecking = true
        defer { isChecking = false }
        let release: UpdateRelease?
        do {
            release = try await latest()
            settings.lastUpdateCheck = Date()
        } catch {
            NSLog("PasteMe: 检查更新失败：\(error)")
            if manual { inform("检查更新失败", "连不上 GitHub：\(error.localizedDescription)") }
            return
        }
        guard let release, release.isWorthOffering(current: current, skipped: settings.skippedUpdateVersion, manual: manual) else {
            available = nil
            if manual { inform("PasteMe \(current) 已经是最新版本", "") }
            return
        }
        // 没有签名的发布不放进菜单：自动检查不提示，手动检查只警告。
        guard release.canInstall else {
            available = nil
            if manual { warnUnsigned(release) }
            return
        }
        available = release
        if manual {
            offer(release)
        } else if shouldInstallAutomatically(release) {
            installInBackground(release)
        } else if !isAutoInstalling {
            toast.show("PasteMe \(release.version) 可以更新了", detail: "在菜单栏菜单里更新", symbol: "arrow.down.circle")
        }
    }

    /// 打开更新窗口介绍新版本，问要不要安装（#88）。菜单栏菜单的「更新到…」也走这里。
    /// 先取发布页上的「这一版的变化」，取不到时用发布说明里的标题。
    func offer(_ release: UpdateRelease) {
        guard release.canInstall else { return warnUnsigned(release) }
        guard !isInstalling else { window?.show(); return }
        offerTask?.cancel()
        offerTask = Task {
            let changes = await actions.whatsNew(release) ?? WhatsNew.titles(fromReleaseNotes: release.notes)
            guard !Task.isCancelled else { return }
            window?.close()
            let window = UpdateWindow(
                updater: self,
                offer: UpdateOffer(release: release, current: current, changes: changes, unavailableReason: installReason(release))
            )
            self.window = window
            window.show()
        }
    }

    /// 更新窗口里点了「安装并重新打开」或「下载安装包」：同一个窗口换成进度。
    func startInstall(_ release: UpdateRelease) {
        guard !isInstalling else { return }
        installTask = Task { await install(release, replacing: installReason(release) == nil) }
    }

    /// 「跳过这个版本」：自动检查不再提示它，菜单栏的圆点和菜单项去掉。
    func skip(_ release: UpdateRelease) {
        settings.skippedUpdateVersion = release.version.description
        if available?.version == release.version { available = nil }
        if let pending, pending.release.version == release.version {
            discard(pending)
            self.pending = nil
            isAutoInstalling = false
        }
    }

    /// 发布里没有签名：可能不是发布者传的（拿到 GitHub 发布权限的人故意不传 `.sig`），所以不给下载页面，
    /// 免得用户手动装上、在「隐私与安全性」里点「仍要打开」绕过校验。只有手动检查会走到这里。
    private func warnUnsigned(_ release: UpdateRelease) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "PasteMe \(release.version) 没有通过签名校验"
        alert.informativeText = "这次发布缺少发布者的签名，可能不是 PasteMe 的发布者传上去的。请不要下载安装它，等下一个版本，或者到 GitHub Issues 反馈。现在用的 PasteMe 不受影响。"
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "跳过这个版本")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            skip(release)
        }
    }

    /// 这台 Mac 上换不了应用的原因，能换时为 nil。这时只下载、验签，把安装包交给用户手动安装。
    private func installReason(_ release: UpdateRelease) -> String? {
        if variant != .release { return "开发版不自动更新" }
        return actions.unavailableReason()
    }

    /// 下载并验签。`replacing` 时换掉应用、重新打开；否则检查过 DMG 里的应用后放进「下载」文件夹打开。
    ///
    /// 失败时都不给发布页：发布页上的文件没有一个是验过的，让用户去手动下载等于绕过签名。
    private func install(_ release: UpdateRelease, replacing: Bool) async {
        guard !isInstalling else { return }
        isInstalling = true
        step = .downloading(received: 0, total: nil)
        defer {
            isInstalling = false
            step = nil
            installTask = nil
        }
        var verified = false
        do {
            let directory = try Self.makeDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let dmg = try await actions.download(release, directory) { received, total in
                Task { @MainActor [weak self] in self?.downloaded(received, of: total) }
            }
            verified = true
            guard replacing else {
                // 和自动替换一样，先看 DMG 里的应用对不对（bundle id、版本和 tag 一样、codesign），再交给用户。
                step = .checking
                let version = release.version
                let inspect = actions.inspect
                try await Task.detached { try inspect(dmg, version) }.value
                let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let kept = try VerifiedDMG.keep(dmg, in: downloads)
                window?.close()
                NSWorkspace.shared.open(kept)
                return
            }
            step = .installing
            let install = actions.install
            try await Task.detached { try install(dmg, release.version) }.value
        } catch is CancellationError {
            window?.close()
            return
        } catch let error as UpdateError where Self.isRefusal(error) {
            window?.close()
            warn(release, error)
            return
        } catch {
            // 网络、挂载、拷贝、替换出错。不给发布页：手动安装只能走「下载安装包」，它总是先验签、再查内容。
            window?.close()
            NSLog("PasteMe: 更新失败：\(error)")
            inform(verified ? "没有装上 PasteMe \(release.version)" : "没有下载完 PasteMe \(release.version)",
                   "\(error)。现在用的 PasteMe 没有变，稍后再试一次。")
            return
        }
        actions.relaunch()
    }

    /// 签名对不上，或者签名对、里面的应用不对（比如拿一个旧版本的签名包顶着新的 tag）：不安装，也不再自动试。
    private static func isRefusal(_ error: UpdateError) -> Bool {
        switch error {
        case .badSignature, .unexpectedApp: true
        default: false
        }
    }

    /// 签名只覆盖这一个文件，发布页上的别的文件没签过，所以也不给发布页。
    private func warn(_ release: UpdateRelease, _ error: UpdateError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if case .unexpectedApp(let reason) = error {
            alert.messageText = "PasteMe \(release.version) 的安装包不对"
            alert.informativeText = "\(reason)，没有安装。请不要手动下载安装这一版。现在用的 PasteMe 没有变。"
        } else {
            alert.messageText = "PasteMe \(release.version) 没有通过签名校验"
            alert.informativeText = "下载的安装包和发布者的签名对不上，没有安装。它可能被人换过，请不要手动下载安装这一版。现在用的 PasteMe 没有变。"
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// 进度是从后台一条条送回主线程的，只往前走，晚到的旧进度不用。
    private func downloaded(_ received: Int64, of total: Int64?) {
        guard case .downloading(let shown, _) = step, received >= shown else { return }
        step = .downloading(received: received, total: total)
    }

    /// 更新窗口里点了取消或关掉了窗口。只有下载时能取消，开始换应用以后不行。
    func cancelInstall() {
        guard case .downloading = step else { return }
        installTask?.cancel()
    }

    // MARK: - 自动安装（#86）

    /// 自动检查查到的版本能不能在后台装：打开了开关、这台 Mac 能换应用、不是自动装失败过的版本、没有在装它。
    private func shouldInstallAutomatically(_ release: UpdateRelease) -> Bool {
        settings.checksForUpdates && settings.installsUpdatesAutomatically
            && installReason(release) == nil
            && settings.refusedAutoInstallVersion != release.version.description
            && pending?.release.version != release.version
            && !isAutoInstalling
    }

    /// 在后台下载、验签，不开窗口、不提示，下载好以后等空闲。
    private func installInBackground(_ release: UpdateRelease) {
        isAutoInstalling = true
        autoTask = Task {
            let directory: URL
            do {
                directory = try Self.makeDirectory()
            } catch {
                autoInstallFailed(release, error)
                return
            }
            do {
                let dmg = try await actions.download(release, directory) { _, _ in }
                if let old = pending { discard(old) }
                pending = PendingInstall(release: release, dmg: dmg, directory: directory)
                startIdleChecks()
            } catch {
                try? FileManager.default.removeItem(at: directory)
                autoInstallFailed(release, error)
            }
        }
    }

    /// 失败时不在用户离开时弹窗。签名、安装包不对：记住这个版本不再自动试，等用户回来弹出警告。
    /// 其余的（网络、挂载、替换）只记日志，下次自动检查时再试；菜单栏照样有圆点，用户可以手动安装。
    private func autoInstallFailed(_ release: UpdateRelease, _ error: Error) {
        isAutoInstalling = false
        if let error = error as? UpdateError, Self.isRefusal(error) {
            settings.refusedAutoInstallVersion = release.version.description
            pendingWarning = (release, error)
            startIdleChecks()
        } else {
            NSLog("PasteMe: 自动安装更新失败，下次自动检查时再试：\(error)")
        }
    }

    /// 每隔一会儿看一次：用户回来了就弹出等着的警告；Mac 空闲了就装好下载好的版本。
    func tick() {
        if let warning = pendingWarning, userIsBack() {
            pendingWarning = nil
            warn(warning.release, warning.error)
        }
        if pending != nil, !isInstalling, isIdle() {
            installPending()
        }
        if pending == nil, pendingWarning == nil {
            idleTimer?.invalidate()
            idleTimer = nil
        }
    }

    private func startIdleChecks() {
        guard idleTimer == nil, let interval = idleCheckInterval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    /// 空闲时换应用、重新打开。新版本启动时按 `updatedFromVersion` 说一声。
    private func installPending() {
        guard let pending else { return }
        self.pending = nil
        isInstalling = true
        let install = actions.install
        autoTask = Task {
            do {
                try await Task.detached { try install(pending.dmg, pending.release.version) }.value
                discard(pending)
                settings.updatedFromVersion = current?.description
                isInstalling = false
                actions.relaunch()
            } catch {
                discard(pending)
                isInstalling = false
                autoInstallFailed(pending.release, error)
            }
        }
    }

    /// 下载好了却一直没有空闲：用户退出 PasteMe 时装上，下次打开就是新版本。在主线程上同步装，换应用只要一两秒。
    func installBeforeQuit() {
        guard let pending, !isInstalling else { return }
        self.pending = nil
        defer { discard(pending) }
        do {
            try actions.install(pending.dmg, pending.release.version)
            settings.updatedFromVersion = current?.description
        } catch let error as UpdateError where Self.isRefusal(error) {
            settings.refusedAutoInstallVersion = pending.release.version.description
        } catch {
            NSLog("PasteMe: 退出时安装更新失败：\(error)")
        }
    }

    /// 刚由自动安装换成了新版本（#86）：说一声「已更新到」，点它打开这一版的发布页。只说一次。返回说了的版本。
    @discardableResult
    func announceUpdateIfNeeded() -> AppVersion? {
        guard let from = settings.updatedFromVersion else { return nil }
        settings.updatedFromVersion = nil
        guard let current, let previous = AppVersion(from), current > previous else { return nil }
        let page = URL(string: "https://github.com/Skjz/pasteMe/releases/tag/v\(current)")!
        toast.show("已更新到 PasteMe \(current)", detail: "点这里看这一版的发布说明", symbol: "checkmark.circle") {
            NSWorkspace.shared.open(page)
        }
        return current
    }

    #if DEBUG
    /// 看外观用（`PASTEME_FAKE_UPDATE=1`）：假装查到了 0.4.0，菜单栏图标加圆点，「更新到…」打开更新窗口，
    /// 变化取应用里的 `WhatsNew.json`。开发版点安装只会下载安装包，地址是假的，下载会失败，不会装上任何东西。
    func pretendAvailable() {
        let page = URL(string: "https://github.com/Skjz/pasteMe/releases")!
        actions.whatsNew = { _ in
            Bundle.main.url(forResource: "WhatsNew", withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap(WhatsNew.parse)
        }
        available = UpdateRelease(version: AppVersion("0.4.0")!, notes: "", page: page, dmg: page, signature: page)
    }
    #endif

    private func discard(_ pending: PendingInstall) {
        try? FileManager.default.removeItem(at: pending.directory)
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PasteMe-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 应用已经换成新的了：交给一个等这个进程结束的 shell 去打开它，然后退出。
    private static func relaunch(app: URL) {
        let script = "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        do {
            try process.run()
        } catch {
            let alert = NSAlert()
            alert.messageText = "PasteMe 已经更新"
            alert.informativeText = "请手动重新打开 PasteMe。"
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private func inform(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
