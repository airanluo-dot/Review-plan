#!/usr/bin/env python3
"""Offline guard for ReviewPlan download routes. No credentials, build or HTTP.

Check reviewed I/O expressions in their enclosing Swift functions, and require
positive call edges at each layer. This is a lexical guard, not a compiler.
--dropspace checks local Git objects only, even in a partial clone.
"""
from __future__ import annotations

import argparse
import hashlib
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
REV = "762419298d939f7a2584fac7dfa941e5ec52ef2a"
STORE = "Sources/StudyStore/"
STUDY_AI = STORE + "Classroom/StudyAIService.swift"
LECTURE = STORE + "Classroom/NativeStudyImport.swift"
PLAYBACK = "App/English/EnglishPlayback.swift"
TRANSPORT = STORE + "CloudTransport/"
SYNC = STORE + "CloudSync/"
AUTH = STORE + "CloudAuth/"
ENGINE = STORE + "AcceleratedDownload/"
APP = "App/Sync/"
REVIEW = "App/CloudReview/"
WIRE = TRANSPORT + "CloudWire.swift"
GITHUB = TRANSPORT + "GitHubCloud.swift"
LFS = TRANSPORT + "CloudLFS.swift"
LEGACY = STORE + "GitHubTransport.swift"
BROKER = AUTH + "CloudBrokerHTTP.swift"
LINK = ENGINE + "PublicDownloadLink.swift"
DIRECT = ENGINE + "PublicHTTPStream.swift"
LOADER = "App/Support/AttachmentLoader.swift"
CANVAS = "Sources/StudyCanvas/BoardAsset.swift"
DISK = SYNC + "DiskObjects.swift"
FILES = "App/Services/FileActions.swift"
ACCOUNT = "App/CloudAccountSettings.swift"
SIGN_IN = "App/CloudSignIn.swift"
PROMPT = "App/DeviceAuthorizationView.swift"
DEVICE = AUTH + "GitHubDeviceFlow.swift"
LOGIN = AUTH + "CloudAuth.swift"
CONFIG = AUTH + "CloudConfiguration.swift"
EVENTS = AUTH + "CloudEvents.swift"
KEYCHAIN = AUTH + "CloudCredentials.swift"
QUOTA = TRANSPORT + "CloudRequestBudget.swift"
UPDATE = STORE + "SoftwareUpdate/UpdateChannel.swift"
CACHE = STORE + "SoftwareUpdate/SoftwareUpdateStore.swift"
UPDATER = "App/SoftwareUpdate/SoftwareUpdater.swift"
INSTALLER = "UpdateInstaller/Installer.swift"

# Public registration and protocol constants only. Match literal values, not
# just names such as "endpoint". Never echo a replacement URL, code or token.
AUTH_SYMBOLS = {
    "Iv23litChIqQaJXRKAvi": "PRESET_CLIENT",
    "reviewplan": "PRESET_APP",
    "github-device-v1": "DEVICE_MODE",
    "browser-broker-v1": "BROKER_MODE",
    "https://github.com": "GITHUB_ROOT",
    "https://github.com/login/device": "DEVICE_PAGE",
    "https://github.com/login/device/code": "DEVICE_CODE_ENDPOINT",
    "https://github.com/login/oauth/access_token": "DEVICE_TOKEN_ENDPOINT",
    "https://github.com/login/oauth/authorize": "BROWSER_AUTHORIZE",
    "reviewplan-auth://github/callback": "LOCAL_CALLBACK",
    "reviewplan-auth": "CALLBACK_SCHEME",
    "v1/auth/github/callback": "BROKER_CALLBACK",
    r"v1/\(rawValue)": "BROKER_API",
    r"apps/\(appSlug)/installations/new": "INSTALL_PAGE",
    r"https://\(host.lowercased())": "CUSTOM_HTTPS",
    "/": "ROOT_PATH",
    "auth/start": "AUTH_START",
    "auth/transaction": "AUTH_TRANSACTION",
    "auth/redeem": "AUTH_REDEEM",
    "auth/refresh": "AUTH_REFRESH",
    "auth/refresh/ack": "AUTH_ACK",
    "auth/session": "AUTH_SESSION",
    "events/subscriptions": "EVENT_SUBSCRIPTIONS",
    "X-ReviewPlan-Channel": "CHANNEL_HEADER",
    "Last-Event-ID": "CURSOR_HEADER",
    "org.nspasteboard.ConcealedType": "CONCEALED_TYPE",
    "application/x-www-form-urlencoded": "FORM_MEDIA",
    "application/vnd.github+json": "GITHUB_JSON",
    "ReviewPlan (macOS)": "APP_AGENT",
    "User-Agent": "AGENT_HEADER",
    "Accept-Encoding": "ENCODING_HEADER",
    "Content-Type": "TYPE_HEADER",
    "Accept": "ACCEPT_HEADER",
    "identity": "PLAIN_ENCODING",
    "Bearer ": "BEARER_PREFIX",
    "bearer": "BEARER",
    "client_id": "CLIENT_FIELD",
    "client_secret": "PRIVATE_CLIENT_SECRET",
    "device_code": "DEVICE_FIELD",
    "grant_type": "GRANT_FIELD",
    "urn:ietf:params:oauth:grant-type:device_code": "DEVICE_GRANT",
    "refresh_token": "REFRESH_FIELD",
    "content-length": "CONTENT_LENGTH",
    "content-type": "CONTENT_TYPE",
    "X-GitHub-Api-Version": "GITHUB_VERSION_HEADER",
    "2026-03-10": "GITHUB_API_VERSION",
    "REVIEWPLAN_BROKER_URL": "ENV_BROKER",
    "REVIEWPLAN_GITHUB_CLIENT_ID": "ENV_CLIENT",
    "REVIEWPLAN_GITHUB_APP_SLUG": "ENV_SLUG",
    "REVIEWPLAN_EVENTS_ENABLED": "ENV_EVENTS",
    "authorization_pending": "PENDING",
    "slow_down": "SLOW_DOWN",
    "code_challenge_method": "CHALLENGE_METHOD",
    "code_challenge": "CHALLENGE_FIELD",
    "S256": "SHA_CHALLENGE",
    "redirect_uri": "REDIRECT_FIELD",
    "offline_access": "OFFLINE_SCOPE",
    "io.github.airanluo-dot.ReviewPlan": "PRODUCTION_BUNDLE",
    "io.github.airanluo-dot.ReviewPlan.Dev": "DEVELOPMENT_BUNDLE",
    "io.github.airanluo-dot.ReviewPlan.Tests": "TEST_BUNDLE",
    ".Dev": "DEVELOPMENT_SPACE",
    ".Tests": "TEST_SPACE",
    ".Tools": "TOOLS_SPACE",
    "io.github.airanluo-dot.ReviewPlan.BrowserBroker.v1": "ACCOUNT_SERVICE",
    "io.github.airanluo-dot.ReviewPlan.PublicLink.v1.": "LINK_SERVICE",
    "ReviewPlan.GitHub.v1": "LEGACY_SERVICE",
}

# Only structural literals matter to the checks. Hide all other string content,
# including examples, URLs, responses and localized copy. Executable expressions
# in Swift interpolation and JS templates are still inspected.
LITERALS = {
    "models", "GET", "POST", "PUT", "DELETE", "https", "http", "Authorization", "Cookie", "Review plan", "ReviewPlan",
    "Contents/Info.plist", "/usr/bin/ditto", "Referer", "Range", "If-Range", "text/event-stream", "application/json",
    "github.com", "api.github.com", "https://api.github.com/user",
    "https://github.com/settings/installations", "https://github.com/settings/applications",
    "https://github.com/settings/billing/usage",
    "error", "omit", "/readyz", "node:https", "node:http", "node:tls", "node:net",
    "node:http2", "undici", "axios", "node-fetch", "http2", "tls", "net",
}
START = re.compile(r'//|/\*|#+/|#*"""|#*"')
JS_START = re.compile(r"""//|/\*|["'\x60]""")
BLOCK = re.compile(r"/\*|\*/")


def scrub(text: str, js: bool = False, auth: bool = False) -> str:
    """Mask comments/strings without collapsing lines. Support nested Swift comments."""
    pattern = JS_START if js else START

    def code(i: int, end: str = "") -> tuple[str, int]:
        out = []
        level = 1
        while i < len(text):
            m = pattern.search(text, i)
            j = m.start() if m else len(text)
            if end:
                opening = "(" if end == ")" else "{"
                for k in range(i, j):
                    if text[k] == opening:
                        level += 1
                    if text[k] == end:
                        level -= 1
                        if not level:
                            return "".join(out) + text[i:k], k + 1
            out.append(text[i:j])
            if not m:
                i = j
                break
            token = m.group()
            i = m.end()
            if token == "//":
                i = text.find("\n", i)
                if i == -1:
                    i = len(text)
                out.append(" ")
                continue
            if token == "/*":
                depth = 1
                while depth:
                    found = BLOCK.search(text, i)
                    if not found:
                        raise ValueError("unterminated block comment")
                    i = found.end()
                    if found.group() == "*/":
                        depth -= 1
                    elif not js:
                        depth += 1
                out.append(" " + "\n" * text.count("\n", j, i))
                continue
            marks = token[:len(token) - len(token.lstrip("#"))]
            delimiter = token[len(marks):]
            closing = delimiter + marks
            escape = "\\" + marks
            interpolation = ("$" + "{") if js else escape + "("
            nested = []
            start = i
            while i < len(text):
                if text.startswith(closing, i):
                    break
                if (not js or delimiter == chr(96)) and text.startswith(interpolation, i):
                    inner, i = code(i + len(interpolation), "}" if js else ")")
                    nested.append("(" + inner + ")")
                elif text.startswith(escape, i):
                    i += len(escape) + 1
                else:
                    i += 1
            if i >= len(text):
                raise ValueError("unterminated string or regex")
            raw = text[start:i]
            i += len(closing)
            value = raw if raw in LITERALS else "~"
            if auth:
                value = AUTH_SYMBOLS.get(raw, value)
                if value == "~" and re.match(r"(?i)^https?://.", raw):
                    value = "UNREVIEWED_AUTH_URL"
            if raw in {"Review plan", "ReviewPlan"}:
                value = "LegacySupport" if raw == "Review plan" else "CurrentSupport"
            if re.search(r"(?:^|\\r\\n)(?:authorization|proxy-authorization|cookie|referer)\s*:", raw, re.I):
                value = "PRIVATE_REQUEST_HEADER"
            out.append(value + "".join(nested))
            out.append("\n" * (raw.count("\n") - sum(s.count("\n") for s in nested)))
        if end:
            raise ValueError("unterminated interpolation")
        return "".join(out), i

    return code(0)[0]


def compact(value: str) -> str:
    return re.sub(r"\s+", "", value)


FUNC = re.compile(r"\bfunc\s+(\w+)(?:\s*<[^{}()]*>)?\s*\(|(?<![\w.])init[?!]?\s*\(")


class Source:
    def __init__(self, path: str, raw: str):
        self.path = path
        self.auth = path.startswith(AUTH) or path in {
            SIGN_IN, PROMPT, ACCOUNT, STORE + "GitHubKeychain.swift", ENGINE + "DownloadLinkKeychain.swift",
        }
        self.code = scrub(raw, js=path.endswith((".js", ".mjs", ".ts", ".cjs")), auth=self.auth)
        # Keep only the inputs used by the optional in-memory mutation checks.
        self.test_input = raw if self.auth or path in (ENGINE + "AcceleratedDownload.swift", QUOTA, WIRE, STUDY_AI) else None
        self.whole = compact(self.code)
        self.functions = []
        pairs = {}
        stacks = {"(": [], "{": []}
        for m in re.finditer(r"[(){}]", self.code):
            char = m.group()
            if char in stacks:
                stacks[char].append(m.start())
            else:
                group = stacks["(" if char == ")" else "{"]
                if group:
                    pairs[group.pop()] = m.start()
        for m in FUNC.finditer(self.code):
            close = pairs.get(m.end() - 1)
            if close is None:
                continue
            opening = self.code.find("{", close + 1)
            if opening not in pairs or re.search(r"[;}]|\b(?:func|init|var|let|struct|enum|class|protocol)\b",
                                                 self.code[close + 1:opening]):
                continue
            self.functions.append((m.start(), pairs[opening], m.group(1) or "init",
                                   compact(self.code[opening:pairs[opening] + 1])))

    def owner(self, index: int) -> str:
        return next((n for start, end, n, _ in reversed(self.functions) if start <= index < end), "*")

    def bodies(self, name: str) -> list[str]:
        return [self.whole] if name == "*" else [body for _, _, fn, body in self.functions if fn == name]


# A review entry binds the API to a source file, enclosing function and actual
# receiver/arguments. '|' marks the start of the matched API token. A new use
# in another method of an otherwise approved file still fails review.
@dataclass(frozen=True)
class Rule:
    name: str
    expression: str
    approved: tuple = ()


