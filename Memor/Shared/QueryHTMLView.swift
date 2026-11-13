//
//  QueryHTMLView.swift
//  Memor
//
//  Rendering pipeline for query HTML plus the WKWebView wrapper used by study mode and previews.
//

import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

func renderQueryHTMLTemplate(
    _ html: String,
    fieldValuesByName: [String: String],
    booleanFieldNames: Set<String> = []
) -> String {
    fieldValuesByName.reduce(into: html) { renderedHTML, entry in
        let (name, value) = entry
        if booleanFieldNames.contains(name) {
            // Boolean fields are stored as "0"/"1". Three placeholder forms, handled
            // most-specific first (their colon counts make them mutually exclusive):
            //   {{Name:value_if_true:value_if_false}}  -> the chosen branch verbatim
            //   {{Name:bit}}                           -> "1"/"0"
            //   {{Name}}                               -> "true"/"false"
            let isTrue = value == "1"
            renderedHTML = replaceBooleanTernaryPlaceholders(in: renderedHTML, fieldName: name, isTrue: isTrue)
            renderedHTML = renderedHTML.replacingOccurrences(of: "{{\(name):bit}}", with: isTrue ? "1" : "0")
            renderedHTML = renderedHTML.replacingOccurrences(of: "{{\(name)}}", with: isTrue ? "true" : "false")
        } else {
            renderedHTML = renderedHTML.replacingOccurrences(of: "{{\(name)}}", with: value)
        }
    }
}

// Replaces every {{fieldName:value_if_true:value_if_false}} placeholder with the
// branch selected by `isTrue`. The first colon (after the field name) and the
// second colon are separators; any later colons are part of value_if_false. Either
// branch may be empty. Consistent with how the editor recognizes placeholders,
// branch values may not contain `{` or `}`, which also keeps a match from spanning
// across adjacent placeholders.
private func replaceBooleanTernaryPlaceholders(in html: String, fieldName: String, isTrue: Bool) -> String {
    let escapedName = NSRegularExpression.escapedPattern(for: fieldName)
    // true branch: no colon, no braces; false branch: braces excluded, colons kept.
    let pattern = "\\{\\{\(escapedName):([^:{}]*):([^{}]*)\\}\\}"
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return html }

    let nsHTML = html as NSString
    let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
    guard !matches.isEmpty else { return html }

    var result = html
    // Replace from the end so earlier match ranges stay valid as we mutate.
    for match in matches.reversed() {
        let branchRange = match.range(at: isTrue ? 1 : 2)
        let replacement = branchRange.location == NSNotFound ? "" : nsHTML.substring(with: branchRange)
        if let range = Range(match.range, in: result) {
            result.replaceSubrange(range, with: replacement)
        }
    }
    return result
}

func injectQueryCSS(into html: String, appDatabase: AppDatabase, typeCSS: String) throws -> String {
    let globalQueryCSS = try appDatabase.fetchGlobalQueryCSS()
    let cssSegments = [globalQueryCSS, typeCSS].filter { !$0.isEmpty }
    guard !cssSegments.isEmpty else { return html }

    let styleTag = "<style>\n\(cssSegments.joined(separator: "\n\n"))\n</style>"

    if let headRange = html.range(of: "</head>", options: [.caseInsensitive, .backwards]) {
        var updatedHTML = html
        updatedHTML.insert(contentsOf: "\(styleTag)\n", at: headRange.lowerBound)
        return updatedHTML
    }

    return """
        <html>
        <head>
        \(styleTag)
        </head>
        <body>
        \(html)
        </body>
        </html>
        """
}

/// Instance-editor state that rendering uses in place of what the database
/// holds for the instance, so a Query Preview of a draft (Add mode) or of
/// unsaved edits (Edit mode) shows the instance as it will be once saved.
/// Field values ride the StudyQuery itself (`withFieldValues`); these cover
/// the rest. `.none` renders saved state (Study, Search, MCP).
struct QueryRenderOverrides {
    /// The draft's checked collections, for {{#CollectionClasses}}/{{#CollectionIDs}}.
    var collectionIDs: Set<Int64>? = nil
    /// A Person draft's office stints, for the `_offices` element.
    var personOffices: [PersonOfficeDraft]? = nil

    static let none = QueryRenderOverrides()
}

