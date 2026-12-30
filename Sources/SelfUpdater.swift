import AppKit
import CryptoKit
import Security

/// Installs a new version in place: downloads the release archive from this repository's GitHub release, checks it
/// against the SHA-256 GitHub publishes for it, checks that what's inside really is this app at the announced
/// version with an intact signature, and then lets a small shell script swap the bundle once the app has quit and
/// start the new copy.
///
/// The release signing identity is stable across updates. A legacy ad-hoc build has no
/// certificate to compare. An unknown signing identity always stops the update.
final class SelfUpdater: NSObject, URLSessionDownloadDelegate {
    enum Phase {
        case downloading(Double)
        case verifying
        case installing
    }

    private struct Failure: Error { var message: String }

    var onPhase: ((Phase) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var isBusy = false

    private var release: UpdateChecker.Release?
    private var workDirectory: URL?
    private var session: URLSession?

    // MARK: - Can it be done here?

    /// Why an in-place update isn't possible for this copy of the app, or nil when it is.
    static func blocker(for release: UpdateChecker.Release) -> String? {
        guard release.archive != nil, release.sha256 != nil else {
            return L("This release has no verified download — open the release page to update.")
        }
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { return L("DynamicIsland isn't running as an app bundle.") }
        let folder = app.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("build.sh").path) {
            return L("This is a development build — rebuild it with ./build.sh.")
        }
        if FileManager.default.fileExists(atPath: app.path + ".being-installed") ||
            FileManager.default.fileExists(atPath: app.path + ".replaced-by-update") {
            return L("An earlier update is still in progress or needs recovery. Check the update log before trying again.")
        }
        guard FileManager.default.isWritableFile(atPath: folder.path),
              FileManager.default.isWritableFile(atPath: app.path) else {
            return L("DynamicIsland can't change its own folder. Update it from the release page or move it to Applications.")
        }
        return nil
    }

    // MARK: - Download