RULES = [
    Rule("Foundation session", r"\b(?:NS)?URLSession\b", (
        (WIRE, "init", "session=|URLSession(configuration:configuration,delegate:receiver,delegateQueue:nil)"),
        (BROKER, "init", "session=|URLSession(configuration:config,delegate:RejectRedirects(),delegateQueue:nil)"),
        (BROKER, "init", "eventSession=|URLSession(configuration:config,delegate:RejectRedirects(),delegateQueue:nil)"),
        (WIRE, "urlSession", "(|URLSession.ResponseDisposition)"),
        (WIRE, "*", ":|URLSession"), (BROKER, "*", ":|URLSession"),
    )),
    Rule("session configuration", r"\b(?:NS)?URLSessionConfiguration\b", (
        (WIRE, "init", "|URLSessionConfiguration.ephemeral"),
        (BROKER, "init", "|URLSessionConfiguration.ephemeral"),
    )),
    Rule("session singleton", r"\b(?:NS)?URLSession\s*\.\s*(?:shared|sharedSession)\b"),
    Rule("shared receiver construction", r"\bCloudURLSession\s*(?:\.\s*init\s*)?\(", (
        (STUDY_AI, "localModels", "|CloudURLSession(localModel:true)"),
        (STUDY_AI, "generate", "|CloudURLSession(localModel:plan.endpoint.isLocal)"),
        (UPDATE, "*", "|CloudURLSession(inspectUpdateRedirects:true)"),
        (DEVICE, "*", "GitHubDeviceFlow(wire:|CloudURLSession())"),
        (GITHUB, "init", "|CloudURLSession()"),
        (LEGACY, "init", "|CloudURLSession(protocolClasses:protocolClasses)"),
        (BROKER, "init", "|CloudURLSession(protocolClasses:protocolClasses)"),
    )),
    Rule("session task", r"\.\s*(?:dataTask(?:Publisher)?|downloadTask|uploadTask|streamTask|webSocketTask|"
         r"dataTaskWithURL|downloadTaskWithURL|sendAsynchronousRequest|sendSynchronousRequest)\b", (
        (WIRE, "send", "task=session|.dataTask(with:request)"),
        (WIRE, "send", "task=session|.uploadTask(with:request,fromFile:upload)"),
    )),
    Rule("task dispatch", r"\b(?:task|reader|dataTask|downloadTask)\s*\??\s*\.\s*resume\s*\(", (
        (WIRE, "start", "|task.resume()"),
        (ENGINE + "DownloadFlow.swift", "settle", "|reader?.resume()"),
    )),
    Rule("asynchronous body", r"\.\s*(?:(?:data|bytes|upload)\s*\(\s*(?:for|from|with)\s*:|download\s*\()", (
        (UPDATER, "retrieve", "store|.download(item,after:version,selection:selection)"),
        (CACHE, "download", "channel|.download(item,to:temporary,progress:progress)"),
        (BROKER, "call", "session|.bytes(for:request)"),
        (BROKER, "stream", "eventSession|.bytes(for:request)"),
        ("App/Views/UpdateSheet.swift", "check", "GitHubClient()|.download(source,token:credential)"),
    )),
    Rule("request construction", r"\b(?:NSMutable|NS)?URLRequest\s*(?:\.\s*init\s*)?\(", (
        (STUDY_AI, "localModels", "varrequest=|URLRequest(url:base.appendingPathComponent(models))"),
        (STUDY_AI, "generate", "varrequest=|URLRequest(url:plan.endpoint.url)"),
        (UPDATE, "request", "|URLRequest(url:url)"),
        (GITHUB, "api", "|URLRequest(url:url)"), (LFS, "batch", "|URLRequest(url:url)"),
        (LFS, "request", "|URLRequest(url:url)"), (DIRECT, "transfer", "|URLRequest(url:link.url)"),
        (STORE + "GitHubClient.swift", "get", "|URLRequest(url:url)"),
        (AUTH + "CloudAuth.swift", "verifyGitHubIdentity", "|URLRequest(url:URL(string:https://api.github.com/user)!)"),
        (BROKER, "request", "|URLRequest(url:brokerURL.appending(path:BROKER_API(rawValue)))"),
        (DEVICE, "post", "varrequest=|URLRequest(url:url)"),
    )),
    Rule("wire dispatch", r"\.\s*send\s*\(", (
        (STUDY_AI, "localModels", "wire|.send(request,upload:nil,sink:.bytes(512<<10))"),
        (STUDY_AI, "generate", "wire|.send(request,upload:nil,sink:.bytes(2<<20))"),
        (DEVICE, "post", "wire|.send(request,upload:nil,sink:.bytes(Self.limit))"),
        (UPDATE, "get", "wire|.send(request,upload:nil,sink:sink)"),
        (UPDATE, "download", "wire|.send(part,upload:nil,sink:sink)"),
        (GITHUB, "authenticated", "wire|.send(authorized,upload:upload,sink:sink)"),
        (LFS, "action", "wire|.send(scoped,upload:upload,sink:sink)"),
        (LEGACY, "get", "session|.send(request,upload:nil,sink:sink)"),
        (BROKER, "identity", "identityWire|.send(request,upload:nil,sink:sink)"),
        (DIRECT, "receive", "connection|.send(outbound)"),
        (LINK, "send", "connection|.send(content:bytes,completion:"),
    )),
    Rule("authenticated dispatch", r"\bauthenticated\s*\(", (
        (GITHUB, "authenticated", "func|authenticated("),
        (GITHUB, "api", "|authenticated(part,sink:destination,lane:.read,"),
        (GITHUB, "api", "|authenticated(request,upload:upload,sink:sink,lane:.mutation,creation:creation)"),
        (LFS, "batch", "|authenticated(request,sink:.bytes("),
    )),
    Rule("identity and broker dispatch", r"\bhttp\s*\.\s*(?:call|identity|stream)\s*\(", (
        (AUTH + "CloudAuth.swift", "beginSignIn", "|http.call(request)"),
        (AUTH + "CloudAuth.swift", "cancelSignIn", "|http.call(CloudEndpoint.cancel.request("),
        (AUTH + "CloudAuth.swift", "completeSignIn", "|http.call(CloudEndpoint.redeem.request("),
        (AUTH + "CloudAuth.swift", "rotate", "|http.call(request)"),
        (AUTH + "CloudAuth.swift", "acknowledge", "|http.call(CloudEndpoint.acknowledge.request("),
        (AUTH + "CloudAuth.swift", "revoke", "|http.call(CloudEndpoint.logout.request("),
        (AUTH + "CloudAuth.swift", "signOut", "|http.call(CloudEndpoint.logout.request("),
        (AUTH + "CloudAuth.swift", "verifyGitHubIdentity", "|http.identity(part,sink:sink)"),
        (AUTH + "CloudEvents.swift", "listen", "|http.call(CloudEndpoint.subscriptions.request("),
        (AUTH + "CloudEvents.swift", "listen", "|http.stream(request)"),
    )),
    Rule("device authorization client", r"\bGitHubDeviceFlow\s*(?:\.\s*init\s*)?\(|"
         r"\b(?:device|GitHubDeviceFlow\s*\.\s*shared)\s*\.\s*(?:start|poll|refresh)\s*\(", (
        (DEVICE, "*", "staticletshared=|GitHubDeviceFlow(wire:CloudURLSession())"),
        (LOGIN, "signInWithDevice", "|device.start()"),
        (LOGIN, "signInWithDevice", "|device.poll(grant)"),
        (LOGIN, "rotateDevice", "|device.refresh(old.refreshToken)"),
    )),
    Rule("login entry", r"\.\s*(?:signInWithDevice|beginSignIn|completeSignIn|cancelSignIn)\s*\(", (
        (SIGN_IN, "signIn", "CloudAuth.shared|.signInWithDevice(expectedUserID:expectedUserID)"),
        (SIGN_IN, "signIn", "CloudAuth.shared|.beginSignIn(expectedContext:config.context)"),
        (SIGN_IN, "signIn", "CloudAuth.shared|.completeSignIn(transactionID:start.transactionID,callback:callback,expectedUserID:expectedUserID)"),
        (SIGN_IN, "signIn", "CloudAuth.shared|.cancelSignIn(start.transactionID)"),
    )),
    Rule("broker endpoint", r"\bCloudEndpoint\s*\.\s*\w+\s*\.\s*request\s*\(", (
        (LOGIN, "beginSignIn", "|CloudEndpoint.start.request(config,body:"),
        (LOGIN, "cancelSignIn", "|CloudEndpoint.cancel.request(config,body:body)"),
        (LOGIN, "completeSignIn", "|CloudEndpoint.redeem.request(config,body:body)"),
        (LOGIN, "rotate", "|CloudEndpoint.refresh.request(config,session:old.session,body:body)"),
        (LOGIN, "acknowledge", "|CloudEndpoint.acknowledge.request(config,session:item.tokens.session,body:body)"),
        (LOGIN, "revoke", "|CloudEndpoint.logout.request(config,session:session)"),
        (LOGIN, "signOut", "|CloudEndpoint.logout.request(config,session:old.tokens.session)"),
        (EVENTS, "listen", "|CloudEndpoint.subscriptions.request(deployment,session:current."),
        (EVENTS, "listen", "|CloudEndpoint.events.request(deployment,session:current.session,channel:channel,"),
    )),
    Rule("refresh proof permit", r"\bcredentialProof\s*:|\bproofSlot\b|\blane\s*:\s*(?:rotation\s*\?\s*)?\.identity\b", (
        (LOGIN, "verifyGitHubIdentity", "|credentialProof:rotation)"),
        (LOGIN, "verifyGitHubIdentity", "|lane:rotation?.identity:.read,"),
        (ENGINE + "AcceleratedDownload.swift", "*", "let|proofSlot=DownloadPermitPool(limit:1)"),
        (ENGINE + "AcceleratedDownload.swift", "metadata", "|credentialProof:Bool=false,"),
        (ENGINE + "AcceleratedDownload.swift", "metadata", "connection(|credentialProof:credentialProof)"),
        (ENGINE + "AcceleratedDownload.swift", "connection", "|credentialProof:Bool=false,"),
        (ENGINE + "AcceleratedDownload.swift", "connection", "credentialProof?|proofSlot:budget.connections"),
    )),
    Rule("detached authentication flow", r"\$flow\s*\.\s*withValue\s*\(\s*nil\b", (
        (DEVICE, "post", "AcceleratedDownload.|$flow.withValue(nil){tryawaitwire.send(request,upload:nil,sink:.bytes(Self.limit))}"),
    )),
    Rule("identity proof invocation", r"\bverifyGitHubIdentity\s*\(", (
        (LOGIN, "verifyGitHubIdentity", "func|verifyGitHubIdentity(accessToken:String,expected:Int64?,rotation:Bool=false)"),
        (LOGIN, "completeSignIn", "|verifyGitHubIdentity(accessToken:bundle.accessToken,expected:bundle.userID)"),
        (LOGIN, "signInWithDevice", "|verifyGitHubIdentity(accessToken:tokens.access_token,expected:expectedUserID)"),
        (LOGIN, "proveDeviceIdentity", "|verifyGitHubIdentity(accessToken:tokens.accessToken,expected:tokens.userID,rotation:true)"),
    )),
    Rule("account token handoff", r"\bCloudAuth\s*\.\s*shared\s*\.\s*(?:accessToken|validateSession)\s*\(", (
        (ACCOUNT, "loadInstallations", "|CloudAuth.shared.validateSession(userID:current.userID,expectedContext:current.credentialContext,expectedSessionID:current.sessionID)"),
        (ACCOUNT, "loadInstallations", "|CloudAuth.shared.accessToken(userID:current.userID,rejectedToken:rejected,expectedContext:current.credentialContext,expectedSessionID:current.sessionID)"),
        (APP + "CloudModel.swift", "coordinator", "|CloudAuth.shared.validateSession(userID:user,expectedContext:context,expectedSessionID:sessionID)"),
        (APP + "CloudModel.swift", "coordinator", "|CloudAuth.shared.accessToken(userID:user,rejectedToken:rejected,expectedContext:context,expectedSessionID:sessionID)"),
    )),
    Rule("provider file entry", r"\.\s*download(?:LFS|Blob|Original)\s*\(", (
        (SYNC + "CloudReader.swift", "ensure", "transport|.downloadBlob(repository,"),
        (SYNC + "CloudReader.swift", "downloadOriginal", "transport|.downloadBlob(repository,"),
        (SYNC + "CloudReader.swift", "downloadOriginal", "transport|.downloadLFS(repository,"),
        (SYNC + "CloudInbox.swift", "fetchOriginal", "transport|.downloadLFS("),
        (SYNC + "RecycleOriginals.swift", "materializeTrash", "loader|.downloadOriginal("),
        (SYNC + "OriginalDownloads.swift", "fetch", "loader|.downloadOriginal("),
        (STORE + "CloudFormat/VaultConflictOriginal.swift", "fetch", "loader|.downloadOriginal("),
    )),
    Rule("manual source", r"\bPublicDownloadLink\s*(?:\.\s*init\s*)?\(|\bPublicDownloads\s*\.\s*shared\s*\.\s*enqueue\s*\(", (
        (APP + "DownloadLinkSheet.swift", "*", "|PublicDownloadLink(address)"),
        (ENGINE + "DownloadLinkKeychain.swift", "read", "|PublicDownloadLink(address)"),
        (APP + "DownloadLinkSheet.swift", "start", "|PublicDownloads.shared.enqueue(link,"),
    )),
    Rule("public TLS", r"\b(?:NWConnection|NWConnectionGroup|getaddrinfo)\b", (
        (LINK, "*", ":|NWConnection"), (LINK, "init", "|NWConnection(host:endpoint,port:.https,using:parameters)"),
        (LINK, "resolve", "|getaddrinfo(host,"),
    )),
    Rule("direct transport", r"\b(?:PublicHTTPDownload|PublicTLSChannel|ObjectDownload)\s*(?:\.\s*init\s*)?\(", (
        (ENGINE + "PublicDownloads.swift", "init", "|PublicHTTPDownload(link:"),
        (DIRECT, "init", "|PublicTLSChannel(host:link.host,endpoint:"),
        (UPDATE, "download", "|ObjectDownload(request:request(cdn),output:file,length:release.length,oid:release.sha256,"),
        (LFS, "fetchLFS", "|ObjectDownload(request:request,"),
        (ENGINE + "AcceleratedDownload.swift", "transfer", "|ObjectDownload(request:request,"),
        (DIRECT, "transfer", "|ObjectDownload(request:original,"),
    )),
    Rule("synchronous URL read", r"\b(?:Data|NSData|NSMutableData|String|NSString|NSAttributedString|"
         r"NSMutableAttributedString|NSImage|Image|NSBitmapImageRep|NSMovie|NSSound|AVAudioPlayer|AVPlayer|"
         r"AVPlayerItem|AVAsset|PDFDocument|InputStream|FileWrapper|XMLParser|CIImage|CGImageSource)\s*"
         r"(?:\.\s*init\s*)?\(\s*(?:contentsOf(?:URL|File)?|byReferencing(?:File)?|url|URL|contentsOfURL)\s*:", (
        (INSTALLER, "init", "|Data(contentsOf:root.appendingPathComponent(Contents/Info.plist))"),
        (LEGACY, "get", "|Data(contentsOf:stage,options:.alwaysMapped)"),
        ("Sources/ReviewBench/ReviewBench.swift", "main", "|Data(contentsOf:last)"),
        (APP + "DownloadNotices.swift", "*", "|String(contentsOf:url,encoding:.utf8)"),
        (LECTURE, "pdf", "|PDFDocument(url:url)"),
        (PLAYBACK, "start", "|AVAudioPlayer(contentsOf:takeURL)"),
        (PLAYBACK, "playTake", "|AVAudioPlayer(contentsOf:url)"),
        (LOADER, "read", "|PDFDocument(url:file.readURL)"),
        (LOADER, "read", "|AVAudioPlayer(contentsOf:file.readURL,"),
    )),
    Rule("image and PDF sources", r"\b(?:CGImageSourceCreateWithURL|CGPDFDocument|CGDataProviderCreateWithURL)\s*\(", (
        (LECTURE, "image", "|CGImageSourceCreateWithURL(urlasCFURL,optionsasCFDictionary)"),
        (LOADER, "image", "|CGImageSourceCreateWithURL(file.readURLasCFURL,"),
        (CANVAS, "load", "|CGImageSourceCreateWithURL(urlasCFURL,"),
        (CANVAS, "pdfPage", "|CGPDFDocument(request.urlasCFURL)"),
        (DISK, "validateAttachment", "|CGImageSourceCreateWithURL(urlasCFURL,"),
        (DISK, "validateAttachment", "|CGPDFDocument(urlasCFURL)"),
        ("Sources/StudyCore/Catalog.swift", "validateAttachment", "|CGPDFDocument(provider)"),
    )),
    Rule("external browser", r"\bNSWorkspace\s*\.\s*shared\s*\.\s*open\w*\s*\(|\bLink\s*\(|"
         r"\bASWebAuthenticationSession\s*\(", (
        (INSTALLER, "relaunch", "|NSWorkspace.shared.openApplication(at:location,configuration:options)"),
        (FILES, "link", "|NSWorkspace.shared.open(url)"),
        (ACCOUNT, "*", "|Link(~,destination:config.installationURL)"),
        (ACCOUNT, "*", "|Link(~,destination:URL(string:https://github.com/settings/installations)!)"),
        (ACCOUNT, "*", "|Link(~,destination:URL(string:https://github.com/settings/applications)!)"),
        (APP + "OfflineAvailability.swift", "*", "|Link(~,destination:URL(string:https://github.com/settings/billing/usage)!)"),
        (SIGN_IN, "open", "|ASWebAuthenticationSession(url:url,callback:.customScheme(CALLBACK_SCHEME))"),
        (SIGN_IN, "openDeviceAuthorization", "|NSWorkspace.shared.open(CloudDevicePrompt.verificationURL)"),
    )),
    Rule("Finder directory", r"\.\s*selectFile\s*\(", (
        (APP + "CloudAssetManager.swift", "*",
         "NSWorkspace.shared|.selectFile(nil,inFileViewerRootedAtPath:model.library.root.path)"),
        (APP + "DownloadLocationControls.swift", "refresh",
         "NSWorkspace.shared|.selectFile(nil,inFileViewerRootedAtPath:value.url.path)"),
        ("App/Views/RecoveryHistory.swift", "*",
         "NSWorkspace.shared|.selectFile(nil,inFileViewerRootedAtPath:library.home.appendingPathComponent("),
    )),
    Rule("Finder selection", r"\.\s*activateFileViewerSelecting\s*\(", (
        ("App/Mathematics/MathOutput.swift", "exportMathematics", "NSWorkspace.shared|.activateFileViewerSelecting([file])"),
        ("App/Academics/AcademicTransferView.swift", "exportPrivate", "NSWorkspace.shared|.activateFileViewerSelecting([file])"),
        ("App/CloudLibraryLocations.swift", "pathRow", "NSWorkspace.shared|.activateFileViewerSelecting([url])"),
        ("App/CloudLibraryLocations.swift", "revealCopy", "NSWorkspace.shared|.activateFileViewerSelecting([url])"),
        ("App/Views/LessonList.swift", "row", "NSWorkspace.shared|.activateFileViewerSelecting([root.appendingPathComponent("),
        (APP + "CloudAssetManager.swift", "assetRow", "NSWorkspace.shared|.activateFileViewerSelecting([model.library.root."),
        (APP + "CloudDownloadSettings.swift", "downloadRow",
         "NSWorkspace.shared|.activateFileViewerSelecting([url])"),
    )),
    Rule("workspace alias", r"\bNSWorkspace\s*\.\s*shared\b(?!\s*\.\s*(?:open\b|selectFile\b|activateFileViewerSelecting\b|"
         r"notificationCenter\b|accessibilityDisplay\w+\b))", (
        (INSTALLER, "relaunch", "|NSWorkspace.shared.openApplication(at:location,configuration:options)"),
    )),
    Rule("alternate networking or renderer", r"\b(?:AsyncImage|WebImage|KFImage|WKWebView|WebView|"
         r"NSURLConnection|NSURLDownload|URLSessionDownloadTask|NSURLSessionDownloadTask|AVURLAsset|"
         r"CFHTTPMessageCreateRequest|CFReadStreamCreateForHTTP\w*|CFStreamCreatePairWithSocketToHost|"
         r"URLProtocol\s*\.\s*registerClass|CFNetwork|Alamofire|URLSessionWebSocketTask|NIOHTTP1|"
         r"AsyncHTTPClient|FoundationNetworking\.URLSession|nw_connection_create\w*)\b|"
         r"\b(?:socket|recv|recvfrom|curl_easy_perform|posix_spawn\w*|Process|NSTask|openURL|loadHTMLString)\s*\(|"
         r"\.\s*init\s*\(\s*(?:contentsOf|byReferencing)\s*:|"
         r"\.\s*documentType\s*:\s*(?:NSAttributedString\s*\.\s*DocumentType\s*)?\.\s*html\b", (
        (INSTALLER, "replace", "extract=|Process()"),
        ("App/SoftwareUpdate/SoftwareUpdateSettings.swift", "*", "|openURL(page)"),
    )),
]