func buildRenderedQuestionHTML(
    appDatabase: AppDatabase,
    query: StudyQuery,
    overrides: QueryRenderOverrides = .none
) throws -> String {
    let previewHTML = try generatePreviewHTMLForQuestion(
        appDatabase: appDatabase,
        questionHTML: query.questionHTML,
        instanceID: query.persistedInstanceID,
        collectionIDsOverride: overrides.collectionIDs
    )
    return try finishRenderedQueryHTML(previewHTML, appDatabase: appDatabase, query: query, overrides: overrides)
}

func buildRenderedAnswerHTML(
    appDatabase: AppDatabase,
    query: StudyQuery,
    overrides: QueryRenderOverrides = .none
) throws -> String {
    let previewHTML = try generatePreviewHTMLForAnswer(
        appDatabase: appDatabase,
        questionHTML: query.questionHTML,
        answerHTML: query.answerHTML,
        instanceID: query.persistedInstanceID,
        collectionIDsOverride: overrides.collectionIDs
    )
    return try finishRenderedQueryHTML(previewHTML, appDatabase: appDatabase, query: query, overrides: overrides)
}

/// The steps shared by question and answer after the global wrapper and
/// instance tokens: `_offices`, {{FieldName}} substitution, then CSS.
private func finishRenderedQueryHTML(
    _ previewHTML: String,
    appDatabase: AppDatabase,
    query: StudyQuery,
    overrides: QueryRenderOverrides
) throws -> String {
    let (substitutedHTML, typeCSS) = try substitutingPersonOffices(
        appDatabase: appDatabase, query: query, html: previewHTML, draftOffices: overrides.personOffices
    )
    let renderedHTML = renderQueryHTMLTemplate(
        substitutedHTML,
        fieldValuesByName: query.fieldValuesByName,
        booleanFieldNames: query.booleanFieldNames
    )
    return try injectQueryCSS(into: renderedHTML, appDatabase: appDatabase, typeCSS: typeCSS)
}

/// `_offices` support for Person queries: the FIRST element with id "_offices"
/// in the authored HTML gets its contents replaced with per-office succession
/// rows (see AppDatabase.renderPersonOfficesElements). Returns the html and the
/// typeCSS to inject — a standard Person query's typeCSS lacks the built-in
/// default CSS that styles the generated .office-succession/.person-* markup,
/// so it is prepended here (built-in Person queries already carry it).
/// `draftOffices` (editor previews) replaces the saved stints.
private func substitutingPersonOffices(
    appDatabase: AppDatabase,
    query: StudyQuery,
    html: String,
    draftOffices: [PersonOfficeDraft]?
) throws -> (html: String, typeCSS: String) {
    // A person: of the Person type or of an extension of it.
    guard query.isPerson, html.contains("_offices") else {
        return (html, query.typeCSS)
    }
    let substituted: String
    if let draftOffices {
        substituted = try appDatabase.renderPersonOfficesElements(in: html, draftOffices: draftOffices)
    } else if let instanceID = query.persistedInstanceID {
        substituted = try appDatabase.renderPersonOfficesElements(in: html, instanceID: instanceID)
    } else {
        // No instance and no draft (not reachable from the editor): leave as typed.
        substituted = html
    }
    let typeCSS = query.personQueryKind == nil
        ? AppDatabase.personBuiltinQueryDefaultCSS + "\n\n" + query.typeCSS
        : query.typeCSS
    return (substituted, typeCSS)
}
let localImageResourceScheme = "flashcards-local-image"
let instanceLinkScheme = "id"

/// Stable base URL for every query `loadHTMLString`. With `baseURL: nil` each
/// query is an about:blank document with an EMPTY registrable domain; the
/// 2026-07-18 session that ran that way spawned a fresh WebContent helper per
/// query load and tore down the old one (64 helpers in 67 minutes; one spawn
/// hit a RunningBoard registration flake and left a permanently blank query).
/// A stable non-empty host makes consecutive loads same-site, and one
/// WebContent process is reused for them. (The exact trigger of the per-load
/// spawn is unconfirmed — a bare loadHTMLString sequence with baseURL nil did
/// not reproduce it in an October 2026 scratch test — so keep the stable base.)
/// Note WebKit's WebProcessCache is disabled for this app regardless (it needs
/// process-swap-on-navigation), so a page-less process is always terminated:
/// hosts must keep their web view MOUNTED to keep its process — see
/// StudyModeView.queryContent.
///
/// - This scheme must NEVER be registered via setURLSchemeHandler: WebKit
///   forces a process swap when navigating to a registered scheme.
/// - Same-origin side effect: all queries/previews share one (in-memory,
///   ephemeral) storage bucket. No app-generated HTML uses storage.
/// - Fallback if the custom scheme ever misbehaves: flip this single line to
///   `URL(string: "https://memor-query.invalid/")!` — decidePolicyFor matches
///   this constant's scheme+host, nothing else changes. Verify local images
///   still render before adopting it.
let queryHTMLBaseURL = URL(string: "memor-query://query/")!

