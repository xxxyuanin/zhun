import AppKit
import CryptoKit
import Foundation

final class AppUpdater: NSObject, URLSessionDownloadDelegate {
    private let userAgent: String
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var workDir: URL?
    private var activeUpdate: UpdateInfo?
    private var targetAppURL: URL?
    private var activeRunID = UUID()
    private var cancelled = false

    private var onStateChange: ((UpdateInstallState) -> Void)?
    private var onReadyToRelaunch: (() -> Void)?

    init(currentVersion: String) {
        self.userAgent = "Zhun/\(currentVersion)"
        super.init()
    }

    static func currentAppBundleURL() -> URL {
        Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func validateInstallTarget(_ targetURL: URL) -> String? {
        guard targetURL.pathExtension.lowercased() == "app" else {
            return L10n.t(
                "当前不是从 .app 应用包运行，无法自动替换更新",
                "Cannot self-update when not running from an .app bundle"
            )
        }
        let path = targetURL.path
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
            return L10n.t(
                "请先将 Zhun.app 移至「应用程序」目录后再使用自动更新",
                "Move Zhun.app to Applications before using in-app updates"
            )
        }
        let fm = FileManager.default
        let parentPath = targetURL.deletingLastPathComponent().path
        guard fm.isWritableFile(atPath: parentPath) && fm.isWritableFile(atPath: path) else {
            return L10n.t(
                "当前安装目录无写入权限，请手动下载替换",
                "No write permission for the current app location; please download manually"
            )
        }
        return nil
    }

    func startUpdate(
        _ update: UpdateInfo,
        targetAppURL: URL = AppUpdater.currentAppBundleURL(),
        onStateChange: @escaping (UpdateInstallState) -> Void,
        onReadyToRelaunch: @escaping () -> Void
    ) {
        guard let downloadURL = update.downloadURL else {
            onStateChange(.failed(L10n.t("该版本未提供安装包，请手动下载", "Release has no zip asset; please download manually")))
            return
        }

        if let targetError = Self.validateInstallTarget(targetAppURL) {
            onStateChange(.failed(targetError))
            return
        }

        cancel()
        let runID = UUID()
        activeRunID = runID
        cancelled = false
        self.activeUpdate = update
        self.targetAppURL = targetAppURL
        self.onStateChange = onStateChange
        self.onReadyToRelaunch = onReadyToRelaunch

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("zhun-update-\(runID.uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            self.workDir = tempRoot
        } catch {
            fail(L10n.t("无法创建临时更新目录：\(error.localizedDescription)", "Could not create temp update directory: \(error.localizedDescription)"))
            return
        }

        notify(.downloading(progress: nil))

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpAdditionalHeaders = ["User-Agent": userAgent]

        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session

        var req = URLRequest(url: downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: req)
        self.downloadTask = task
        task.resume()
    }