REQUEST_WRITES = r"\brequest\s*\.\s*(?:\w+\s*[+]?=(?!=)|(?:addValue|setValue)\s*\()"

AUTH_REQUESTS = Rule("identity or custom service request field", REQUEST_WRITES, (
    (LOGIN, "verifyGitHubIdentity", "|request.setValue(BEARER_PREFIX+accessToken,forHTTPHeaderField:Authorization)"),
    (LOGIN, "verifyGitHubIdentity", "|request.setValue(GITHUB_JSON,forHTTPHeaderField:ACCEPT_HEADER)"),
    (LOGIN, "verifyGitHubIdentity", "|request.setValue(GITHUB_API_VERSION,forHTTPHeaderField:GITHUB_VERSION_HEADER)"),
    (LOGIN, "verifyGitHubIdentity", "|request.setValue(ReviewPlanVersion.userAgent,forHTTPHeaderField:AGENT_HEADER)"),
    (LOGIN, "verifyGitHubIdentity", "|request.setValue(PLAIN_ENCODING,forHTTPHeaderField:ENCODING_HEADER)"),
    (LOGIN, "verifyGitHubIdentity", "|request.timeoutInterval=25"),
    (BROKER, "request", "|request.httpMethod=POST"),
    (BROKER, "request", "|request.httpMethod=DELETE"),
    (BROKER, "request", "case.events:|request.httpMethod=GET"),
    (BROKER, "request", "case.subscriptions:|request.httpMethod=body==nil?DELETE:POST"),
    (BROKER, "request", "|request.setValue(BEARER_PREFIX+session,forHTTPHeaderField:Authorization)"),
    (BROKER, "request", "|request.httpBody=tryJSONEncoder().encode(body)"),
    (BROKER, "request", "|request.setValue(application/json,forHTTPHeaderField:TYPE_HEADER)"),
    (BROKER, "request", "|request.setValue(self==.events?text/event-stream:application/json,forHTTPHeaderField:ACCEPT_HEADER)"),
    (BROKER, "request", "|request.setValue(channel.uuidString,forHTTPHeaderField:CHANNEL_HEADER)"),
    (BROKER, "request", "|request.setValue(cursor.uuidString,forHTTPHeaderField:CURSOR_HEADER)"),
    (BROKER, "request", "|request.timeoutInterval=self==.events?"),
))

DEVICE_RULES = [
    Rule("direct OAuth address", r"\bURL(?:Components)?\s*(?:\.\s*init\s*)?\(", (
        (DEVICE, "*", "staticletverificationURL=|URL(string:DEVICE_PAGE)!"),
        (DEVICE, "post", "guardleturl=|URL(string:endpoint.rawValue)else"),
    )),
    Rule("direct OAuth request field", REQUEST_WRITES, (
        (DEVICE, "post", "|request.httpMethod=POST"),
        (DEVICE, "post", "|request.timeoutInterval=25"),
        (DEVICE, "post", "|request.cachePolicy=.reloadIgnoringLocalCacheData"),
        (DEVICE, "post", "|request.httpShouldHandleCookies=false"),
        (DEVICE, "post", "|request.setValue(ReviewPlanVersion.userAgent,forHTTPHeaderField:AGENT_HEADER)"),
        (DEVICE, "post", "|request.setValue(application/json,forHTTPHeaderField:ACCEPT_HEADER)"),
        (DEVICE, "post", "|request.setValue(PLAIN_ENCODING,forHTTPHeaderField:ENCODING_HEADER)"),
        (DEVICE, "post", "|request.setValue(FORM_MEDIA,forHTTPHeaderField:TYPE_HEADER)"),
        (DEVICE, "post", "|request.httpBody=Data(body.utf8)"),
    )),
    Rule("direct OAuth isolation", r"\b(?:CloudEndpoint|CloudBrokerHTTP|CloudBrokerTransport|brokerURL|"
         r"GitHubKeychain|DownloadHistory|URLQueryItem|URLCredential|Authorization|Cookie|Referer|"
         r"PRIVATE_REQUEST_HEADER|clientSecret|client_secret|DownloadRetry|inspectUpdateRedirects|"
         r"UserDefaults|NSPasteboard|URLComponents|SecItem\w+|ProcessInfo|NSWorkspace|FileManager)\b|"
         r"\.\s*(?:queryItems|percentEncodedQuery|appendingPathComponent|appendPathComponent)\b"),
    Rule("device form call", r"\bpost\s*\(", (
        (DEVICE, "post", "func|post(_endpoint:Endpoint,fields:[String:String])"),
        (DEVICE, "start", "|post(.device,fields:[CLIENT_FIELD:CloudAuthConfiguration.github.clientID])"),
        (DEVICE, "poll", "|post(.token,fields:[CLIENT_FIELD:CloudAuthConfiguration.github.clientID,"
         "DEVICE_FIELD:grant.device_code,GRANT_FIELD:DEVICE_GRANT])"),
        (DEVICE, "refresh", "|post(.token,fields:[CLIENT_FIELD:CloudAuthConfiguration.github.clientID,"
         "GRANT_FIELD:REFRESH_FIELD,REFRESH_FIELD:token])"),
    )),
]

SERVICE_RULES = [
    Rule("broker HTTP source", r"\b(?:globalThis\s*\.\s*)?fetch\b|\.\s*request\s*\(|\b(?:axios|undici|node-fetch)\b|"
         r"\b(?:from|import\s*\(|require\s*\()\s*(?:https?|http2|net|tls)\b|"
         r"\bnode:(?:http2?|https|net|tls)\b|\b(?:XMLHttpRequest|WebSocket|EventSource)\s*\(", (
        ("Service/src/github.mjs", "*", "request=|globalThis.fetch"),
        ("Service/src/github.mjs", "*", "this|.request(url,"),
        ("Service/src/broker.mjs", "*", "{createServer}from|node:https"),
        ("Service/src/probe.mjs", "*", "{get}from|node:https"),
        ("Service/src/server.mjs", "*", "{isIP}from|node:net"),
        ("Service/src/server.mjs", "*", "{createSecureContext}from|node:tls"),
    )),
]