/// The single ephemeral data store shared by every WKWebView in the app (still
/// non-persistent — nothing touches disk). Each `WKWebsiteDataStore.nonPersistent()`
/// call mints a distinct store with its own networking session and defeats WebKit's
/// web-content-process reuse, so per-view stores made every query/preview spawn fresh
/// helper processes — each spawn logging a burst of sandbox XPC-denial noise.
let sharedEphemeralWebsiteDataStore = WKWebsiteDataStore.nonPersistent()

/// Configuration shared by all of Memor's WKWebViews, which only ever render
/// locally generated HTML: the shared ephemeral data store, and no Safari
/// safe-browsing lookups (external links open in the default browser anyway;
/// the lookups just fail against the sandbox and log SafariSafeBrowsing errors).
func makeLocalContentWebViewConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = sharedEphemeralWebsiteDataStore
    configuration.preferences.isFraudulentWebsiteWarningEnabled = false
    // The Play Audio shortcut drives HTMLMediaElement.play() from evaluateJavaScript, i.e. with
    // no in-page user gesture. macOS already defaults this to "none" (iOS defaults to .all);
    // pinned so playback never depends on a platform default. A per-page setting carried by the
    // configuration, so the prewarmed WebContent process cannot hold a stale policy.
    configuration.mediaTypesRequiringUserActionForPlayback = []
    return configuration
}

