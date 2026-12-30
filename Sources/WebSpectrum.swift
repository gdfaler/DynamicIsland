import AppKit

/// Direct levels from the selected tab. Never changes the player’s audio output.
enum WebSpectrum {
    static var enabled: Bool?
    static let load = (Bundle.main.url(forResource: "WebSpectrum", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "''")
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")

    static let origins = ["music.youtube.com", "www.youtube.com", "youtube.com", "m.youtube.com",
                          "music.yandex.ru", "music.yandex.com", "music.yandex.kz", "music.yandex.by"]
    static let siteCheck = origins.map { "(targetURL starts with \"https://\($0)/\")" }.joined(separator: " or ")
    static func supports(_ browser: Browser) -> Bool { browser == .safari || browser == .chrome }

    // The normal player query can renew the page-side analyzer at no
    // additional IPC cost. Its full script is sent only on first connection.
    private static let jsOrigins = "[" + origins.map { "'https://" + $0 + "'" }.joined(separator: ",") + "]"
    static func discovery(_ browser: Browser, read: String) -> String {
        guard supports(browser), let enabled else { return "set r to (" + browser.run(read) + ")" }
        let version = "(location.hostname.endsWith('youtube.com')&&typeof HTMLMediaElement.prototype.captureStream!=='function'?35:30)"
        let handshake = enabled
            ? "if(!m||m.version!==\(version))return 'island-install';m.refresh();"
            : "m?.detach?.();"
        let probe = "(()=>{if(\(jsOrigins).includes(location.origin)){const m=globalThis.__dynamicIslandWeb29;\(handshake)}return \(read)})()"
        guard enabled else { return "set r to (" + browser.run(probe) + ")" }
        return """
        set r to (\(browser.run(probe)))
        if r is "island-install" then
            set targetURL to URL of tb
            if \(siteCheck) then
                try
                    \(browser.run(load))
                on error number errNum
                    if errNum is -1712 then error number errNum
                end try
                set r to (\(browser.run(read)))
            else
                set r to ""
            end if
        end if
        """
    }

    static func readJS(browser: Browser, key: String) -> String {
        guard !key.isEmpty, BrowserSource.validKey(key) == key else { return "''" }
        // Only a known, advancing media element can report that it needs
        // another audio source. Script failures and stale tabs return no match.
        let direct = supports(browser)
            ? "const r=\(jsOrigins).includes(location.origin)&&globalThis.__dynamicIslandWeb29?.read('\(key)');if(r)return (r==='pause'||(typeof r==='string'&&r[0]==='['))?r:'';"
            : ""
        let verify = BrowserSource.controlJS(
            "if(v.paused||v.ended||v.seeking||!(v.readyState>=3)||v.muted||!(v.volume>0)||!(v.playbackRate>0))return 'pause';return Number.isFinite(v.currentTime)?'unavailable:'+v.currentTime:'';",
            key: key)
        return "(()=>{\(direct)return \(verify)})()"
    }

    static func readScript(browser: Browser, window: Int, tab: Int, key: String) -> String {
        guard !key.isEmpty, key == BrowserSource.validKey(key), window > 0, tab > 0 else { return "" }
        return """
        if application id "\(browser.bundleID)" is not running then return ""
        tell application id "\(browser.bundleID)"
            set tb to tab \(tab) of window \(window)
            return \(browser.run(readJS(browser: browser, key: key)))
        end tell
        """
    }

    static func decode(_ payload: String) -> [[UInt8]]? {
        guard payload.utf8.count <= 256, let frames = try? JSONDecoder().decode([[UInt8]].self, from: Data(payload.utf8)),
              !frames.isEmpty, frames.count <= 10, frames.allSatisfy({ $0.count == 5 }) else { return nil }
        return frames
    }
}