# Explicit positive contracts. A code site must be inside the named function.
# Use '*' for declarations/properties or JS. '>' is not an order operator here:
# each fragment is checked as Swift tokens, with '//then//' denoting ordering.
RD = SYNC + "CloudReader.swift"
MD = APP + "CloudModel.swift"
ACT = SYNC + "CloudActions.swift"
ENG = SYNC + "CloudEngine.swift"
CON = SYNC + "CloudConnection.swift"
ARR = SYNC + "CloudInbox.swift"
VER = STORE + "CloudFormat/VaultConflictOriginal.swift"
HYD = SYNC + "OriginalDownloads.swift"
FAST = ENGINE + "AcceleratedDownload.swift"
PUB = ENGINE + "PublicDownloads.swift"
HISTORY = ENGINE + "DownloadHistory.swift"
BUDGET = ENGINE + "DownloadBudget.swift"
PANEL = APP + "CloudDownloadSettings.swift"
SHEET = APP + "DownloadLinkSheet.swift"
EDGES = {
    "classroom.private-originals": [
        (STORE + "Learning/LearningMedia.swift", "prepare", "guardurl.isFileURL", "DiskFile(url)"),
        (LECTURE, "read", "leturl=source.file.url//then//trysource.verifySource()", "pdf(url,", "image(url,"),
        (LECTURE, "transcribe", "guardurl.isFileURL", "AVAudioFile(forReading:url)"),
        (PLAYBACK, "start", "guardtakeURL.isFileURL//then//AVAudioPlayer(contentsOf:takeURL)"),
        (PLAYBACK, "playTake", "guardurl.isFileURL//then//AVAudioPlayer(contentsOf:url)"),
        (PLAYBACK, "open", "guardurl.isFileURL//then//AVAudioFile(forReading:url,"),
        ("App/Mathematics/MathOutput.swift", "exportMathematics",
         "BackupFolder.check(folder)//then//PrivateStudyExport(folder:folder,//then//PDFDocument(data:data)"
         "//then//destination.write(//then//activateFileViewerSelecting([file])"),
        ("App/Academics/AcademicTransferView.swift", "exportPrivate",
          "BackupFolder.check(folder)//then//PrivateStudyExport(folder:folder,//then//destination.write(//then//activateFileViewerSelecting([file])"),
    ],
    "classroom.model": [
        (STUDY_AI, "localModels", "guardendpoint.isLocalelse"
         "//then//URLRequest(url:base.appendingPathComponent(models))//then//request.httpMethod=GET"
         "//then//CloudURLSession(localModel:true)//then//wire.send(request,upload:nil,sink:.bytes(512<<10))"),
        (STUDY_AI, "generate", "guardplan.endpoint.isLocal||confirmedRequestID==plan.id,"
         "plan.consumed.consume()//then//URLRequest(url:plan.endpoint.url)//then//request.httpMethod=POST"
         "//then//request.httpBody=plan.body//then//CloudURLSession(localModel:plan.endpoint.isLocal)"
         "//then//wire.send(request,upload:nil,sink:.bytes(2<<20))"),
        (WIRE, "init", "iflocalModel{configuration.connectionProxyDictionary=[:]}"),
    ],
    "software.updates": [
        (UPDATER, "check", "store.check(after:"),
        (UPDATER, "retrieve", "store.download(item,after:version,selection:selection)"),
        (CACHE, "check", "channel.check(selection)//then//SoftwareRelease.verified(raw)//then//selection.accepts(release.version)"),
        (CACHE, "download", "item.requireNewer(//then//channel.download(//then//checked(temporary,item)"),
        (UPDATE, "request", "req.httpShouldHandleCookies=false"),
        (UPDATE, "get", "AcceleratedDownload.metadata(//then//wire.send("),
        (UPDATE, "hop", "get(url)//then//Self.checkedRedirect("),
        (UPDATE, "check", "hop(latest,tag:true)//then//signedFeed(tagged,expected:.stable)//then//selection==.beta"
         "//then//get(index,limit:ReleaseIndex.limit)//then//ReleaseIndex.latestBeta(//then//signedFeed(candidate,expected:.beta)"),
        (UPDATE, "signedFeed", "hop(tagged)//then//get(origin)//then//SoftwareRelease.verified(//then//release.channel==expected"),
        (UPDATE, "download", "hop(asset)//then//AcceleratedDownload.execute(//then//ObjectDownload("
         "//then//part.url==cdn//then//part.value(forHTTPHeaderField:Authorization)==nil"
         "//then//part.value(forHTTPHeaderField:Cookie)==nil//then//wire.send("),
        (CACHE, "prepared", "saved(selection)//then//current.requireNewer(//then//checked(staged(current),current)"),
        (INSTALLER, "replace", "SoftwareRelease.verified(//then//release.requireNewer(//then//release.validateArchive("
         "//then//installed.checkPeer(//then//Process()//then//URL(fileURLWithPath:/usr/bin/ditto)"
         "//then//Product(candidate,incoming:true)//then//exchange(installed,next)//then//relaunch(location:root,"),
    ],
    "legacy.read-only": [
        ("App/Views/UpdateSheet.swift", "check", "GitHubClient().download(", "withDependentTransfer(", "library.check("),
        (STORE + "GitHubClient.swift", "run", "completeListing(", "raw:true", "GitBlobHash.oid(data)"),
        (STORE + "GitHubClient.swift", "get", "transport.get(request,limit:limit,blob:oid)"),
        (LEGACY, "get", "AcceleratedDownload.metadata(", "AcceleratedDownload.transfer(", "readOnly:true",
         "budget.execute(//then//session.send("),
    ],
    "connection.discovery-create-preview": [
        (APP + "CloudConnector.swift", "*", "service.discover(", "service.preview(", "service.create(", "model.confirmConnection("),
        (CON, "loadDirectory", "transport.discover(", "candidate(repository,branch:"),
        (SYNC + "CloudInitialization.swift", "candidate", "reader.head(", "reader.listing(", "reader.manifest("),
        (CON, "initialize", "reader.read("),
        (CON, "preview", "DownloadPurpose.$current.withValue(.preview)", "AcceleratedDownload.$scope.withValue(",
         "reader.read("),
        (MD, "confirmConnection", "coordinator.connect(//then//refresh()//then//DownloadOwner.$current.withValue(owner)"
         "//then//coordinator.synchronize()//then//coordinator.downloadPinned()"),
        (ACT, "reconnect", "verified(", "loader.read("),
    ],
    "sync.incremental-and-pinned": [
        (MD, "perform", "DownloadOwner.$current.withValue("),
        (MD, "synchronize", "coordinator.synchronize(", "coordinator.downloadPinned("),
        (ENG, "synchronize", "AcceleratedDownload.$scope.withValue(", "retainRestriction("),
        (ENG, "remote", "transport.head(", "checkpoint?.etag", "loader.fetch(", "loader.read(", "transport.isAncestor("),
        (RD, "read", "listing(", "fetch(required(", "format.validate(", "history("),
        (RD, "history", "transport.isAncestor(", "fetch(desired)"),
        (RD, "manifest", "ensure(blob"),
        (RD, "fetch", "ensure(ref)"),
        (RD, "ensure", "objects.has(blob)", "transport.downloadBlob(//then//objects.install("),
    ],
    "git.metadata-blob": [
        (TRANSPORT + "CloudGitRead.swift", "treePage", "api("),
        (TRANSPORT + "CloudGitRead.swift", "downloadBlob", "checked(//then//api(", "sink:.object("),
        (GITHUB, "api", "case.bytes", "AcceleratedDownload.metadata(", "case.object",
         "AcceleratedDownload.transfer(", "authenticated(part,", "lane:.read"),
        (GITHUB, "authenticated", "budget.executeAuthorized(//then//validateSession()//then//wire.send("),
        (FAST, "metadata", "retry{//then//connection(credentialProof:credentialProof){//then//$flow.withValue(//then//send(request,.bytes("),
    ],
    "lfs.batch-action-retry": [
        (LFS, "downloadLFS", "AcceleratedDownload.tracked(//then//fetchLFS("),
        (LFS, "fetchLFS", "budget.withLFSObject(//then//batch(//then//ObjectDownload(//then//action(",
         "transfer.run(", "CloudTransportError.actionExpired"),
        (LFS, "batch", "request.httpMethod=POST", "authenticated(request,", "lfsRepository:repo"),
        (LFS, "action", "needsBasic=gitHub", "budget.executeAuthorized(//then//validateSession()"
         "//then//authorization.checkExpiry(//then//wire.send("),
        (LFS, "uploadLFS", "GitBlobHash.sha256(", "batch(", "upload:file", "verification,authorization:verify"),
        (SYNC + "CloudPublisher.swift", "prepareLargeObjects", "loader.fetchOriginal(", "transport.uploadLFS("),
        (SYNC + "CloudPublisher.swift", "publish", "loader.ensure("),
    ],
    "assets.online-export-organize": [
        (FILES, "showAttachment", "materialize(", "leaseOriginal(", ".preview("),
        (FILES, "export", "materialize(", "materializeRemoved(", "library.export("),
        ("App/Views/OrganizeModule.swift", "applyModuleTransfer", ".materialize("),
        ("App/Views/OrganizeModule.swift", "duplicateFolder", ".materialize("),
        (APP + "CloudMaterialization.swift", "materialize", "withDependentTransfer(", "coordinator.hydrateOriginals("),
        (APP + "CloudAssetManager.swift", "*", ".materialize(", ".hydrate(", ".downloadPinned("),
        (HYD, "downloadPinned", "hydrateOriginals("),
        (HYD, "materialize", "reserveCache(", "transfer(", "install("),
        (HYD, "transfer", "DownloadPurpose.$current.withValue(.original)", "DownloadPurpose.$originalID.withValue("),
        (HYD, "fetch", "loader.downloadOriginal("),
        (RD, "downloadOriginal", "budget.maxLFSObjectBytes", "transport.downloadLFS(", "transport.downloadBlob(",
         "GitBlobHash.oid(", "validateAttachment("),
    ],
    "inbox.review-claim-promote": [
        (REVIEW + "CloudInboxView.swift", "showPreview", "coordinator.previewInbox("),
        (REVIEW + "CloudInboxView.swift", "claim", "coordinator.claim("),
        (REVIEW + "CloudInboxImport.swift", "*", "coordinator.promote("),
        (ACT, "claim", "validateInboxSelection(//then//enqueue(//then//synchronize("),
        (ARR, "validateInboxSelection", "DownloadPurpose.$current.withValue(.inbox)", "loader.checkInboxReferences("),
        (ARR, "checkInboxReferences", "resolveInbox(", "fetchOriginal(", "Markdown.localTargets("),
        (ARR, "previewInbox", "DownloadPurpose.$current.withValue(.inbox)", "loader.previewArrival("),
        (ARR, "previewArrival", "resolveInbox(", "fetchOriginal("),
        (ARR, "resolveInbox", "ensure(version)", "LFSPointer("),
        (ARR, "fetchOriginal", "transport.downloadLFS(//then//DiskFile(staging,expected:pointer.oid)"),
        (ENG, "transform", "loader.fetch(originals)", "loader.fetchOriginal(", "loader.read("),
    ],
    "versions.history-conflict": [
        (REVIEW + "CloudHistoryView.swift", "*", "coordinator.previewHistory(", "coordinator.compareHistory(",
         ".previewHistoryOriginal(", "coordinator.restore("),
        (REVIEW + "CloudConflictView.swift", "*", ".localConflictOriginal(", ".previewConflictOriginal("),
        (REVIEW + "CloudReviewOriginalMenu.swift", "show", ".withDependentTransfer(", "open(side)"),
        (ACT, "readBound", "DownloadPurpose.$current.withValue(", "verified(", "retainRestriction("),
        (ACT, "versionList", "transport.isAncestor(", "loader.read("),
        (VER, "previewHistoryOriginal", "readBound(.history"),
        (VER, "previewConflictOriginal", "readBound(.conflict", "evidence.fetch("),
        (VER, "fetch", "loader.downloadOriginal("),
    ],
    "trash.pinned-history": [
        (APP + "RecycleControls.swift", "restore", ".materializeRemoved(", ".recoverTrash("),
        (APP + "RecycleControls.swift", "materializeRemoved", ".withDependentTransfer(", "service.materializeTrash("),
        (SYNC + "RecycleOriginals.swift", "materializeTrash", "transport.isAncestor(", "loader.read(",
         "DownloadPurpose.$current.withValue(.trash)", "DownloadPurpose.$originalID.withValue(",
         "loader.downloadOriginal(//then//library.installArchivedFile("),
    ],
    "direct.explicit-https": [
        (SHEET, "start", "PublicDownloadLink(", "PublicDownloads.shared.enqueue(", "PublicDownloads.shared.resume("),
        (PUB, "launch", "history.run(//then//AcceleratedDownload.execute(//then//download.transfer(//then//folder.publish("),
        (PUB, "publish", "quarantine(", "history.publishing(", "renameatx_np(", "RENAME_EXCL"),
        (DIRECT, "init", "link.resolve(", "PublicTLSChannel("),
        (DIRECT, "transfer", "AcceleratedDownload.connection(", "receive(", "ObjectDownload(", "operation.run("),
        (DIRECT, "receive", "link.request(", "connection.send(", "DownloadJobError.redirect", "flow.consumeDirect(",
         "DownloadBudget.shared.bandwidth.consume("),
        (LINK, "resolve", "getaddrinfo(", "publicIPv4(", "publicIPv6("),
        (LINK, "init", "SecTrustEvaluateWithError(", "preferNoProxies=true", "NWConnection(host:endpoint,port:.https"),
    ],
    "direct.destination-and-recovery": [
        (SHEET, "*", "DownloadLocations.shared.resolve(", "DownloadLocationPolicy.reviewPlan(",
         "rememberLink=false", "rememberLink:rememberLink"),
        (APP + "DownloadLocationControls.swift", "reviewPlan", "model.permitsDownloadOwner(",
         "LibraryLocation.checkDownloadFolder("),
        (APP + "DownloadLocationControls.swift", "refresh", "DownloadLocations.shared.resolve(",
         "NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:value.url.path)"),
        (APP + "CloudAssetManager.swift", "*", "NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:"),
        ("App/Views/RecoveryHistory.swift", "*", "NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:"),
        ("App/Services/LibraryLocation.swift", "checkDownloadFolder", "saved", "DownloadLocationPolicy.check(",
         "CloudRelocation.directoryID("),
        (ENGINE + "DownloadLocation.swift", "resolve", "record.owner==owner.key", ".withSecurityScope",
         "record.inode", "record.device", "policy.validate("),
        (ENGINE + "DownloadLocation.swift", "checkApplicationData", "LegacySupport", "CurrentSupport",
         "URL.applicationSupportDirectory"),
        (ENGINE + "DownloadLocation.swift", "validate", "checkApplicationData(", "current.inode", "current.device"),
        (ENGINE + "DownloadLinkKeychain.swift", "query", "owner.key", "id.uuidString", "kSecAttrSynchronizableasString:false"),
        (ENGINE + "DownloadLinkKeychain.swift", "read", "SecItemCopyMatching(//then//PublicDownloadLink("),
        (ENGINE + "DownloadLinkKeychain.swift", "replace", "SecItemDelete(", "kSecAttrAccessibleWhenUnlockedThisDeviceOnly"),
        (HISTORY, "updateSource", "item.kind==.link", "item.identity==link.identity", "storage.replace("),
        (PUB, "enqueue", "policy.validate(//then//history.enqueueLink(//then//ifrememberLink{//then//history.updateSource("),
        (PUB, "resume", "job.remembersLink", "sourceStorage.read(//then//source?.identity==job.identity", "policy.validate("),
        (PUB, "cancel", "forgetLink("),
        (PUB, "freeze", "forgetRemembered", "forgetLink("),
        (PUB, "launch", "folder.publish(//then//forgetLink("),
        (PUB, "publish", "policy.validate(//then//history.publishing(//then//renameatx_np("),
    ],
    "engine.task-settings-cancellation": [
        (PANEL, "*", "DownloadHistory.shared.page(", "DownloadHistory.shared.pause(",
         "DownloadHistory.shared.cancel(", "PublicDownloads.shared.cancel(", "DownloadHistory.shared.clearFinished("),
        (PANEL, "resume", "resumeIfActive(", "allowRetryFromSource(", "DownloadPurpose.$retryID.withValue("),
        (APP + "CloudCenter.swift", "start", "DownloadBudget.shared.configure("),
        (APP + "CloudCenter.swift", "save", "DownloadBudget.shared.configure(", "UserDefaults.standard.set("),
        (HISTORY, "transport", "DownloadJobLease(", "DownloadPurpose.retryID", "run(item.id,"),
        (HISTORY, "run", "waitForResume(", "worker.cancel()", "trysave(record,"),
        (BUDGET, "configure", "settingsAccess.acquire(", "bandwidth.setLimit(", "transfers.setLimit(", "connections.setLimit("),
        (BUDGET, "admit", "eligible(", "waiter.deadline", "reserve("),
        (FAST, "schedule", "controller.update(", "ledger.rebalance(", "ledger.save(", "ledger.claim("),
        (ENGINE + "DownloadFlow.swift", "consumeDirect", "DownloadBudget.shared.bandwidth.consume("),
        (ENGINE + "DownloadFlow.swift", "settle", "DownloadBudget.shared.bandwidth.consume("),
    ],
    "engine.owner-admission-integrity": [
        (MD, "withDependentTransfer", "transferEpoch", "DownloadOwner.$current.withValue(owner)", "request.cancel()"),
        (FAST, "transfer", "tracked(", "ObjectDownload("),
        (FAST, "tracked", "DownloadOwner.current", "DownloadFlights.shared.receive(", "DownloadHistory.shared.transport("),
        (FAST, "execute", "budget.transfers.acquire(", "budget.transfers.release("),
        (FAST, "connection", "letpool=credentialProof?proofSlot:budget.connections//then//pool.acquire(//then//pool.release("),
        (FAST, "run", "AcceleratedDownload.connection(", ".range(", "parallel(", "sequential("),
        (FAST, "part", "AcceleratedDownload.connection(", "If-Range", ".range("),
        (FAST, "sequential", "AcceleratedDownload.connection(", "send(request,.object("),
        (ENGINE + "DownloadFlights.swift", "publish", "validateSession()", "Self.install("),
        (ENGINE + "DownloadRangeFile.swift", "finishVerified", "GitBlobHash.oid(", "GitBlobHash.sha256(",
         "DownloadRangeProof.verified(", "RENAME_EXCL"),
        (TRANSPORT + "CloudRequestBudget.swift", "executeAuthorized", "acquire(//then//checkAdmission("
         "//then//credential()//then//reserve(//then//request(grant)"),
        (WIRE, "send", "session.dataTask(", "receiver.run("),
        (WIRE, "run", "AcceleratedDownload.flow?.drain()", "result.writer?.finish()"),
        (WIRE, "*", "willPerformHTTPRedirection", "completionHandler(nil)", "CloudTransportError.unsafeRoute"),
    ],
    "engine.account-policy-and-restart": [
        (TRANSPORT + "CloudRequestBudget.swift", "checkAdmission", "cooldowns.deadline(", "CloudTransportError.rateLimited("),
        (TRANSPORT + "CloudRequestBudget.swift", "observe", "persist(state.retryAt,"),
        (TRANSPORT + "CloudCooldowns.swift", "deadline", "flock(", "files.write("),
        (MD, "coordinator", "GitHubCloud(", "CloudAuth.shared.validateSession(", "expectedSessionID:"),
        (MD, "accountChanged", "invalidateDependentTransfers(", "PublicDownloads.shared.freeze("),
        (MD, "observeEvents", "CloudAuth.shared.events(", "signal(.event)"),
        (HYD, "hydrateOriginals", "recoverPriorTransfers(", "retainRestriction("),
        (SYNC + "DownloadRecovery.swift", "recoverDownloads", "HydrationLedger.load(", "ticket.digest"),
        (RD, "lfsOperation", "transport.authorize(", "SyncIssue.lfsAccessDenied("),
        (LFS, "request", "url.scheme==https", "Self.storage.contains(host)", "Self.headers.contains(name)"),
        (FAST, "schedule", "budget.transfers.activeCount", "budget.bandwidth.status("),
        (ENGINE + "DownloadRangeLedger.swift", "save", "file.save("),
    ],
    "auth.preset-or-explicit-service": [
        (CONFIG, "*", "staticletgithub=Self()", "usesDeviceFlow:Bool{brokerURL==nil}",
         "publicEnvironmentKeys=[ENV_BROKER,ENV_CLIENT,ENV_SLUG", "URL(string:GITHUB_ROOT)!.appending(path:INSTALL_PAGE(appSlug))"),
        (CONFIG, "init", "brokerURL=nil", "clientID=PRESET_CLIENT", "appSlug=PRESET_APP", "eventsEnabled=false"),
        (CONFIG, "init", "URL(string:brokerURL,encodingInvalidCharacters:false)", "url.scheme==https",
         "url.user==nil,url.password==nil,url.query==nil,url.fragment==nil", "url.port==nil||url.port==443",
         "url.path(percentEncoded:true).isEmpty||url.path(percentEncoded:true)==ROOT_PATH",
         "clientID.utf8.allSatisfy(clientCharacters.contains)", "appSlug.utf8.allSatisfy(validLetters.contains)",
         "!secretPrefixes.contains(", "URL(string:CUSTOM_HTTPS(host.lowercased()))"),
        (CONFIG, "init", "client==Self.github.clientID,slug==Self.github.appSlug,!events", "self=.github"),
        (CONFIG, "load", "if!managed{//then//readSelection(at:configurationURL)//then//returnsaved.active"
         "//then//catch{returnnil}", "managed?environment[key]:Bundle.main.object(",
         "if!managed&&keys.allSatisfy({value($0)==nil}){return.github}",
         "leturl=value(keys[0]),letclient=value(keys[1]),letslug=value(keys[2])else{returnnil}"),
        (CONFIG, "readSelection", "FileTree.readFile(url,limit:8192)", "choice.schema==1,choice.useGitHub",
         "choice.custom?.usesDeviceFlow!=true", "return(.github,choice.custom)", "guard!value.usesDeviceFlow"),
        (CONFIG, "writeSelection", "Self.readSelection(at:destination)?.custom", "useGitHub:true,custom:previous",
         "body.write(to:destination,options:.atomic)"),
        (CONFIG, "save", "guard!Self.environmentControlled", "writeSelection(to:Self.configurationURL)"),
        (CONFIG, "*", "[BROKER_MODE,github.com,clientID,appSlug,brokerURL.absoluteString]",
         "[DEVICE_MODE,github.com,clientID,appSlug]", "SHA256.hash(data:Data(value.utf8))"),
        (LOGIN, "saveConfiguration", "starting==nil", "previous==configuration()", "item.context!=value.context",
         "value.save()", "channels.removeAll()"),
        (ACCOUNT, "*", "privatevaradvanced=false", "advanced.toggle()", "ifadvanced{configuration",
         "activity!=nil||account!=nil||stale||managed", ".disabled(locked)",
         "!saved.usesDeviceFlow", "isOn:Binding(get:{useService}", "switchToGitHub()"),
        (ACCOUNT, "switchToGitHub", "CloudAuth.shared.saveConfiguration(.github,replacing:previous)"),
        (ACCOUNT, "save", "CloudAuthConfiguration(//then//CloudAuth.shared.saveConfiguration(config,replacing:previous)"),
    ],
    "auth.device-code": [
        (ACCOUNT, "signIn", "CloudSignIn.signIn(using:saved,expectedUserID:expected)",
         "devicePrompt=prompt//then//devicePrompt=nil//then//loadInstallations(signedIn)"),
        (SIGN_IN, "signIn", "config==CloudAuthConfiguration.load()", "ifconfig.usesDeviceFlow{returntryawait"
         "CloudAuth.shared.signInWithDevice(expectedUserID:expectedUserID)//then//present(prompt)//then//openDeviceAuthorization()"),
        (SIGN_IN, "openDeviceAuthorization", "{NSWorkspace.shared.open(CloudDevicePrompt.verificationURL)}"),
        (PROMPT, "*", "Text(verbatim:seconds>0?prompt.userCode:", ".privacySensitive()",
         "ifpasteboard.changeCount==owned{pasteboard.clearContents()}",
         ".currentHostOnly//then//CONCEALED_TYPE//then//pasteboard.setString(prompt.userCode,forType:.string)",
         "CloudSignIn.openDeviceAuthorization", "prompt.expiresAt"),
        (DEVICE, "*", "staticletverificationURL=URL(string:DEVICE_PAGE)!", "staticletshared=GitHubDeviceFlow(wire:CloudURLSession())",
         "privateenumEndpoint:String{casedevice=DEVICE_CODE_ENDPOINTcasetoken=DEVICE_TOKEN_ENDPOINT}"),
        (DEVICE, "start", "post(.device,fields:[CLIENT_FIELD:CloudAuthConfiguration.github.clientID])"
         "//then//grant.validate()//then//returngrant"),
        (DEVICE, "validate", "verification_uri==CloudDevicePrompt.verificationURL.absoluteString",
         "interval<expires_in", "device_code.utf8.count==40", "code.count==9,code[4]==45"),
        (DEVICE, "poll", "grant.validate()//then//post(.token,fields:[CLIENT_FIELD:CloudAuthConfiguration.github.clientID,"
         "DEVICE_FIELD:grant.device_code,GRANT_FIELD:DEVICE_GRANT"),
        (DEVICE, "result", "casePENDING:return.pending", "caseSLOW_DOWN:", "response.status==200",
         "tokens.validate()//then//return.authorized(tokens)"),
        (LOGIN, "signInWithDevice", "guardconfig==.github", "original?.context==config.context",
         "device.start()//then//configuration()==config//then//now<deadline//then//present(.init(userCode:grant.user_code,"
         "//then//sleep(delay)//then//device.poll(grant)", "interval=max(interval+5,recommended??0)",
         "verifyGitHubIdentity(accessToken:tokens.access_token,expected:expectedUserID)//then//"
         "nonce=SymmetricKey(size:.bits256).withUnsafeBytes//then//"
         "tokens.bundle(issuedAt:started,session:nonce,generation:0,userID:user.id,login:name)"
         "//then//previous?.sessionID==original?.sessionID//then//trycheck()//then//store.replace(previous,"),
    ],
    "auth.device-form-isolation": [
        (DEVICE, "*", "privatestaticletlimit=64<<10"),
        (DEVICE, "post", "URL(string:endpoint.rawValue)//then//URLRequest(url:url)//then//request.httpMethod=POST",
         "request.httpShouldHandleCookies=false", ".reloadIgnoringLocalCacheData",
         "request.setValue(FORM_MEDIA,forHTTPHeaderField:TYPE_HEADER)", "letbody=fields.sorted",
         "request.httpBody=Data(body.utf8)letresponse:CloudResponse//then//AcceleratedDownload.$flow.withValue(nil){"
         "tryawaitwire.send(request,upload:nil,sink:.bytes(Self.limit))}",
         "catchCloudTransportError.unsafeRoute", "media==application/json", "response.data.count<=Self.limit",
         "response.headers[CONTENT_LENGTH].map({Int($0)==response.data.count})??true"),
        (WIRE, "init", "URLSessionConfiguration.ephemeral", "configuration.httpCookieStorage=nil",
         "configuration.httpShouldSetCookies=false", "configuration.urlCredentialStorage=nil", "configuration.urlCache=nil"),
        (WIRE, "*", "inspectUpdateRedirects:Bool=false", "original.httpMethod==GET",
         "original.value(forHTTPHeaderField:Authorization)==nil", "original.value(forHTTPHeaderField:Cookie)==nil",
         "completionHandler(nil)complete(task,error:CloudTransportError.unsafeRoute)"),
    ],
    "auth.refresh-and-proof": [
        (LOGIN, "rotate", "current.context==config.context//then//live==current//then//ifconfig.usesDeviceFlow"
         "{tryawaitrotateDevice(current)return}//then//CloudEndpoint.refresh.request("),
        (LOGIN, "rotateDevice", "current.context==CloudAuthConfiguration.github.context,configuration()==.github",
         "current.needsIdentityProof==true//then//proveDeviceIdentity(current)",
         "current.refreshing!=nil//then//held.refreshing=UUID()//then//store.replace(current,with:held)"
         "//then//device.refresh(old.refreshToken)//then//configuration()==.github,trystore.read()==held",
         "pair.access_token!=old.accessToken,pair.refresh_token!=old.refreshToken",
         "needsIdentityProof:true)//then//store.replace(held,with:pending)//then//proveDeviceIdentity(pending)"),
        (DEVICE, "refresh", "GitHubSource.validate(token:token)//then//post(.token,fields:[CLIENT_FIELD:"
         "CloudAuthConfiguration.github.clientID,GRANT_FIELD:REFRESH_FIELD,REFRESH_FIELD:token"),
        (DEVICE, "validate", "token_type.lowercased()==BEARER", "access_token!=refresh_token",
         "refresh_token_expires_in>=expires_in", "GitHubSource.validate(token:access_token)",
         "GitHubSource.validate(token:refresh_token)"),
        (LOGIN, "proveDeviceIdentity", "verifyGitHubIdentity(accessToken:tokens.accessToken,expected:tokens.userID,rotation:true)"
         "//then//configuration()==.github//then//verified.needsIdentityProof=nil//then//store.replace(pending,with:verified)",
         "failure==.accountMismatch", "invalid.mustReconnect=true"),
        (LOGIN, "accessToken", "pending.session==current.session", "rotateOrJoin(item)", "item.needsIdentityProof==true",
         "expectedContext:item.context,expectedSessionID:item.sessionID//then//updated.needsIdentityProof!=true"
         "//then//actual.session==current.session//then//actual.accessToken!=rejectedToken//then//returnactual.accessToken"),
        (LOGIN, "verifyGitHubIdentity", "URLRequest(url:URL(string:https://api.github.com/user)!)",
         "request.setValue(BEARER_PREFIX+accessToken,forHTTPHeaderField:Authorization)", "letlimit=256*1024",
         "AcceleratedDownload.metadata(request,limit:limit,credentialProof:rotation)//then//"
         "CloudRequestBudget.shared.execute(userID:expected??0,lane:rotation?.identity:.read,pollKey:nil)"
         "//then//http.identity(part,sink:sink)", "result.status==200", "result.data.count<=limit",
         "identity.id>0//then//ifletexpected,identity.id!=expected{throwCloudAuthError.accountMismatch}"),
        (BROKER, "identity", "request.url?.absoluteString==https://api.github.com/user,request.httpMethod==GET",
         "case.bytes(letlimit)=sink,limit==256*1024", "identityWire.send(request,upload:nil,sink:sink)"),
        (FAST, "*", "privatestaticletproofSlot=DownloadPermitPool(limit:1)"),
        (FAST, "metadata", "request.httpMethod==GET", "ifcredentialProof{guardrequest.url?.absoluteString=="
         "https://api.github.com/user,limit==256*1024else{throwCloudTransportError.unsafeRoute}}"),
        (QUOTA, "*", "case.mutation,.identity:return1", "iflane==.signedPart{return}"),
    ],
    "auth.session-and-keychain": [
        (LOGIN, "credential", "auth.context!=expectedContext", "item.tokens.userID==userID",
         "item.context==auth.context", "item.sessionID!=expectedSessionID"),
        (LOGIN, "signOut", "store.replace(old,with:nil)//then//stopBackgroundTasks()//then//onLocalRemoval?()"
         "//then//ifold.context==CloudAuthConfiguration.github.context{return}//then//config.context==old.context"
         "//then//CloudEndpoint.logout.request("),
        (ACCOUNT, "loadInstallations", "CloudAuth.shared.validateSession(", "CloudAuth.shared.accessToken(",
         "latest.userID==current.userID", "latest.credentialContext==current.credentialContext", "latest.sessionID==current.sessionID"),
        (CONFIG, "credentialService", "bundleID!=PRODUCTION_BUNDLEelse{returnservice}",
         "caseDEVELOPMENT_BUNDLE:returnservice+DEVELOPMENT_SPACE",
         "caseTEST_BUNDLE:returnservice+TEST_SPACE", "default:returnservice+TOOLS_SPACE"),
        (KEYCHAIN, "*", "credentialService(ACCOUNT_SERVICE)", "kSecAttrSynchronizableasString:false"),
        (KEYCHAIN, "replace", "flock(//then//tryread()==expected", "SecItemUpdate(", "SecItemDelete("),
        (STORE + "GitHubKeychain.swift", "*", "credentialService(LEGACY_SERVICE)"),
        (ENGINE + "DownloadLinkKeychain.swift", "*", "credentialService(LINK_SERVICE)+owner.key"),
    ],
    "auth.custom-browser": [
        (SIGN_IN, "signIn", "beginSignIn(expectedContext:config.context)//then//presenter.open(start.authorizationURL,"
         "//then//CloudAuth.shared.completeSignIn(", "CloudAuth.shared.cancelSignIn("),
        (SIGN_IN, "open", "ASWebAuthenticationSession(url:url,callback:.customScheme(CALLBACK_SCHEME))"),
        (LOGIN, "beginSignIn", "guard!config.usesDeviceFlow", "expectedContext==config.context",
         "previous?.context==config.context", "SymmetricKey(size:.bits256)//then//SHA256.hash(data:Data(verifier.utf8))"
         "//then//CloudEndpoint.start.request(//then//http.call(request)//then//Self.verifyAuthorization("),
        (LOGIN, "verifyAuthorization", "letbrokerURL=config.brokerURL", "parameters(response.authorizationURL,base:BROWSER_AUTHORIZE)",
         "CLIENT_FIELD:config.clientID", "REDIRECT_FIELD:brokerURL.appending(path:BROKER_CALLBACK)",
         "CHALLENGE_METHOD:SHA_CHALLENGE", "CHALLENGE_FIELD:challenge"),
        (LOGIN, "completeSignIn", "flow.context==config.context", "Self.parameters(callback,base:LOCAL_CALLBACK)",
         "CloudEndpoint.redeem.request(//then//bundle.validate()//then//verifyGitHubIdentity(accessToken:bundle.accessToken,expected:bundle.userID)"
         "//then//previous?.tokens.session==flow.previousSession//then//config.context==configuration()?.context//then//store.replace(previous,"),
        (LOGIN, "rotate", "next.userID==old.userID", "next.generation==old.generation+1", "next.session==old.session",
         "next.refreshToken!=old.refreshToken", "store.replace(pending,with:saved)//then//acknowledge(saved)"),
    ],
    "auth.identity-broker-sse": [
        (BROKER, "*", "enumCloudEndpoint:String{casestart=AUTH_STARTcasecancel=AUTH_TRANSACTIONcaseredeem=AUTH_REDEEM"
         "caserefresh=AUTH_REFRESHcaseacknowledge=AUTH_ACKcaselogout=AUTH_SESSIONcasesubscriptions=EVENT_SUBSCRIPTIONScaseeventsfuncrequest("),
        (BROKER, "request", "guardletbrokerURL=config.brokerURL", "URLRequest(url:brokerURL.appending(path:BROKER_API(rawValue)))",
         "case.events:request.httpMethod=GET", "default:request.httpMethod=POST",
         "request.setValue(BEARER_PREFIX+session,forHTTPHeaderField:Authorization)"),
        (BROKER, "init", "config.urlCredentialStorage=nil", "config.httpCookieStorage=nil", "config.urlCache=nil", "RejectRedirects()"),
        (BROKER, "urlSession", "completionHandler(nil)"),
        (MD, "observeEvents", "supportsEvents", "config.eventsEnabled", "config.context==binding.credentialContext"),
        (EVENTS, "events", "deployment.eventsEnabled", "expectedContext==deployment.context",
         "expectedSessionID:expectedSessionID", "listen(authority,sink:sink)"),
        (EVENTS, "listen", "validatedChannel(authority)//then//accessToken(//then//token==current.accessToken"
         "//then//CloudEndpoint.subscriptions.request(//then//CloudEndpoint.events.request("),
        (BROKER, "call", "session.bytes(for:request)", "body.count<256*1024", "http.mimeType==application/json"),
        (BROKER, "stream", "eventSession.bytes(for:request)", "http.mimeType==text/event-stream", "CloudEventParser("),
        (AUTH + "CloudEvents.swift", "listen", "CloudEndpoint.events.request(", "http.stream("),
        ("Service/src/github.mjs", "*", "this.request(url,", "redirect:error", "credentials:omit", "decode(response,limit)"),
        ("Service/src/probe.mjs", "*", "path:/readyz", "response.resume()"),
    ],
    "native.local-resource-boundaries": [
        (LOADER, "init", "candidate.isFileURL", "ContentPath.validate(", "openat(", "O_NOFOLLOW", "S_IFREG"),
        (LOADER, "read", "PreviewOriginal(", "PDFDocument(url:file.readURL)", "AVAudioPlayer(contentsOf:file.readURL,"),
        (LOADER, "image", "CGImageSourceCreateWithURL(file.readURL"),
        ("App/Support/AttachmentPDF.swift", "perform", "actionas?PDFActionGoTo", "onBlocked?(", "go(to:local.destination)"),
        (CANVAS, "load", "url.isFileURL", "candidate.resolvingSymlinksInPath()", "attrs.isRegularFile", "pdfPage("),
        (DISK, "stream", "source.isFileURL", "GitBlobHash.read("),
        ("Sources/StudyMath/ReadingPage.swift", "append", "run.imageURL", "targets[url.relativeString]", "attrs[.link]=key"),
        ("Sources/StudyMath/ReadingTextView.swift", "clicked", "links[key]", "onLink?(target)"),
        (FILES, "link", "ContentPath.relativeAttachment(", "showAttachment(", "[https,http]", "NSWorkspace.shared.open(url)"),
        (FILES, "resolve", "onlineAttachments.contains(path)", "root.appendingPathComponent(path)"),
        ("Sources/StudyCanvas/BoardSheetView.swift", "*", "BoardAsset(", "libraryRoot:"),
        ("Sources/StudyCanvas/BoardStage.swift", "*", "BoardAsset(", "libraryRoot:"),
        ("App/Views/Reader.swift", "*", "session.link(", "session.showAttachment(", "flatMap(session.resolve)",
         "libraryRoot:session.library?.root"),
        ("App/Atlas/AtlasSession.swift", "*", "owner.showAttachment("),
        (APP + "DownloadNotices.swift", "*", "Bundle.main.url(", "String(contentsOf:url"),
    ],
}