func parseLinkedInstanceID(from url: URL) -> Int64? {
    guard url.scheme?.lowercased() == instanceLinkScheme else { return nil }
    let prefix = "\(instanceLinkScheme):"
    let absoluteString = url.absoluteString
    guard absoluteString.hasPrefix(prefix) else { return nil }
    let identifier = String(absoluteString.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
    guard !identifier.contains(":") else { return nil }
    return Int64(identifier)
}

func parseLinkedQueryID(from url: URL) -> (instanceID: Int64, queryTypeID: Int64)? {
    guard url.scheme?.lowercased() == instanceLinkScheme else { return nil }
    let prefix = "\(instanceLinkScheme):"
    let absoluteString = url.absoluteString
    guard absoluteString.hasPrefix(prefix) else { return nil }
    let body = String(absoluteString.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
    let parts = body.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2,
          let instanceID = Int64(parts[0]),
          let queryTypeID = Int64(parts[1]) else { return nil }
    return (instanceID, queryTypeID)
}

func rewriteLocalFileResourceURLs(in html: String) -> String {
    // Quote-aware: the terminator depends on how the URL is delimited. Inside a
    // double-quoted attribute (what the editor's Insert Image or Audio inserts) an
    // apostrophe is DATA — file URLs keep `'` literal, and song titles carry them
    // ("Rock 'n' Roll & Blues.mp3") — so only `"` ends the match; inside a
    // single-quoted attribute only `'` does; a bare URL stops at either quote.
    // A match must cover the WHOLE URL: a truncated match leaves the tail spliced
    // back raw, where a later `&` or `%23` becomes a live query/fragment delimiter
    // after the handler's single decode and the file never loads.
    // Raw string: `\s` reaches ICU as the whitespace class. (It was `\\s` — a
    // literal backslash plus the letter s — which truncated every match at the
    // first "s" in the path; the rewrite only worked because the un-encoded
    // tail happened to reassemble after the substitution.)
    let pattern = #"(?<=")file://[^"\s>]+|(?<=')file://[^'\s>]+|file://[^"'\s>]+"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
        return html
    }

    let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
    let matches = regex.matches(in: html, range: nsRange)
    guard !matches.isEmpty else { return html }

    var rewrittenHTML = html
    for match in matches.reversed() {
        guard let range = Range(match.range, in: rewrittenHTML) else { continue }
        let originalURLString = String(rewrittenHTML[range])
        // The file URL travels as ONE query-item value. `.urlQueryAllowed` leaves the
        // query delimiters `&`, `+` and `=` literal, so "Rock & Roll.mp3" used to split
        // the value at the "&" (URLComponents.queryItems saw a stray "Roll.mp3" item)
        // and the handler failed the read. Subtracting just those three keeps the
        // encoding ASCII-preserving; the handler decodes via queryItems as before.
        let allowedCharacters = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+="))
        guard let encodedURLString = originalURLString.addingPercentEncoding(withAllowedCharacters: allowedCharacters) else {
            continue
        }

        let replacement = "\(localImageResourceScheme)://resource?url=\(encodedURLString)"
        rewrittenHTML.replaceSubrange(range, with: replacement)
    }

    return rewrittenHTML
}

/// Serves every inserted local file — images and audio alike (the scheme name predates audio).
/// Responses carry HTTP semantics: WebKit's AVFoundation-backed `<audio>` loader issues
/// `Range: bytes=…` requests and reads `Content-Range` to place the bytes, so a satisfiable single
/// range is answered 206, an unsatisfiable one 416, and everything else (images never send Range)
/// 200 with the whole file plus `Accept-Ranges: bytes`. Only the requested slice is read, under the
/// re-asserted security scope. Delivery stays fully synchronous inside `start`, which is the only
/// reason the empty `stop` below is safe.
final class LocalImageURLSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard
            let requestURL = urlSchemeTask.request.url,
            let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
            let originalURLString = components.queryItems?.first(where: { $0.name == "url" })?.value,
            let fileURL = URL(string: originalURLString),
            fileURL.isFileURL
        else {
            urlSchemeTask.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
            return
        }

        let rangeHeader = urlSchemeTask.request.value(forHTTPHeaderField: "Range")
        do {
            // Re-assert the security scope around the read via AppDatabase rather than reading
            // directly: the scopes started at launch can lapse after sleep/idle, which would
            // otherwise break rendering of already-inserted files. Falls back to an unscoped read
            // when no AppDatabase is available (e.g. draft previews) or the file needs no scope.
            let slice = try Self.withScopedAccess(to: fileURL) { url in
                try LocalFileSlice.read(from: url, rangeHeader: rangeHeader)
            }
            let mimeType = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            var headers: [String: String] = [
                "Content-Type": mimeType,
                "Accept-Ranges": "bytes",
                "Content-Length": String(slice.data.count),
            ]
            let statusCode: Int
            switch slice.kind {
            case .whole:
                statusCode = 200
            case .partial(let range) where !slice.data.isEmpty:
                statusCode = 206
                // From the bytes ACTUALLY read: a short read (file truncated between sizing and
                // reading) must never yield a Content-Range that contradicts Content-Length.
                headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.lowerBound + slice.data.count - 1)/\(slice.totalLength)"
            case .partial, .unsatisfiable:
                statusCode = 416
                headers["Content-Range"] = "bytes */\(slice.totalLength)"
            }
            guard let response = HTTPURLResponse(
                url: requestURL,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ) else {
                urlSchemeTask.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse))
                return
            }
            urlSchemeTask.didReceive(response)
            if !slice.data.isEmpty, urlSchemeTask.request.httpMethod?.uppercased() != "HEAD" {
                urlSchemeTask.didReceive(slice.data)
            }
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(error)
        }
    }

    // Intentionally empty: `start` delivers the whole response synchronously before returning, so
    // no task is ever in flight when WebKit asks to stop one. Any move to asynchronous or chunked
    // delivery must track stopped tasks — `didReceive`/`didFinish` on a stopped task raises.
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static func withScopedAccess<T>(to fileURL: URL, _ body: (URL) throws -> T) throws -> T {
        if let appDatabase = AppDatabase.shared {
            return try appDatabase.withSecurityScopedFileAccess(at: fileURL, body)
        }
        return try body(fileURL)
    }
}

/// One response body for the local-file scheme handler: the whole file, one satisfiable byte
/// range, or nothing (unsatisfiable). Range parsing follows RFC 7233 §2.1 for a single `bytes=`
/// spec. Expected outputs for an N-byte file — the spec this was written against:
///   no header / `bytes=5-2` (malformed) → 200 whole;  `bytes=0-1` → 206 `0-1/N`;
///   `bytes=0-` → 206 `0-(N-1)/N`;  `bytes=-1024` → 206 `max(0,N-1024)-(N-1)/N`;
///   `bytes=-0` → 416 `*/N`;  `bytes=N-` → 416 `*/N`.
private struct LocalFileSlice {
    enum Kind {
        case whole
        /// Half-open, non-empty, within 0..<totalLength — never a negative lower bound
        /// (`UInt64(negative)` would trap on the main thread inside `start`).
        case partial(Range<Int>)
        case unsatisfiable
    }

    let kind: Kind
    let totalLength: Int
    let data: Data

