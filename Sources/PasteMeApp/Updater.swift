import AppKit
import CryptoKit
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
    /// 自动安装等的空闲（#86）：面板、Paste Stack 都关着，没有还在后台算的转换（`busy`，例如大文件的哈希，
    /// 收起面板后还在算），`idleThreshold` 以上没有键盘鼠标操作。粘贴都在面板开着时或者刚按过键时发生，不另外看。
    nonisolated static func isIdle(panelVisible: Bool, pasteStackActive: Bool, busy: Bool, secondsSinceInput: TimeInterval) -> Bool {
        !panelVisible && !pasteStackActive && !busy && secondsSinceInput >= idleThreshold
    }

    /// 多久没有键盘鼠标操作算空闲。
    nonisolated static let idleThreshold: TimeInterval = 5 * 60

    /// Mac 现在空闲、可以换应用重新打开了吗（#86），`AppDelegate` 按 `isIdle(panelVisible:…)` 接上。
    @ObservationIgnored var isIdle: () -> Bool = { false }
    /// 用户在电脑前（刚有过键盘鼠标操作）：自动安装失败的警告、「已更新到」都等到这时再弹，不在用户离开时弹。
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

    /// 自动安装下载好、验过签名、等空闲时安装的安装包（#86）。`digest` 是验过签名后马上算的 SHA-256：
    /// 等空闲的这段时间里只留着文件，安装前再算一次，对不上就不装。
    struct PendingInstall {
        let release: UpdateRelease
        let dmg: URL
        let directory: URL
        let digest: Data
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
        /// 应用在「应用程序」文件夹里（`/Applications` 或 `~/Applications`）。只有这时才自动安装：
        /// 从「下载」文件夹打开的副本虽然换得了，#86 要求照旧只提示。
        var isInApplicationsFolder: @MainActor () -> Bool
    }

    /// 正在进行的检查，测试等它结束。
    @ObservationIgnored private(set) var checking: Task<Void, Never>?
    /// 正在进行的后台下载或安装（#86），测试等它结束。
    @ObservationIgnored private(set) var autoTask: Task<Void, Never>?
    @ObservationIgnored private(set) var pending: PendingInstall?
    /// 已经换好了应用，等空闲时重新打开（#86）：安装的途中用户回来了，不在用户眼前重启。
    @ObservationIgnored private(set) var installedAwaitingRelaunch = false
    /// 刚由自动安装换成了这个版本，等用户回来时说一声「已更新到」。
    @ObservationIgnored private(set) var pendingAnnouncement: AppVersion?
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
            unavailableReason: { installer.unavailableReason },
            isInApplicationsFolder: { UpdateInstaller.isInApplicationsFolder(installer.app) }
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
        // 自动安装时签名或安装包不对的版本（#86）：和没有签名的发布一样，自动检查不再提示，手动检查照样走验签。
        if !manual, settings.refusedAutoInstallVersion == release.version.description {
            available = nil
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
    ///
    /// 更新窗口已经开着（介绍或者进度）时只把它拿到前面，不重建：重建会把正在显示进度的窗口关掉。
    func offer(_ release: UpdateRelease) {
        guard release.canInstall else { return warnUnsigned(release) }
        if let window, isInstalling || window.isVisible {
            window.show()
            return
        }
        guard offerTask == nil else { return }
        offerTask = Task {
            defer { offerTask = nil }
            let changes = await actions.whatsNew(release) ?? WhatsNew.titles(fromReleaseNotes: release.notes)
            if let window, isInstalling || window.isVisible {
                window.show()
                return
            }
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
        // 还在下载的话，下载完时 `stillWanted` 会丢掉它。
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
            warn(version: release.version.description, reason: Self.refusalReason(error))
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

    /// 签名不对时为 nil，安装包里的应用不对时是原因。
    private static func refusalReason(_ error: UpdateError) -> String? {
        if case .unexpectedApp(let reason) = error { return reason }
        return nil
    }

    /// 签名只覆盖这一个文件，发布页上的别的文件没签过，所以也不给发布页。`reason` 为 nil 是签名对不上。
    private func warn(version: String, reason: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let reason {
            alert.messageText = "PasteMe \(version) 的安装包不对"
            alert.informativeText = "\(reason)，没有安装。请不要手动下载安装这一版。现在用的 PasteMe 没有变。"
        } else {
            alert.messageText = "PasteMe \(version) 没有通过签名校验"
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

    /// 自动检查查到的版本能不能在后台装：打开了开关、应用在「应用程序」文件夹里而且换得了、不是自动装失败过的版本、
    /// 没有在装它。
    private func shouldInstallAutomatically(_ release: UpdateRelease) -> Bool {
        stillWanted(release)
            && installReason(release) == nil
            && actions.isInApplicationsFolder()
            && pending?.release.version != release.version
            && !isAutoInstalling
            && !installedAwaitingRelaunch
    }

    /// 下载好了、要装之前再问一次：用户可能在这期间关掉了自动安装或自动检查，或者跳过了这个版本。
    private func stillWanted(_ release: UpdateRelease) -> Bool {
        let version = release.version.description
        return settings.checksForUpdates && settings.installsUpdatesAutomatically
            && settings.skippedUpdateVersion != version
            && settings.refusedAutoInstallVersion != version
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
                let digest = try Self.digest(of: dmg)
                guard stillWanted(release) else {
                    try? FileManager.default.removeItem(at: directory)
                    isAutoInstalling = false
                    return
                }
                if let old = pending { discard(old) }
                pending = PendingInstall(release: release, dmg: dmg, directory: directory, digest: digest)
                startIdleChecks()
            } catch {
                try? FileManager.default.removeItem(at: directory)
                autoInstallFailed(release, error)
            }
        }
    }

    /// 用户关掉了自动安装（或自动检查）：丢掉已经下好的安装包，回到普通的提示，菜单栏出现圆点。
    func cancelAutomaticInstall() {
        if let pending {
            discard(pending)
            self.pending = nil
        }
        isAutoInstalling = false
    }

    /// 失败时不在用户离开时弹窗。签名、安装包不对：记住这个版本不再自动试、自动检查也不再提示它，
    /// 警告存进设置，等用户回来再弹（中间退出了，下次打开接着等）。
    /// 其余的（网络、挂载、替换）只记日志，下次自动检查时再试；菜单栏照样有圆点，用户可以手动安装。
    private func autoInstallFailed(_ release: UpdateRelease, _ error: Error) {
        isAutoInstalling = false
        if let error = error as? UpdateError, Self.isRefusal(error) {
            refuse(release.version.description, reason: Self.refusalReason(error))
        } else {
            NSLog("PasteMe: 自动安装更新失败，下次自动检查时再试：\(error)")
        }
    }

    private func refuse(_ version: String, reason: String?) {
        settings.refusedAutoInstallVersion = version
        settings.pendingRefusalWarning = true
        settings.refusedAutoInstallReason = reason
        if available?.version.description == version { available = nil }
        startIdleChecks()
    }

    /// 启动时接着上次没做完的事：没弹的警告、刚换好版本以后的「已更新到」。用户在电脑前时马上做，否则等 `tick()`。
    func resumeAfterLaunch() {
        if let from = settings.updatedFromVersion {
            settings.updatedFromVersion = nil
            if let current, let previous = AppVersion(from), current > previous {
                pendingAnnouncement = current
            }
        }
        if pendingAnnouncement != nil || settings.pendingRefusalWarning {
            tick()
            startIdleChecks()
        }
    }

    /// 每隔一会儿看一次：用户回来了就说「已更新到」、弹出等着的警告；Mac 空闲了就装好下载好的版本，或者重新打开已经换好的。
    func tick() {
        if userIsBack() {
            if let version = pendingAnnouncement {
                pendingAnnouncement = nil
                announce(version)
            }
            if settings.pendingRefusalWarning, let version = settings.refusedAutoInstallVersion {
                settings.pendingRefusalWarning = false
                warn(version: version, reason: settings.refusedAutoInstallReason)
            }
        }
        if let pending, !stillWanted(pending.release) {
            cancelAutomaticInstall()
        }
        if !isInstalling, isIdle() {
            if installedAwaitingRelaunch {
                actions.relaunch()
            } else if pending != nil {
                installPending()
            }
        }
        if pending == nil, !installedAwaitingRelaunch, pendingAnnouncement == nil, !settings.pendingRefusalWarning {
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

    /// 空闲时换应用。换应用前先记下正在用的版本，新版本启动时据此说「已更新到」；换完再看一次是不是还空闲，
    /// 用户在这期间回来了就不重启，等下次空闲或退出。
    private func installPending() {
        guard let pending else { return }
        self.pending = nil
        isInstalling = true
        settings.updatedFromVersion = current?.description
        let install = actions.install
        autoTask = Task {
            defer { isInstalling = false }
            do {
                try Self.checkDigest(pending)
                try await Task.detached { try install(pending.dmg, pending.release.version) }.value
                discard(pending)
            } catch {
                discard(pending)
                settings.updatedFromVersion = nil
                autoInstallFailed(pending.release, error)
                return
            }
            if isIdle() {
                actions.relaunch()
            } else {
                installedAwaitingRelaunch = true
                startIdleChecks()
            }
        }
    }

    /// 有下载好、还没装的安装包。退出时据此决定要不要先装。
    var hasPendingInstall: Bool { pending != nil }

    /// 下载好了却一直没有空闲：用户退出 PasteMe 时装上，下次打开就是新版本。在后台装，最多等 `timeout` 秒，
    /// 挂载卡住时也不会让 PasteMe 一直退不出去。
    func installBeforeQuit(timeout: TimeInterval = 60) async {
        guard let pending, !isInstalling else { return }
        guard stillWanted(pending.release) else {
            cancelAutomaticInstall()
            return
        }
        self.pending = nil
        isInstalling = true
        defer { isInstalling = false }
        settings.updatedFromVersion = current?.description
        let install = actions.install
        let result = await Self.run(timeout: timeout) {
            try Self.checkDigest(pending)
            try install(pending.dmg, pending.release.version)
        }
        switch result {
        case .success?:
            discard(pending)
        case .failure(let error)?:
            discard(pending)
            settings.updatedFromVersion = nil
            if let error = error as? UpdateError, Self.isRefusal(error) {
                settings.refusedAutoInstallVersion = pending.release.version.description
                settings.pendingRefusalWarning = true
                settings.refusedAutoInstallReason = Self.refusalReason(error)
            } else {
                NSLog("PasteMe: 退出时安装更新失败：\(error)")
            }
        case nil:
            // 超时：装到哪一步不知道。`updatedFromVersion` 留着，下次打开时版本没变就不会说「已更新到」。
            NSLog("PasteMe: 退出时安装更新超过 \(Int(timeout)) 秒，先退出")
        }
    }

    /// 在 GCD 的后台队列上做会阻塞的 `work`，最多等 `timeout` 秒；超时返回 nil，`work` 留在后台接着做。
    /// 不放进 Swift 并发的线程池：挂载卡住时会一直占着一个线程，线程池满了连计时都排不上。
    private nonisolated static func run(
        timeout: TimeInterval,
        _ work: @escaping @Sendable () throws -> Void
    ) async -> Result<Void, Error>? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                once.resume(Result { try work() })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.resume(nil)
            }
        }
    }

    private nonisolated static func digest(of file: URL) throws -> Data {
        Data(SHA256.hash(data: try Data(contentsOf: file)))
    }

    /// 安装前核对等空闲时留着的安装包没有被换过。
    private nonisolated static func checkDigest(_ pending: PendingInstall) throws {
        guard try digest(of: pending.dmg) == pending.digest else {
            throw UpdateError.commandFailed("安装包在等待安装时被改过")
        }
    }

    /// 「已更新到」：点它打开这一版的发布页。
    private func announce(_ version: AppVersion) {
        let page = URL(string: "https://github.com/Skjz/pasteMe/releases/tag/v\(version)")!
        toast.show("已更新到 PasteMe \(version)", detail: "点这里看这一版的发布说明", symbol: "checkmark.circle") {
            NSWorkspace.shared.open(page)
        }
    }

    #if DEBUG
    /// 看外观用（`PASTEME_FAKE_UPDATE=1`）：假装查到了 0.4.0，菜单栏图标加圆点，「更新到…」打开更新窗口，
    /// 变化取应用里的 `WhatsNew.json`。开发版点安装只会下载安装包，地址是 `.invalid` 的，马上失败，不会装上任何东西。
    func pretendAvailable() {
        // `.invalid` 不会解析到任何主机，点安装时下载马上失败，不联网。
        let page = URL(string: "https://pasteme.invalid/PasteMe-0.4.0.dmg")!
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

/// 一个 continuation 只能恢复一次：先做完的那个恢复它，后到的什么都不做。
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