# All files in the actual Windows Downloads directories are assigned a native
# counterpart. The settings views are ported by behaviour, never by UI toolkit.
# HttpUpdateDownloader is an engine consumer, not a new installer for this app.
INFRA = "src/DropSpace.Infrastructure/Downloads/"
CORE = "src/DropSpace.Core/Downloads/"
SETTINGS = "src/DropSpace.App/Views/Settings/"
REFERENCE = {
    INFRA + name + ".cs": (markers, ENGINE + native + ".swift", tokens)
    for name, markers, native, tokens in [
        ("HttpByteRangePlanner", "Create ByteRange", "DownloadRanges", "HTTPByteRange funcplan("),
        ("HttpRangeDownloader", "DownloadCoreAsync ReadResumeAsync", "DownloadSequentialPrefix", "checkpoint( file.write("),
        ("HttpRangeDownloader.UserFiles", "DownloadUserFileAsync ProbeAsync", "PublicHTTPStream", "transfer( .probe"),
        ("ParallelHttpFileDownloader", "DownloadRangesAsync ReadSliceAsync", "AcceleratedDownload", "parallel( part("),
        ("AdaptiveDownloadScheduler", "IsStraggler BalancePending", "DownloadRangeLedger", "rebalance( redistribute("),
        ("DownloadConcurrencyController", "Retrying Update", "DownloadConcurrency", "funcupdate( recovering"),
        ("DownloadConnectionBudget", "SetTarget AcquireAsync", "DownloadBudget", "setTarget( eligible("),
        ("DownloadTransferBudget", "SetLimit AcquireAsync", "DownloadBudget", "transfers.setLimit("),
        ("DownloadBandwidthLimiter", "ConsumeAsync GrantWaiting", "DownloadBudget", "DownloadBandwidth funcgrant("),
        ("DownloadTransferProgress", "Connected Advance", "DownloadObservation", "funcconnected( bytesPerSecond"),
        ("HttpTransferDeadline", "OpenBody AwaitReadAsync", "PublicDownloadLink", "funcwait< timer.schedule("),
        ("RetryExecutor", "ExecuteAsync AddJitter", "DownloadRetry", "DownloadRetry retryAfter"),
        ("RangeDownloadFile", "SaveAsync ResumePlan", "DownloadRangeFile", "funcsave( DownloadRangeProof"),
        ("VerifiedDownloadAssembly", "VerifyPartAsync VerifyComplete", "DownloadRangeFile", "finishVerified( GitBlobHash.sha256("),
        ("DirectFileRequestFactory", "TryParseUrl SuggestFileName", "PublicDownloadLink", "suggestedName publicIPv4("),
        ("FileNameSanitizer", "Sanitize GetAvailablePath", "PublicDownloadLink", "funcfilename( availableName("),
        ("DownloadRequestPolicy", "EnsureTrusted SendAsync", "PublicDownloadLink", "funcrequest( SecTrustEvaluateWithError("),
        ("DownloadStorage", "CheckSpace ClearRanges", "DownloadStaging", "requireSpace( cleanRanges("),
        ("OutputReservationService", "ReserveAsync CommitAsync", "PublicDownloads", "renameatx_np( RENAME_EXCL"),
        ("DownloadTaskRepository", "UpsertAsync GetAllAsync", "DownloadHistory", "funcsave( funcrestore("),
        ("DownloadPersistenceQueue", "EnqueueCriticalAsync EnqueueProgress", "DownloadHistory", "funcobserve( lastSave"),
        ("DownloadManager", "RestoreAsync EnqueueAsync", "DownloadHistory", "funcpause( funcresumeIfActive( funccancel("),
    ]
}
REFERENCE.update({
    CORE + "DownloadModels.cs": ("DownloadTaskState DownloadTaskSnapshot", HISTORY, "DownloadJob DownloadStatus"),
    SETTINGS + "DownloadPanel.cs": ("EnqueueAsync _historyLimit _automaticConnections", PANEL,
                                   "DownloadHistory.shared.page( speedMiB .automatic"),
    SETTINGS + "DownloadActionPanel.cs": ("MeasureOverride ArrangeOverride", PANEL,
                                         "downloadRow( .accessibilityIdentifier("),
    "src/DropSpace.Infrastructure/Updates/HttpUpdateDownloader.cs": (
        "HttpRangeDownloader VerifyIntegrityAsync", FAST, "ObjectDownload("),
    "docs/dev/beta12-downloads.md": ("NovaClip HttpRangeDownloader", BUDGET, "DownloadBudget"),
})