    /// Opens the file (throwing on a permission failure — the scoped-access tiers rely on that
    /// to fall through), sizes it, and reads only what the Range header asks for.
    static func read(from url: URL, rangeHeader: String?) throws -> LocalFileSlice {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let totalLength = try Int(handle.seekToEnd())
        let kind = parseRange(rangeHeader, totalLength: totalLength)
        switch kind {
        case .whole:
            try handle.seek(toOffset: 0)
            return LocalFileSlice(kind: kind, totalLength: totalLength, data: try handle.readToEnd() ?? Data())
        case .partial(let range):
            try handle.seek(toOffset: UInt64(range.lowerBound))
            return LocalFileSlice(kind: kind, totalLength: totalLength, data: try handle.read(upToCount: range.count) ?? Data())
        case .unsatisfiable:
            return LocalFileSlice(kind: kind, totalLength: totalLength, data: Data())
        }
    }

    /// Single `bytes=start-end` / `bytes=start-` / `bytes=-suffix` (the first spec of a multi-range
    /// request; WebKit's media loader sends one). A malformed header is ignored (whole file), as an
    /// HTTP server would; a range starting past EOF, a zero suffix, or an empty file with any range
    /// is unsatisfiable; a suffix longer than the file means the whole file, served as a 206.
    static func parseRange(_ header: String?, totalLength: Int) -> Kind {
        guard let header else { return .whole }
        let spec = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard spec.hasPrefix("bytes=") else { return .whole }
        let firstSpec = spec.dropFirst("bytes=".count)
            .split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let parts = firstSpec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return .whole }
        guard totalLength > 0 else { return .unsatisfiable }

        if parts[0].isEmpty {
            // Suffix form: the last N bytes.
            guard let suffix = Int(parts[1]) else { return .whole }
            guard suffix > 0 else { return .unsatisfiable }
            return .partial(max(0, totalLength - suffix)..<totalLength)
        }
        guard let start = Int(parts[0]), start >= 0 else { return .whole }
        guard start < totalLength else { return .unsatisfiable }
        let end: Int
        if parts[1].isEmpty {
            end = totalLength - 1
        } else {
            guard let requestedEnd = Int(parts[1]), requestedEnd >= start else { return .whole }
            end = min(requestedEnd, totalLength - 1)
        }
        return .partial(start..<(end + 1))
    }
}

struct QueryHTMLView: NSViewRepresentable {
    let html: String
    var disableUserInteraction: Bool = false
    var onInstanceLinkActivated: ((Int64) -> Void)? = nil
    var onQueryLinkActivated: ((Int64, Int64) -> Void)? = nil
    var onContentCommitted: ((String) -> Void)? = nil
    /// True while the host is showing something else over this view (a map query). The
    /// container NSView is then HIDDEN, not merely transparent: a hidden view receives no
    /// tracking-area or cursor-update events, is excluded from hit-testing, and gives up first
    /// responder, while its page and WebContent process stay alive (that is the whole point
    /// of keeping it mounted — see StudyModeView.queryContent). SwiftUI's `.opacity(0)` alone
    /// leaves the NSView non-hidden with WKWebView's mouse-moved tracking area active, and
    /// WebKit (through the build on macOS 26.4) answers every move over the covered blank
    /// page with a SetCursor(arrow) it applies without a hit test — stomping the
    /// pointing-hand cursor the reverse map queries set on hover.
    var isObscured: Bool = false
    /// Runs on WebKit's context menu just before it opens, to add items (the
    /// "Quick Graph" submenu in Study mode and the Query Preview). nil leaves
    /// WebKit's menu alone.
    var contextMenuCustomizer: ((NSMenu) -> Void)? = nil
    /// One-shot "play the FIRST <audio> on the shown page" request, nonce-style like
    /// PointMapQueryView(locatorPulseID:): each fresh UUID plays once (restarting from 0),
    /// nil or an unchanged value does nothing. Rides updateNSView without a reload because
    /// loadHTML dedupes unchanged HTML; a request that lands while a new page is still
    /// provisional plays once that page commits. Declared LAST so every call site can append
    /// it (the memberwise init wants declaration order).
    var playFirstAudioRequestID: UUID? = nil