    func cancel() {
        cancelled = true
        activeRunID = UUID()
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        cleanupWorkDir()
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard session === self.session, !cancelled else { return }
        if totalBytesExpectedToWrite > 0 {
            let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
            notify(.downloading(progress: ratio))
        } else {
            notify(.downloading(progress: nil))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard session === self.session, !cancelled else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            fail(L10n.t("下载失败（HTTP \(http.statusCode)）", "Download failed (HTTP \(http.statusCode))"))
            return
        }

        guard let workDir = self.workDir,
              let update = self.activeUpdate,
              let targetAppURL = self.targetAppURL else {
            fail(L10n.t("更新状态异常，请重试", "Unexpected updater state; please retry"))
            return
        }

        let zipURL = workDir.appendingPathComponent("Zhun-update.zip")
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: zipURL.path) {
                try fm.removeItem(at: zipURL)
            }
            try fm.moveItem(at: location, to: zipURL)
        } catch {
            fail(L10n.t("保存安装包失败：\(error.localizedDescription)", "Failed to save update archive: \(error.localizedDescription)"))
            return
        }

        let runID = self.activeRunID
        session.finishTasksAndInvalidate()
        self.session = nil
        self.downloadTask = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.verifyAndInstall(runID: runID, zipURL: zipURL, workDir: workDir, update: update, targetAppURL: targetAppURL)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        guard session === self.session else { return }
        let nsErr = error as NSError
        if cancelled || (nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
            cleanupWorkDir()
            notify(.idle)
            return
        }
        fail(L10n.t("下载失败：\(error.localizedDescription)", "Download failed: \(error.localizedDescription)"))
    }

    // MARK: - Verify & Install

    private func verifyAndInstall(runID: UUID, zipURL: URL, workDir: URL, update: UpdateInfo, targetAppURL: URL) {
        guard !cancelled, runID == activeRunID else {
            cleanupWorkDir()
            notify(.idle)
            return
        }

        notify(.verifying)

        // 1. Optional SHA-256 verification against release .sha256 asset
        if let shaURL = update.sha256URL {
            do {
                let expected = try fetchExpectedSHA256(from: shaURL)
                let actual = try computeSHA256(of: zipURL)
                guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                    fail(L10n.t("安装包 SHA-256 校验失败，已中止更新", "Update SHA-256 checksum mismatch; aborted"))
                    return
                }
            } catch {
                fail(L10n.t("校验安装包失败：\(error.localizedDescription)", "Checksum verification failed: \(error.localizedDescription)"))
                return
            }
        }

        guard !cancelled, runID == activeRunID else {
            cleanupWorkDir()
            notify(.idle)
            return
        }

        // 2. Extract using ditto (preserves macOS bundle metadata & permissions)
        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let extractRes = try runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractDir.path])
            guard extractRes.status == 0 else {
                let detail = extractRes.stderr.isEmpty ? "exit \(extractRes.status)" : extractRes.stderr
                fail(L10n.t("解压安装包失败：\(detail)", "Failed to extract update: \(detail)"))
                return
            }
        } catch {
            fail(L10n.t("解压安装包失败：\(error.localizedDescription)", "Failed to extract update: \(error.localizedDescription)"))
            return
        }

        // 3. Locate and validate Zhun.app bundle
        guard let stagedApp = findAppBundle(in: extractDir) else {
            fail(L10n.t("安装包中未找到 Zhun.app", "Zhun.app not found in update archive"))
            return
        }

        let expectedBundleID = Bundle.main.bundleIdentifier ?? "dev.zhun.macos"
        let stagedInfoURL = stagedApp.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: stagedInfoURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let stagedBundleID = plist["CFBundleIdentifier"] as? String,
              stagedBundleID == expectedBundleID else {
            fail(L10n.t("安装包标识校验不通过，已中止更新", "Bundle identifier mismatch; aborted"))
            return
        }

        let executableName = (plist["CFBundleExecutable"] as? String) ?? "Zhun"
        let executableURL = stagedApp.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            fail(L10n.t("安装包缺少可执行文件", "Update bundle is missing its executable"))
            return
        }

        // Strip quarantine if present and verify code signature
        _ = try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path])
        do {
            let signRes = try runTool("/usr/bin/codesign", ["--verify", "--strict", stagedApp.path])
            guard signRes.status == 0 else {
                let detail = signRes.stderr.isEmpty ? "exit \(signRes.status)" : signRes.stderr
                fail(L10n.t("签名校验失败：\(detail)", "Code signature verification failed: \(detail)"))
                return
            }
        } catch {
            fail(L10n.t("签名校验失败：\(error.localizedDescription)", "Code signature verification failed: \(error.localizedDescription)"))
            return
        }

        guard !cancelled, runID == activeRunID else {
            cleanupWorkDir()
            notify(.idle)
            return
        }

        // 4. Hand off atomic swap + relaunch to detached helper script, then quit current app
        notify(.installing)

        do {
            try launchInstallHelper(
                stagedAppURL: stagedApp,
                targetAppURL: targetAppURL,
                workDir: workDir,
                executableName: executableName
            )
        } catch {
            fail(L10n.t("启动更新安装程序失败：\(error.localizedDescription)", "Failed to launch update installer: \(error.localizedDescription)"))
            return
        }

        // Ownership of workDir is now transferred to the helper script (it removes workDir on exit)
        self.workDir = nil
        DispatchQueue.main.async { [weak self] in
            self?.onReadyToRelaunch?()
        }
    }

    private func fetchExpectedSHA256(from url: URL) throws -> String {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let sem = DispatchSemaphore(value: 0)
        var fetchedData: Data?
        var fetchedResp: URLResponse?
        var fetchedErr: Error?

        let task = URLSession.shared.dataTask(with: req) { data, resp, err in
            fetchedData = data
            fetchedResp = resp
            fetchedErr = err
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 25) == .timedOut {
            task.cancel()
            throw NSError(domain: "ZhunUpdater", code: -1, userInfo: [NSLocalizedDescriptionKey: "SHA-256 request timed out"])
        }
        if let err = fetchedErr {
            throw err
        }
        if let http = fetchedResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "ZhunUpdater", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        guard let data = fetchedData,
              let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "ZhunUpdater", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid SHA-256 file"])
        }

        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = String(token)
            if candidate.count == 64 && candidate.allSatisfy({ $0.isHexDigit }) {
                return candidate
            }
        }
        throw NSError(domain: "ZhunUpdater", code: -3, userInfo: [NSLocalizedDescriptionKey: "SHA-256 digest not found"])
    }

    private func computeSHA256(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func findAppBundle(in directory: URL) -> URL? {
        let direct = directory.appendingPathComponent("Zhun.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "app" {
                return url
            }
        }
        return nil
    }

    private func runTool(_ executablePath: String, _ arguments: [String]) throws -> (status: Int32, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (proc.terminationStatus, stderr)
    }

    private func launchInstallHelper(
        stagedAppURL: URL,
        targetAppURL: URL,
        workDir: URL,
        executableName: String
    ) throws {
        let scriptContent = """
        #!/bin/zsh
        set -eu

        OLD_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        WORK_DIR="$4"
        EXEC_NAME="$5"

        i=0
        while (( i < 100 )); do
            if ! /bin/kill -0 "$OLD_PID" 2>/dev/null; then
                break
            fi
            /bin/sleep 0.15
            i=$(( i + 1 ))
        done
        /bin/sleep 0.3

        PARENT_DIR="${TARGET_APP:h}"
        BASE_NAME="${TARGET_APP:t}"
        NEW_STAGE="${PARENT_DIR}/.${BASE_NAME}.new.$$"
        BACKUP_APP="${PARENT_DIR}/.${BASE_NAME}.backup.$$"

        cleanup() {
            /bin/rm -rf "$NEW_STAGE" "$WORK_DIR" 2>/dev/null || true
        }
        trap cleanup EXIT

        /bin/rm -rf "$NEW_STAGE" "$BACKUP_APP"
        /usr/bin/ditto "$STAGED_APP" "$NEW_STAGE"
        /usr/bin/xattr -dr com.apple.quarantine "$NEW_STAGE" 2>/dev/null || true

        if [[ -e "$TARGET_APP" ]]; then
            /bin/mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if /bin/mv "$NEW_STAGE" "$TARGET_APP"; then
            /bin/rm -rf "$BACKUP_APP" 2>/dev/null || true
        else
            if [[ -e "$BACKUP_APP" && ! -e "$TARGET_APP" ]]; then
                /bin/mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
            fi
            exit 1
        fi

        /usr/bin/touch "$TARGET_APP" 2>/dev/null || true
        if ! /usr/bin/open "$TARGET_APP" 2>/dev/null; then
            "$TARGET_APP/Contents/MacOS/$EXEC_NAME" >/dev/null 2>&1 &
        fi
        """

        let scriptURL = workDir.appendingPathComponent("apply-update.zsh")
        try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/zsh")
        helper.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            stagedAppURL.path,
            targetAppURL.path,
            workDir.path,
            executableName
        ]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    private func notify(_ state: UpdateInstallState) {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(state)
        }
    }

    private func fail(_ message: String) {
        session?.invalidateAndCancel()
        session = nil
        downloadTask = nil
        cleanupWorkDir()
        notify(.failed(message))
    }

    private func cleanupWorkDir() {
        guard let dir = workDir else { return }
        workDir = nil
        try? FileManager.default.removeItem(at: dir)
    }
}