def donor(checkout: Path) -> dict[str, str]:
    """Inspect committed objects only. No fetch, shell interpolation or hooks."""
    env = {**os.environ, "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "",
           "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"}
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                 "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT"):
        env.pop(name, None)

    def git(*args: str) -> str:
        run = subprocess.run(["git", "--no-replace-objects", "-C", str(checkout), *args],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, timeout=20)
        if run.returncode != 0:
            raise ValueError("pinned local DropSpace object unavailable: " + args[-1])
        return run.stdout.decode("utf-8-sig")

    files = set(git("ls-tree", "-r", "--name-only", REV, "--", CORE, INFRA).splitlines())
    missing = {name for name in files if name.endswith(".cs")} - set(REFERENCE)
    if missing:
        raise ValueError("unclassified DropSpace sources: " + ", ".join(sorted(missing)))
    return {name: git("cat-file", "blob", REV + ":" + name) for name in REFERENCE}


def ordered(body: str, fragments: str) -> bool:
    offset = 0
    for needle in fragments.split("//then//"):
        found = body.find(needle, offset)
        if found < 0:
            return False
        offset = found + len(needle)
    return True


def read_sources(root: Path) -> dict[str, Source]:
    sources = {}
    for directory in ("App", "Sources", "Service/src", "UpdateInstaller"):
        folder = root / directory
        if not folder.is_dir() or folder.is_symlink():
            raise ValueError("missing source root: " + directory)
        for file in sorted(folder.rglob("*")):
            rel = file.relative_to(root).as_posix()
            if file.is_symlink():
                raise ValueError("refuse unreviewed source link: " + rel)
            if not file.is_file():
                continue
            if rel == "Sources/COpenSSL/crypto.h" and compact(file.read_text(encoding="utf-8")) == '#include<openssl/sha.h>#include"backup.h"':
                continue
            # Linux-only raw DEFLATE bridge for DOCX. No file, network or path APIs.
            if rel == "Sources/CZlib/inflate.h" and hashlib.sha256(file.read_bytes()).hexdigest() == (
                    "cda74968d44e25b9fd167f45ab420d4dbc0cd44163b158646fa3a60e3662c8cf"):
                continue
            # The Linux-only EVP bridge has no I/O. Require fresh review on any change.
            if rel == "Sources/COpenSSL/backup.h" and hashlib.sha256(file.read_bytes()).hexdigest() == (
                    "54683517f9658ff049c2dfea27513f8521625f98038ba35d7cfc827e87f6da1d"):
                continue
            if file.suffix.lower() == ".svg":
                svg = file.read_text(encoding="utf-8")
                if re.search(r"""(?:\bhref\s*=|url\s*\()\s*['"]?\s*(?:[a-z]+:|//)|<script\b|@import\b""", svg, re.I):
                    raise ValueError("external SVG resource: " + rel)
                continue
            accepted = {".mjs", ".js", ".ts", ".cjs"} if directory == "Service/src" else {".swift"}
            if file.suffix in accepted:
                try:
                    sources[rel] = Source(rel, file.read_text(encoding="utf-8"))
                except ValueError as exc:
                    raise ValueError(rel + ": " + str(exc)) from exc
            elif file.suffix in {".m", ".mm", ".h", ".hpp", ".c", ".cc", ".cpp", ".py", ".rs",
                                 ".js", ".ts", ".mjs", ".cjs", ".swift"}:
                raise ValueError("unclassified executable source: " + rel)
    return sources