    func makeNSView(context: Context) -> QueryWebContainerView {
        let view = QueryWebContainerView(disableUserInteraction: disableUserInteraction)
        view.onInstanceLinkActivated = onInstanceLinkActivated
        view.onQueryLinkActivated = onQueryLinkActivated
        view.onContentCommitted = onContentCommitted
        view.contextMenuCustomizer = contextMenuCustomizer
        view.isHidden = isObscured
        // A nonce minted before this container existed is already spent — never replay it on
        // mount. (Study and the Query Preview now keep their web view mounted through map
        // queries, so this is a guard for hosts that mount lazily, not the common path.)
        view.markPlayRequestHandled(playFirstAudioRequestID)
        return view
    }

    func updateNSView(_ containerView: QueryWebContainerView, context: Context) {
        containerView.onInstanceLinkActivated = onInstanceLinkActivated
        containerView.onQueryLinkActivated = onQueryLinkActivated
        containerView.onContentCommitted = onContentCommitted
        containerView.contextMenuCustomizer = contextMenuCustomizer
        // Un-hide BEFORE loading so the next HTML page loads into a visible view (a hidden
        // view still loads and commits — WebKit just marks the page not visible).
        containerView.isHidden = isObscured
        containerView.loadHTML(html)
        if let playFirstAudioRequestID {
            containerView.requestPlayFirstAudio(id: playFirstAudioRequestID)
        }
    }
}

/// A WKWebView whose context menu a host can extend: `contextMenuCustomizer`
/// runs on WebKit's own menu just before it opens.
class CustomizableContextMenuWKWebView: WKWebView {
    var contextMenuCustomizer: ((NSMenu) -> Void)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        contextMenuCustomizer?(menu)
    }
}

private final class NonFirstResponderWKWebView: CustomizableContextMenuWKWebView {
    override var acceptsFirstResponder: Bool { false }
}

final class QueryWebContainerView: NSView {
    private let webView: CustomizableContextMenuWKWebView
    private let imageSchemeHandler = LocalImageURLSchemeHandler()
    private let navigationDelegate = QueryWebNavigationDelegate()
    private var lastLoadedHTML: String?

    // Play-audio request state (see QueryHTMLView.playFirstAudioRequestID).
    private var lastHandledPlayRequestID: UUID?
    private var hasPendingPlayRequest = false
    private var windowWillCloseObserver: NSObjectProtocol?

    // Recovery state. Every startLoad bumps loadGeneration (staleness token for
    // the timers) and records the WKNavigation returned by loadHTMLString (the
    // identity token for delegate callbacks — failures of cancelled link-click
    // navigations must not trigger recovery of the page load).
    private var currentNavigation: WKNavigation?
    private var loadGeneration = 0
    private var hasCommittedCurrentLoad = false
    private var currentLoadStartedAt: Date?
    private var retryCount = 0
    private var commitWatchdog: DispatchWorkItem?
    private var pendingRetry: DispatchWorkItem?
    private var didBecomeActiveObserver: NSObjectProtocol?

    private static let maxAutomaticRetries = 3
    private static let commitTimeout: TimeInterval = 5
    private static let retryDelays: [TimeInterval] = [0.25, 1.0, 4.0]

    var onInstanceLinkActivated: ((Int64) -> Void)? {
        didSet {
            navigationDelegate.onInstanceLinkActivated = onInstanceLinkActivated
        }
    }
    var onQueryLinkActivated: ((Int64, Int64) -> Void)? {
        didSet {
            navigationDelegate.onQueryLinkActivated = onQueryLinkActivated
        }
    }
    /// Fired on didCommit of each page load with the HTML that committed
    /// (empty string for blank loads). Hosts use it to keep a progress
    /// indicator up until real content is actually painting, and the launch
    /// pre-warm uses it to release its webview once the process is warm.
    var onContentCommitted: ((String) -> Void)?
    /// Extends WebKit's context menu (see CustomizableContextMenuWKWebView).
    var contextMenuCustomizer: ((NSMenu) -> Void)? {
        didSet {
            webView.contextMenuCustomizer = contextMenuCustomizer
        }
    }