    func install(_ release: UpdateChecker.Release) {
        guard !isBusy, let archive = release.archive, release.sha256 != nil else { return }
        isBusy = true
        self.release = release
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DynamicIslandUpdate-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return fail(L("Couldn't prepare a folder for the update."))
        }
        workDirectory = directory
        onPhase?(.downloading(0))
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        self.session = session
        session.downloadTask(with: archive).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytes: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        onPhase?(.downloading(expected > 0 ? Double(written) / Double(expected) : 0))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let workDirectory else { return }
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            return fail(L("The download failed."))
        }
        let archive = workDirectory.appendingPathComponent("update.zip")
        do {
            try FileManager.default.moveItem(at: location, to: archive)
        } catch {
            return fail(L("Couldn't save the download."))
        }
        verifyAndInstall(archive)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, isBusy { fail(error.localizedDescription) }
    }

    // MARK: - Check and swap

    private func verifyAndInstall(_ archive: URL) {
        guard let release, let expected = release.sha256, let workDirectory else { return }
        onPhase?(.verifying)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard try Self.sha256(of: archive) == expected else {
                    throw Failure(message: L("The download doesn't match its published checksum, so it was discarded."))
                }
                let extracted = workDirectory.appendingPathComponent("extracted")
                guard Self.run("/usr/bin/ditto", ["-x", "-k", archive.path, extracted.path]) == 0 else {
                    throw Failure(message: L("Couldn't unpack the download."))
                }
                let app = extracted.appendingPathComponent("DynamicIsland.app")
                try Self.validate(app, version: release.version)
                DispatchQueue.main.async { self.swapAndRestart(newApp: app, in: workDirectory) }
            } catch let failure as Failure {
                DispatchQueue.main.async { self.fail(failure.message) }
            } catch {
                DispatchQueue.main.async { self.fail(error.localizedDescription) }
            }
        }
    }

    /// The SHA-256 of a file, as lowercase hex.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The unpacked app must be this app (same bundle identifier) at the announced version, with a runnable
    /// executable and a signature that verifies.
    static func validate(_ app: URL, version: String) throws {
        guard let bundle = Bundle(url: app), let info = bundle.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleExecutable"] as? String == "DynamicIsland",
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure(message: L("The download isn't the expected version of DynamicIsland."))
        }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) == 0 else {
            throw Failure(message: L("The downloaded app's signature is damaged."))
        }
        let identity = try verifySigner(installed: Bundle.main.bundleURL, update: app)
        if case .certificate(let der) = identity {
            // Keep codesign's requirement check across every architecture of the candidate.
            // The leaf selector takes Apple's SHA-1 certificate fingerprint.
            let leaf = Insecure.SHA1.hash(data: der).map { String(format: "%02x", $0) }.joined()
            guard run("/usr/bin/codesign", ["--verify", "--all-architectures", "-R",
                                           "=certificate leaf = H\"\(leaf)\"", app.path]) == 0 else {
                throw Failure(message: L("The download isn't signed by the same developer as this app."))
            }
        }
    }

    enum SigningIdentity: Equatable {
        case adHoc
        case certificate(Data)
    }

    /// The Security framework reports a legacy ad-hoc signature explicitly.
    /// Missing metadata, including an empty certificate chain, is not evidence of one.
    static func signingIdentity(of app: URL) -> SigningIdentity? {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let info = information as? [String: Any],
              let flags = info[kSecCodeInfoFlags as String] as? UInt32 else { return nil }
        if SecCodeSignatureFlags(rawValue: flags).contains(.adhoc) { return .adHoc }
        guard let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return .certificate(SecCertificateCopyData(leaf) as Data)
    }

    @discardableResult
    static func verifySigner(installed: URL, update: URL,
                             read: (URL) -> SigningIdentity? = signingIdentity(of:)) throws -> SigningIdentity {
        guard let current = read(installed), let candidate = read(update) else {
            throw Failure(message: L("Couldn't verify the signing certificates. The installed app was left unchanged."))
        }
        guard current == .adHoc || current == candidate else {
            throw Failure(message: L("The download isn't signed by the same developer as this app."))
        }
        return current
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The installer: arguments are the old app's PID, the new bundle, the installed bundle and the work folder.
    /// Delete the backup only after the same process has stayed up. Roll back a confirmed exit
    /// and preserve both copies if the launch outcome cannot be established.
    /// The outcome is appended to ~/Library/Logs/DynamicIsland-update.log. (The ISLAND_* variables are for tests.)
    static let swapScript = """
        #!/bin/sh
        PID="$1"; NEW="$2"; APP="$3"; WORK="$4"
        OLD="$APP.replaced-by-update"; LOCK="$APP.being-installed"
        STAGE="$LOCK/DynamicIsland.app"
        LOG="${ISLAND_UPDATE_LOG:-$HOME/Library/Logs/DynamicIsland-update.log}"
        BINARY="$APP/Contents/MacOS/DynamicIsland"
        # The file was copied into a fresh staging directory. Match its executable
        # by file identity, even with a non-ASCII path or a second preview running.
        probe_target() {
            PIDS=$(lsof -nP -a -d txt -u "$(id -u)" -t "$BINARY" 2>"$WORK/lookup.err")
            status=$?
            # lsof reports no matches with status 1 and no diagnostics.
            if [ "$status" = 1 ] && [ ! -s "$WORK/lookup.err" ] && [ -z "$PIDS" ]; then return 0; fi
            case "$PIDS" in ''|*[!0-9]*) uncertain ;; esac
            [ "$status" = 0 ] || uncertain
        }
        same_build() {
            cmp -s "$NEW/Contents/Info.plist" "$1/Contents/Info.plist" &&
            cmp -s "$NEW/Contents/MacOS/DynamicIsland" "$1/Contents/MacOS/DynamicIsland"
        }
        finish() {
            case "$WORK" in */DynamicIslandUpdate-*) rm -rf "$WORK" ;; esac
            echo "$(date '+%F %T') $1" >> "$LOG"
            exit "$2"
        }
        uncertain() {
            finish "launch unconfirmed: both copies kept, backup at $OLD" 1
        }
        restore() {
            # Never stop other instances or move the bundle out from under a live process.
            if [ -e "$BINARY" ]; then
                probe_target
                [ -z "$PIDS" ] || uncertain
                if [ -n "$NEWPID" ] && kill -0 "$NEWPID" 2>/dev/null; then uncertain; fi
            fi
            if [ -e "$APP" ]; then
                mv "$APP" "$STAGE" || finish "$1 - FAILED to move the new version, backup kept at $OLD" 1
            fi
            mv "$OLD" "$APP" || finish "$1 - FAILED to put the old version back, it is at $OLD" 1
            open -n "$APP" || finish "previous version restored, could not reopen: $1" 1
            finish "restored the old version: $1" 1
        }

        for i in $(seq 1 ${ISLAND_QUIT_TRIES:-150}); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
        kill -0 "$PID" 2>/dev/null && finish "not installed: the running app did not quit" 1
        # Atomic reservation per installation, including the backup check and rollback.
        mkdir "$LOCK" 2>/dev/null || finish "not installed: cannot reserve $LOCK" 1
        cleanup() {
            if [ "$SWAPPING" = yes ] && [ ! -e "$APP" ]; then mv "$OLD" "$APP"; fi
            rm -rf "$STAGE"
            rmdir "$LOCK"
        }
        trap cleanup EXIT
        trap 'exit 1' HUP INT TERM
        if [ -e "$OLD" ]; then
            open "$APP"
            finish "not installed: an earlier backup is still at $OLD" 1
        fi
        ditto "$NEW" "$STAGE" && same_build "$STAGE" && codesign --verify --deep --strict "$STAGE" ||
            { open "$APP"; finish "not installed: the new version could not be copied" 1; }
        SWAPPING=yes
        mv "$APP" "$OLD" || { open "$APP"; finish "not installed: the old version could not be moved" 1; }
        mv "$STAGE" "$APP" || restore "the new one could not be put in place"
        xattr -dr com.apple.quarantine "$APP" 2>/dev/null
        open -n "$APP" || restore "the new one did not open"
        NEWPID=""
        for i in $(seq 1 ${ISLAND_LAUNCH_TRIES:-300}); do
            probe_target
            NEWPID="$PIDS"
            [ -n "$NEWPID" ] && break
            sleep 0.2
        done
        [ -n "$NEWPID" ] || restore "the new one did not start"
        sleep ${ISLAND_SETTLE:-5}
        probe_target
        [ "$PIDS" = "$NEWPID" ] || restore "the new one did not stay running"
        same_build "$APP" || finish "installed files changed during launch, backup kept at $OLD" 1
        rm -rf "$OLD"
        finish "installed" 0
        """

    /// Hands the swap to a shell script that outlives the app (`swapScript`).
    private func swapAndRestart(newApp: URL, in directory: URL) {
        onPhase?(.installing)
        let script = directory.appendingPathComponent("swap.sh")
        let text = Self.swapScript
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        } catch {
            return fail(L("Couldn't prepare the installer."))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path,
                             Bundle.main.bundleURL.path, directory.path]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return fail(L("Couldn't start the installer.")) }
        NSApp.terminate(nil)
    }

    private func fail(_ message: String) {
        session?.invalidateAndCancel()
        session = nil
        if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
        workDirectory = nil
        isBusy = false
        onFailure?(message)
    }
}