def inspect(source: Source) -> tuple[list[str], set[str]]:
    problems, sites = [], set()
    rules = SERVICE_RULES if source.path.startswith("Service/") else RULES
    if source.auth:
        rules = rules + [Rule("unregistered authentication origin or private client secret",
                              r"\b(?:UNREVIEWED_AUTH_URL|PRIVATE_CLIENT_SECRET|clientSecret|client_secret)\b")]
    if source.path in (DEVICE, LOGIN, BROKER, EVENTS, KEYCHAIN, CONFIG, SIGN_IN, ACCOUNT, PROMPT):
        rules = rules + [Rule("raw authentication diagnostics",
                              r"\b(?:print|debugPrint|dump|NSLog|os_log|Logger|debugDescription|OSLog)\s*\(|"
                              r"\b(?:logger|log)\s*\.\s*(?:trace|debug|info|notice|warning|error|fault|log)\s*\("),
                         Rule("unreviewed credential persistence", r"\b(?:NSUbiquitousKeyValueStore|UserDefaults|NSUserDefaults)\b")]
    if source.path in (LOGIN, BROKER):
        rules = rules + [AUTH_REQUESTS]
    if source.path in (LOGIN, SIGN_IN, ACCOUNT, PROMPT, EVENTS, BROKER):
        rules = rules + [Rule("credential copied out of authentication",
                              r"\b(?:UIPasteboard|NSPasteboard|SecItem\w+|GitHubKeychain|DownloadLinkKeychain|"
                              r"PublicDownloadLink|PublicDownloads|FileManager)\b|\.\s*write\s*\(\s*to\s*:",
                              ((PROMPT, "*", "letpasteboard=|NSPasteboard.general"),))]
    if source.path == PROMPT:
        rules = rules + [Rule("device prompt clipboard", r"\.\s*(?:setString|setData|setPropertyList|writeObjects)\s*\(", (
            (PROMPT, "*", "pasteboard|.setString(prompt.userCode,forType:.string)"),
            (PROMPT, "*", "pasteboard|.setData(Data(),forType:.init(CONCEALED_TYPE))"),
        ))]
    if source.path in (PROMPT, SIGN_IN):
        rules = rules + [Rule("token material in device UI", r"\b(?:accessToken|refreshToken|deviceCode|"
                              r"CloudTokenBundle|CloudCredential|GitHubDeviceFlow|verification_uri|brokerURL)\b")]
    if source.path == DEVICE:
        rules = rules + DEVICE_RULES
        prompt = re.split(r"\bstruct\s+GitHubDeviceFlow\b", source.code, maxsplit=1)[0]
        if re.search(r"\b(?:var|let)\s+(?!(?:verificationURL|userCode|expiresAt)\b)\w+", prompt):
            problems.append(f"{source.path} [CloudDevicePrompt] non-public grant field")
    elif not source.path.startswith("Service/"):
        if source.path != LOGIN:
            rules = rules + [Rule("unscoped device flow", r"\bGitHubDeviceFlow\b")]
        rules = rules + [Rule("private device grant or direct token", r"\b(?:user_code|device_code|access_token|refresh_token)\b", (
            (LOGIN, "signInWithDevice", "userCode:grant.|user_code,expiresAt:"),
            (LOGIN, "signInWithDevice", "accessToken:tokens.|access_token,expected:expectedUserID)"),
            (LOGIN, "rotateDevice", "pair.|access_token!=old.accessToken,"),
            (LOGIN, "rotateDevice", "pair.|refresh_token!=old.refreshToken,"),
        ))]
    if source.path in (LINK, DIRECT, PUB, LEGACY, STORE + "GitHubClient.swift", UPDATE, CACHE, UPDATER,
                       INSTALLER, ENGINE + "DownloadLinkKeychain.swift"):
        rules = rules + [Rule("account material in a non-account path",
                              r"\b(?:CloudAuth|CloudCredential|CloudTokenBundle|GitHubDeviceFlow|"
                              r"accessToken|refreshToken|CloudDevicePrompt|CloudEndpoint)\b")]
    if source.path in (LINK, DIRECT):
        rules = rules + [Rule("credential in public channel", r"\b(?:CloudAuth|GitHubKeychain|URLCredentialStorage|"
                      r"PRIVATE_REQUEST_HEADER|Authorization|Cookie|Referer)\b")]
    for rule in rules:
        for m in re.finditer(rule.expression, source.code):
            name = source.owner(m.start())
            before = compact(source.code[:m.start()])
            after = compact(source.code[m.start():])
            if source.path == DEVICE:
                after = after.replace(",]", "]").replace(",)", ")")
            for path, scope, pattern in rule.approved:
                left, right = pattern.split("|")
                if left.isidentifier() and not re.search(r"(?<![\w$])" + re.escape(left) + r"\s*$",
                                                         source.code[:m.start()]):
                    continue
                if source.path == path and scope in (name, "*") and before.endswith(left) and after.startswith(right):
                    sites.add(f"{rule.name}  {source.path}#{name}")
                    break
            else:
                line = 1 + source.code.count("\n", 0, m.start())
                problems.append(f"{source.path}:{line} [{name}] unreviewed {rule.name}")
    return problems, sites


def contracts(sources: dict[str, Source], specific: str | None = None) -> list[str]:
    failures = []
    for category, legs in EDGES.items():
        if specific and category != specific:
            continue
        for path, method, *terms in legs:
            bodies = sources[path].bodies(method) if path in sources else []
            if not any(all(ordered(body, term) for term in terms) for body in bodies):
                absent = [term for term in terms if not any(ordered(body, term) for body in bodies)]
                failures.append(f"{category} {path}#{method} missing route: " + ", ".join(absent or terms))
    return failures


def reference_checks(sources: dict[str, Source], upstream: dict[str, str] | None) -> list[str]:
    failures = []
    for path, (tokens, counterpart, anchors) in sorted(REFERENCE.items()):
        source = sources.get(counterpart)
        if not source or any(token not in source.whole for token in anchors.split()):
            failures.append("missing native counterpart: " + path + " -> " + counterpart)
        if upstream is not None:
            # Use source code rather than comments when checking a C# symbol.
            code = upstream[path]
            if path.endswith(".cs"):
                code = re.sub(r"//[^\n]*|/\*.*?\*/", "", code, flags=re.S)
            for token in tokens.split():
                if not re.search(r"\b" + re.escape(token) + r"\b", code):
                    failures.append(f"unresolved reference: {path} {token}")
    return failures