    init(disableUserInteraction: Bool = false) {
        let configuration = makeLocalContentWebViewConfiguration()
        configuration.setURLSchemeHandler(imageSchemeHandler, forURLScheme: localImageResourceScheme)
        if disableUserInteraction {
            webView = NonFirstResponderWKWebView(frame: .zero, configuration: configuration)
        } else {
            webView = CustomizableContextMenuWKWebView(frame: .zero, configuration: configuration)
        }

        super.init(frame: .zero)

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        // Safari ▸ Develop ▸ <Mac> ▸ Memor: the Network tab is the only place to see each
        // local-file request's Range header and the handler's 206/Content-Range answer.
        webView.isInspectable = true
        #endif
        webView.navigationDelegate = navigationDelegate

        navigationDelegate.onNavigationCommitted = { [weak self] navigation in
            guard let self, navigation === self.currentNavigation else { return }
            self.hasCommittedCurrentLoad = true
            // A committed load restores the full recovery budget — this is what
            // lets WebKit's occasional memory-budget kill of the (long-lived,
            // shared) WebContent process act as a self-recovering recycle.
            self.retryCount = 0
            self.commitWatchdog?.cancel()
            // A Play Audio request that arrived while this page was provisional runs now
            // that the new document exists (the script itself waits for DOMContentLoaded
            // if parsing is still under way).
            if self.hasPendingPlayRequest {
                self.hasPendingPlayRequest = false
                self.evaluatePlayFirstAudio()
            }
            self.onContentCommitted?(self.lastLoadedHTML ?? "")
        }
        navigationDelegate.onNavigationFailed = { [weak self] navigation, error in
            guard let self, navigation === self.currentNavigation else { return }
            let nsError = error as NSError
            // Superseded loads (NSURLErrorCancelled) and policy-cancelled
            // navigations (WebKit 102, "frame load interrupted") are not
            // failures; retrying on them would reload the query under the user.
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
            self.scheduleRetry()
        }
        navigationDelegate.onWebContentProcessTerminated = { [weak self] in
            self?.scheduleRetry()
        }
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.retryIfLoadNeverCommitted()
        }