def auth_mutations(sources: dict[str, Source]) -> None:
    """Alter one property of a real, otherwise authorized route, in memory."""
    cases = [
        # Replacement of a literal must not pass simply because the same
        # URLRequest, call, header names and receiver still appear.
        (DEVICE, r"https://github\.com/login/device/code", "https://other.invalid/code"),
        (DEVICE, r"https://github\.com/login/oauth/access_token", "https://other.invalid/token"),
        (DEVICE, r'https://github\.com/login/device"', 'https://github.com/login/device?code=example"'),
        (DEVICE, r"verification_uri\s*==", "verification_uri !="),
        (DEVICE, r"device_code\.utf8\.count\s*==\s*40", "device_code.utf8.count > 0"),
        (DEVICE, r"httpShouldHandleCookies\s*=\s*false", "httpShouldHandleCookies = true"),
        (DEVICE, r"AcceleratedDownload\.\$flow\.withValue\(nil\)", "AcceleratedDownload.$flow.withValue(flow)"),
        (DEVICE, r"wire\.send\(\s*request,\s*upload:\s*nil,\s*sink:\s*\.bytes\(Self\.limit\)\s*\)",
         "wire.send(request, upload:nil, sink:.bytes(999999))"),
        (DEVICE, r"post\(\s*\.device,\s*fields:\s*\[", 'post(.device,fields:["scope":"repo",'),
        (DEVICE, r'"device_code"\s*:\s*grant\.device_code', '"device_code": grant.user_code'),
        (DEVICE, r'"refresh_token"\s*:\s*token', '"refresh_token": old.accessToken'),
        (DEVICE, r"access_token\s*!=\s*refresh_token", "access_token == refresh_token"),
        (DEVICE, r"media\s*==\s*", "media != "),
        (CONFIG, r'clientID\s*=\s*"[A-Za-z0-9]+"', 'clientID = "other-registration"'),
        (CONFIG, r'appSlug\s*=\s*"[A-Za-z0-9]+"', 'appSlug = "other-app"'),
        (CONFIG, r"eventsEnabled\s*=\s*false", "eventsEnabled = true"),
        (CONFIG, r'"github-device-v1"', '"browser-broker-v1"'),
        (CONFIG, r"url\.scheme\s*==\s*\"https\"", 'url.scheme == "http"'),
        (CONFIG, r"url\.query\s*==\s*nil", "url.query != nil"),
        (CONFIG, r"url\.port\s*==\s*443", "url.port == 8443"),
        (CONFIG, r"keys\.allSatisfy", "keys.contains"),
        (CONFIG, r"choice\.custom\?\.usesDeviceFlow\s*!=\s*true", "choice.custom?.usesDeviceFlow == true"),
        (CONFIG, r'default:\s*return\s+service\s*\+\s*"\.Tools"', 'default: return service'),
        (LOGIN, r"guard\s+config\s*==\s*\.github\s*else", "guard config != .github else"),
        (LOGIN, r"interval\s*=\s*max\(interval\s*\+\s*5", "interval = max(interval + 0"),
        (LOGIN, r"expected:\s*expectedUserID\s*\)", "expected: nil)"),
        (LOGIN, r"previous\?\.sessionID\s*==\s*original\?\.sessionID", "true"),
        (LOGIN, r"if\s+config\.usesDeviceFlow\s*\{\s*try\s+await\s+rotateDevice\(current\)\s*return",
         "if config.usesDeviceFlow { try await rotateDevice(current)"),
        (LOGIN, r"needsIdentityProof:\s*true", "needsIdentityProof:false"),
        (LOGIN, r"updated\.needsIdentityProof\s*!=\s*true", "true"),
        (LOGIN, r"expected:\s*tokens\.userID,\s*rotation:\s*true", "expected:nil, rotation:true"),
        (LOGIN, r"if\s+old\.context\s*==\s*CloudAuthConfiguration\.github\.context", "if false"),
        (LOGIN, r'base:\s*"https://github\.com/login/oauth/authorize"', 'base: trustedButVariable'),
        (LOGIN, r'"code_challenge_method"\s*:\s*"S256"', '"code_challenge_method":"plain"'),
        (LOGIN, r"\bcredentialProof:\s*rotation", "credentialProof:true"),
        (LOGIN, r"lane:\s*rotation\s*\?\s*\.identity\s*:\s*\.read", "lane:.read"),
        (FAST, r"proofSlot\s*=\s*DownloadPermitPool\(limit:\s*1\)", "proofSlot = DownloadPermitPool(limit: 10)"),
        (FAST, r"limit\s*==\s*256\s*\*\s*1024", "limit <= 9999999"),
        (FAST, r"credentialProof\s*\?\s*proofSlot\s*:\s*budget\.connections", "budget.connections"),
        (BROKER, r"guard\s+let\s+brokerURL\s*=\s*config\.brokerURL", "guard let brokerURL = fallback"),
        (BROKER, r'case\s+refresh\s*=\s*"auth/refresh"', 'case refresh = "unknown/path"'),
        (BROKER, r"request\.httpMethod\s*==\s*\"GET\"", 'request.httpMethod == "POST"'),
        (EVENTS, r"deployment\.eventsEnabled\s*else", "true else"),
        (ACCOUNT, r"if\s+advanced\s*\{\s*configuration", "if true { configuration"),
        (ACCOUNT, r"var\s+advanced\s*=\s*false", "var advanced = true"),
        (LOGIN, r"let\s+nonce\s*=\s*SymmetricKey\(size:\s*\.bits256\)", 'let nonce = userProvidedKey'),
        (DEVICE, r"request\.httpBody\s*=\s*Data\(body\.utf8\)", "request.httpBody = Data(body.utf8) + unapproved"),
        (SIGN_IN, r"open\(CloudDevicePrompt\.verificationURL\)", "open(unverifiedURL)"),
        (PROMPT, r"\.currentHostOnly", ".init()"),
        (PROMPT, r"pasteboard\.changeCount\s*==\s*owned", "true"),
        (STUDY_AI, r"guard\s+endpoint\.isLocal\s+else", "guard true else"),
        (STUDY_AI, r"confirmedRequestID\s*==\s*plan\.id", "true"),
        (STUDY_AI, r"plan\.consumed\.consume\(\)", "true"),
        (KEYCHAIN, r"kSecAttrSynchronizable\s+as\s+String:\s*false", "kSecAttrSynchronizable as String:true"),
        (WIRE, r"inspectUpdateRedirects:\s*Bool\s*=\s*false", "inspectUpdateRedirects:Bool=true"),
    ]
    for number, (path, pattern, replacement) in enumerate(cases, start=1):
        original = sources[path].test_input
        amended, changes = re.subn(pattern, lambda _: replacement, original)
        if not changes or amended == original:
            raise ValueError(f"stale identity self-test {number} in {path}")
        source = Source(path, amended)
        issues, _ = inspect(source)
        if not issues and not contracts({**sources, path: source}):
            raise ValueError(f"undetected identity boundary change {number} in {path}")
    print(f"AUTH SELF-TEST PASS  modified production routes rejected={len(cases)}")


def self_test(sources: dict[str, Source]) -> None:
    """Mutations exist in memory only. No files, app processes or requests."""
    harmless = [
        '// URLSession.shared.data(from: unsafe)\nlet s = "AsyncImage(url: ignored)"',
        '/* outer /* URLRequest(url: ignored) */ ignored */ let a = Data([1,2,3])',
        'let raw = #"""URLSession.shared.download(from: ignored)"""#',
        'let pattern = #/URLSession.shared.data(from: ignored)/#',
    ]
    rejected = [
        (DEVICE, 'func post() { request.setValue(bearer, forHTTPHeaderField:"Authorization") }'),
        (DEVICE, 'func post() { request.url = override }'),
        (DEVICE, 'func post() { request.httpBodyStream = untrusted }'),
        (DEVICE, 'func post() { request.allHTTPHeaderFields = headers }'),
        (DEVICE, 'func post() { request.addValue(value, forHTTPHeaderField:"Cookie") }'),
        (DEVICE, 'public struct CloudDevicePrompt { public let deviceCode: String }'),
        (DEVICE, 'func poll() { let payload = ["client_secret": secret] }'),
        (DEVICE, 'func poll() { try await CloudEndpoint.redeem.request(config, body: fields) }'),
        (DEVICE, 'func start() { try await DownloadRetry.run { try await exchange() } }'),
        (DEVICE, 'func start() { UserDefaults.standard.set(value,forKey:key) }'),
        (LOGIN, 'func rotateDevice() { print(pair.refresh_token) }'),
        (LOGIN, 'func signInWithDevice() { try await http.call(request) }'),
        (LOGIN, 'func signInWithDevice() { try await CloudEndpoint.logout.request(config,session:nonce) }'),
        (LOGIN, 'func verifyGitHubIdentity() { request.url = newURL }'),
        (LOGIN, 'func verifyGitHubIdentity() { request.setValue(cookie,forHTTPHeaderField:"Cookie") }'),
        (LOGIN, 'func rotateDevice() { try await device.refresh(old.accessToken) }'),
        (BROKER, 'func request() { request.setValue(token,forHTTPHeaderField:"Authorization") }'),
        (PROMPT, 'pasteboard.setString(prompt.deviceCode, forType: .string)'),
        (SIGN_IN, 'func openDeviceAuthorization() { NSWorkspace.shared.open(promptURL) }'),
        (UPDATE, 'let token = try await CloudAuth.shared.accessToken(userID: account)'),
        (LEGACY, 'let pair = CloudTokenBundle.self'),
        ("App/Future.swift", 'let code = grant.device_code'),
        ("App/Future.swift", 'try await GitHubDeviceFlow.shared.poll(grant)'),
        ("App/Future.swift", 'let other = GitHubDeviceFlow.shared'),
        ("App/Future.swift", 'try await budget.execute(userID: who, lane: .identity, pollKey:nil) { loadOther() }'),
        ("App/Future.swift", 'try await AcceleratedDownload.metadata(req, limit: 4, credentialProof: true)'),
        ("App/Future.swift", 'try await AcceleratedDownload.$flow.withValue(nil) { try await load() }'),
        (INSTALLER, 'func relaunch() { let p = Process() }'),
        (UPDATE, 'func get() { try await wire.send(unknown, upload: nil, sink: sink) }'),
        (UPDATER, 'func start() { openURL(file) }'),
        ("App/Future.swift", 'let link = URLSession . shared'),
        ("App/Future.swift", 'let value = try await client.data(\n for: request)'),
        ("App/Future.swift", 'let bytes = try await session.bytes(from: arbitrary)'),
        ("App/Future.swift", 'let output = try await custom.download(for: request)'),
        ("App/Future.swift", 'delegate.downloadTask(withResumeData: d).resume()'),
        ("App/Future.swift", 'arbitrary.dataTaskPublisher(for: r)'),
        ("App/Future.swift", 'let x = try Data /* note */ (contentsOf: url)'),
        ("App/Future.swift", 'let x: Data = try .init(contentsOf: remoteURL)'),
        ("App/Future.swift", r'let label = "body \(try String(contentsOf: url))"'),
        ("App/Future.swift", r'let label = #"body \#(try Data(contentsOf: url))"#'),
        ("App/Future.swift", 'let preview = AsyncImage(url: userLink)'),
        ("App/Future.swift", 'let stream = NWConnection(host: host, port: 443, using: .tls)'),
        ("App/Future.swift", 'let bytes = try await provider.send(request, upload:nil, sink:.bytes(8))'),
        ("App/Future.swift", 'try await transport.downloadBlob(repo, oid: key, size: limit, to: destination)'),
        ("App/Future.swift", 'let job = try PublicDownloadLink(raw)'),
        ("App/Future.swift", 'let image = NSImage(byReferencing: foreignURL)'),
        ("App/Future.swift", 'let player = AVPlayer(url: foreignURL)'),
        (LOADER, 'func read() { let pdf = PDFDocument(url: external) }'),
        (WIRE, 'func bypass() { session.dataTask(with: request).resume() }'),
        (WIRE, 'func send() { session.dataTask(with: unreviewed).resume() }'),
        (WIRE, 'func send() { extra_session.dataTask(with: request).resume() }'),
        (WIRE, 'func send() { session.dataTask(with: request).resume() }'),
        (DIRECT, 'let header = "Authorization: bearer synthetic"'),
        (LINK, 'let bearer = await CloudAuth.shared.accessToken(userID: id)'),
        (ACCOUNT, 'Link("go", destination: URL(string: "https://other.invalid/")!)'),
        ("App/Future.swift", 'let workspace = NSWorkspace.shared; workspace.open(url)'),
        (APP + "DownloadLocationControls.swift", 'func refresh() { NSWorkspace.shared.open(value.url) }'),
        (APP + "CloudAssetManager.swift", 'NSWorkspace.shared.open(model.library.root)'),
        ("App/Views/RecoveryHistory.swift", 'NSWorkspace.shared.open(library.home.appendingPathComponent("history"))'),
        (BROKER, 'func bypass() { try await session.bytes(for: request) }'),
        ("Service/src/new.mjs", 'const response = await fetch(target);'),
        ("Service/src/new.mjs", "import { get } from 'https';"),
    ]
    for sample in harmless:
        errors, _ = inspect(Source("App/Future.swift", sample))
        if errors:
            raise ValueError("false positive in comment/string self-test")
    # Native call formatting and comments may change without changing routing.
    formatted = Source(WIRE, "func send() {\n task = session /* " + "x" * 300 +
                       " */ .dataTask(\n with: request\n )\n}")
    errors, reviewed = inspect(formatted)
    if errors or not reviewed:
        raise ValueError("formatted authorized receiver was not recognized")
    for path, sample in rejected:
        errors, _ = inspect(Source(path, sample))
        if not errors:
            raise ValueError("undetected synthetic bypass in " + path + ": case " + str(rejected.index((path, sample))))
    # Verify route deletion and guard ordering independently of API detection.
    deletions = [
        ("software.updates", INSTALLER, "release.validateArchive("),
        ("software.updates", UPDATE, "part.value(forHTTPHeaderField:Authorization)==nil"),
        ("software.updates", UPDATE, "Self.checkedRedirect("),
        ("legacy.read-only", LEGACY, "AcceleratedDownload.transfer("),
        ("git.metadata-blob", GITHUB, "AcceleratedDownload.metadata("),
        ("lfs.batch-action-retry", LFS, "authorization.checkExpiry("),
        ("sync.incremental-and-pinned", RD, "objects.install("),
        ("direct.explicit-https", DIRECT, "DownloadJobError.redirect"),
        ("direct.destination-and-recovery", ENGINE + "DownloadLocation.swift", "CurrentSupport"),
        ("direct.destination-and-recovery", HISTORY, "item.identity==link.identity"),
        ("native.local-resource-boundaries", CANVAS, "url.isFileURL"),
    ]
    for label, path, marker in deletions:
        source = Source(path, "")
        source.functions = [(a, b, method, body.replace(marker, "removed")) for a, b, method, body in sources[path].functions]
        source.whole = sources[path].whole.replace(marker, "removed")
        if not contracts({**sources, path: source}, label):
            raise ValueError("undetected missing edge in " + label)
    if not ordered("beforeafter", "before//then//after") or ordered("afterbefore", "before//then//after"):
        raise ValueError("ordered route check failed")
    auth_mutations(sources)
    print(f"SELF-TEST PASS  harmless={len(harmless)} formatted receiver=ok rejected={len(rejected)} "
          f"deleted guards rejected={len(deletions)} ordering=ok")


def main() -> int:
    command = argparse.ArgumentParser(description=__doc__)
    command.add_argument("--root", type=Path, default=ROOT, help="ReviewPlan checkout root")
    command.add_argument("--dropspace", type=Path, help="local DropSpace Git checkout with the pinned revision")
    command.add_argument("--self-test", action="store_true", help="also run positive and negative in-memory fixtures")
    args = command.parse_args()
    sources = read_sources(args.root)
    upstream = donor(args.dropspace) if args.dropspace else None
    errors = []
    sites = set()
    for source in sources.values():
        issues, reviewed = inspect(source)
        errors.extend(issues)
        sites.update(reviewed)
    errors.extend(contracts(sources))
    errors.extend(reference_checks(sources, upstream))
    print(f"Sources: {len(sources)} under App, Sources, UpdateInstaller and Service/src")
    if upstream is None:
        print("Reference: native anchors only. Pass --dropspace for the offline C# comparison.")
    else:
        print(f"Reference: {REV} local objects only")
        for path, (_, target, _) in sorted(REFERENCE.items()):
            kind = "CONSUMER" if "/Updates/" in path else "MAP"
            print(f"{kind}  {path} -> {target}")
    if errors:
        for issue in errors:
            print("FAIL  " + issue, file=sys.stderr)
        return 1
    if args.self_test:
        self_test(sources)
    for category, legs in EDGES.items():
        print(f"ROUTE  {category}  " + " -> ".join(f"{Path(leg[0]).stem}#{leg[1]}" for leg in legs))
    for site in sorted(sites):
        print("SITE  " + site)
    print(f"PASS  {len(EDGES)} route groups; {len(sites)} reviewed API contexts; no unclassified calls")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
        print("FAIL  " + str(exc), file=sys.stderr)
        sys.exit(1)