        addSubview(webView)

        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        commitWatchdog?.cancel()
        pendingRetry?.cancel()
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        }
        if let windowWillCloseObserver {
            NotificationCenter.default.removeObserver(windowWillCloseObserver)
        }
    }

    func loadHTML(_ html: String) {
        // SwiftUI calls updateNSView (and thus loadHTML) on every unrelated state
        // change; reloading the same page would tear it down and re-commit it,
        // flashing its images as they re-fetch through the local-image scheme handler.
        guard html != lastLoadedHTML else { return }
        lastLoadedHTML = html
        // A Play Audio request aimed at the previous page must not fire on this one. Cleared
        // here rather than in startLoad so recovery retries of the SAME page keep it.
        hasPendingPlayRequest = false
        retryCount = 0
        startLoad(html)
    }

    // MARK: Play Audio (first <audio> on the shown page)

    /// Seeds the last-handled id so a request minted before this container existed is not
    /// replayed on mount (see QueryHTMLView.makeNSView).
    func markPlayRequestHandled(_ id: UUID?) {
        lastHandledPlayRequestID = id
    }

    /// (Re)starts the FIRST <audio> in document order — only that one when there are several.
    /// If a new page is still provisional the request is parked and flushed on didCommit;
    /// evaluating now would target the OLD document.
    func requestPlayFirstAudio(id: UUID) {
        guard id != lastHandledPlayRequestID else { return }
        lastHandledPlayRequestID = id
        if hasCommittedCurrentLoad {
            evaluatePlayFirstAudio()
        } else {
            hasPendingPlayRequest = true
        }
    }

    private func evaluatePlayFirstAudio() {
        webView.evaluateJavaScript(Self.playFirstAudioScript) { _, error in
            if let error {
                print("Play Audio: JS evaluation failed: \(error)")
            }
        }
    }

    // Restart-from-0 semantics on every press ("hear it again"). Robust to running right after
    // didCommit, before the parser has produced the element: while the document is still
    // loading it defers to DOMContentLoaded. play() returns a promise on WebKit; its rejection
    // (no source, failed load, policy) is swallowed — broken audio must never surface a JS
    // error. Returns 'played' / 'deferred' / 'none' for debugging.
    private static let playFirstAudioScript = #"""
    (function () {
      function playFirst() {
        var el = document.querySelector('audio');
        if (!el) { return 'none'; }
        try { el.currentTime = 0; } catch (e) {}
        var p = el.play();
        if (p && typeof p.catch === 'function') { p.catch(function () {}); }
        return 'played';
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', playFirst, { once: true });
        return 'deferred';
      }
      return playFirst();
    })();
    """#

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowWillCloseObserver {
            NotificationCenter.default.removeObserver(windowWillCloseObserver)
            self.windowWillCloseObserver = nil
        }
        guard let window else {
            // Unmounted (Study exit): nothing may keep playing off-window.
            webView.pauseAllMediaPlayback()
            hasPendingPlayRequest = false
            return
        }
        // The Query Preview is a `Window` scene: closing it orders the window out WITHOUT
        // unmounting its views, so viewDidMoveToWindow(nil) never fires and updateNSView is not
        // guaranteed to run for a closed window. Observe the window's own close instead.
        windowWillCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.webView.pauseAllMediaPlayback()
            self?.hasPendingPlayRequest = false
        }
    }

    // One load attempt — new content or a recovery retry. Recovery calls this
    // directly, bypassing loadHTML's dedup guard: the guard exists to swallow
    // SwiftUI update spam, not to block reloading a blank page.
    private func startLoad(_ html: String) {
        loadGeneration += 1
        hasCommittedCurrentLoad = false
        currentLoadStartedAt = Date()
        pendingRetry?.cancel()
        armCommitWatchdog(forGeneration: loadGeneration)
        currentNavigation = webView.loadHTMLString(
            rewriteLocalFileResourceURLs(in: html),
            baseURL: queryHTMLBaseURL
        )
    }

    // A load that never commits fires no delegate callback at all (observed
    // 2026-07-18: a WebContent process RunningBoard never registered — alive
    // but suspended, never painting). This timeout is the only recovery for
    // that case. Staleness is handled by capturing the generation by value; a
    // timer that outlives its load is a no-op.
    private func armCommitWatchdog(forGeneration generation: Int) {
        commitWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.loadGeneration == generation,
                  !self.hasCommittedCurrentLoad else { return }
            self.scheduleRetry()
        }
        commitWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.commitTimeout, execute: work)
    }

    private func scheduleRetry() {
        guard lastLoadedHTML != nil, retryCount < Self.maxAutomaticRetries else { return }
        let delay = Self.retryDelays[retryCount]
        retryCount += 1
        let generation = loadGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.loadGeneration == generation,
                  let html = self.lastLoadedHTML else { return }
            self.startLoad(html)
        }
        pendingRetry?.cancel()
        pendingRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // The 2026-07-18 manual recovery (switch apps and back), automated: if the
    // newest load is uncommitted and stale, returning to the app retries with a
    // fresh budget. Also covers recovery timers deferred by App Nap while the
    // app was inactive. The age check keeps a healthy in-flight load from
    // being clobbered.
    private func retryIfLoadNeverCommitted() {
        guard let html = lastLoadedHTML,
              !hasCommittedCurrentLoad,
              let startedAt = currentLoadStartedAt,
              Date().timeIntervalSince(startedAt) >= Self.commitTimeout else { return }
        retryCount = 0
        startLoad(html)
    }
}

private final class QueryWebNavigationDelegate: NSObject, WKNavigationDelegate {
    var onInstanceLinkActivated: ((Int64) -> Void)?
    var onQueryLinkActivated: ((Int64, Int64) -> Void)?
    var onWebContentProcessTerminated: (() -> Void)?
    var onNavigationCommitted: ((WKNavigation?) -> Void)?
    var onNavigationFailed: ((WKNavigation?, Error) -> Void)?

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onWebContentProcessTerminated?()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onNavigationCommitted?(navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        onNavigationFailed?(navigation, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onNavigationFailed?(navigation, error)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.navigationType == .linkActivated,
              let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if let queryIDs = parseLinkedQueryID(from: url) {
            onQueryLinkActivated?(queryIDs.instanceID, queryIDs.queryTypeID)
            decisionHandler(.cancel)
            return
        }

        if let instanceID = parseLinkedInstanceID(from: url) {
            onInstanceLinkActivated?(instanceID)
            decisionHandler(.cancel)
            return
        }

        // User-authored RELATIVE hrefs resolve against queryHTMLBaseURL. Under
        // the old nil baseURL they resolved against about:blank and went
        // nowhere; keep that no-op behavior — allowing them would top-level
        // navigate to a base-scheme URL with no handler and blank the query.
        // Same-document fragment links stay allowed (in-page scroll). This
        // branch must run BEFORE the external http/https branch so that with
        // an https fallback base, base-relative links are cancelled here
        // instead of opening a dead link in the browser.
        if url.scheme?.lowercased() == queryHTMLBaseURL.scheme,
           url.host?.lowercased() == queryHTMLBaseURL.host {
            if url.fragment != nil,
               let currentURL = webView.url,
               urlStringIgnoringFragment(url) == urlStringIgnoringFragment(currentURL) {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            return
        }

        // External web links open in the user's default browser, not in the web view.
        if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }
}

private func urlStringIgnoringFragment(_ url: URL) -> String {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.fragment = nil
    return components?.string ?? url.absoluteString
}
