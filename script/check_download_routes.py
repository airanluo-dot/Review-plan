#!/usr/bin/env python3
"""Offline guard for ReviewPlan download routes. No credentials, build or HTTP.

Check reviewed I/O expressions in their enclosing Swift functions, and require
positive call edges at each layer. This is a lexical guard, not a compiler.
--dropspace checks local Git objects only, even in a partial clone.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
REV = "762419298d939f7a2584fac7dfa941e5ec52ef2a"
STORE = "Sources/StudyStore/"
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
UPDATE = STORE + "SoftwareUpdate/UpdateChannel.swift"
CACHE = STORE + "SoftwareUpdate/SoftwareUpdateStore.swift"
UPDATER = "App/SoftwareUpdate/SoftwareUpdater.swift"
INSTALLER = "UpdateInstaller/Installer.swift"

# Only structural literals matter to the checks. Hide all other string content,
# including examples, URLs, responses and localized copy. Executable expressions
# in Swift interpolation and JS templates are still inspected.
LITERALS = {
    "GET", "POST", "PUT", "DELETE", "https", "http", "Authorization", "Cookie", "Review plan", "ReviewPlan",
    "Contents/Info.plist", "/usr/bin/ditto", "Referer", "Range", "If-Range", "text/event-stream", "application/json",
    "github.com", "api.github.com", "https://api.github.com/user",
    "https://github.com/settings/installations", "https://github.com/settings/applications",
    "https://github.com/settings/billing",
    "error", "omit", "/readyz", "node:https", "node:http", "node:tls", "node:net",
    "node:http2", "undici", "axios", "node-fetch", "http2", "tls", "net",
}
START = re.compile(r'//|/\*|#+/|#*"""|#*"')
JS_START = re.compile(r"""//|/\*|["'\x60]""")
BLOCK = re.compile(r"/\*|\*/")


def scrub(text: str, js: bool = False) -> str:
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
        self.code = scrub(raw, js=path.endswith((".js", ".mjs", ".ts", ".cjs")))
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
        (UPDATE, "*", "|CloudURLSession(inspectUpdateRedirects:true)"),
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
        (UPDATE, "request", "|URLRequest(url:url)"),
        (GITHUB, "api", "|URLRequest(url:url)"), (LFS, "batch", "|URLRequest(url:url)"),
        (LFS, "request", "|URLRequest(url:url)"), (DIRECT, "transfer", "|URLRequest(url:link.url)"),
        (STORE + "GitHubClient.swift", "get", "|URLRequest(url:url)"),
        (AUTH + "CloudAuth.swift", "verifyGitHubIdentity", "|URLRequest(url:URL(string:https://api.github.com/user)!)"),
        (BROKER, "request", "|URLRequest(url:config.brokerURL.appending(path:"),
    )),
    Rule("wire dispatch", r"\.\s*send\s*\(", (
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
        (GITHUB, "api", "|authenticated(request,upload:upload,sink:sink,lane:.mutation)"),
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
        (AUTH + "CloudConfiguration.swift", "load", "|Data(contentsOf:configurationURL)"),
        ("Sources/ReviewBench/ReviewBench.swift", "main", "|Data(contentsOf:last)"),
        (APP + "DownloadNotices.swift", "*", "|String(contentsOf:url,encoding:.utf8)"),
        (LOADER, "read", "|PDFDocument(url:file.readURL)"),
        (LOADER, "read", "|AVAudioPlayer(contentsOf:file.readURL,"),
    )),
    Rule("image and PDF sources", r"\b(?:CGImageSourceCreateWithURL|CGPDFDocument|CGDataProviderCreateWithURL)\s*\(", (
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
        (APP + "CloudAssetManager.swift", "*", "|Link(~,destination:URL(string:https://github.com/settings/billing)!)"),
        ("App/CloudSignIn.swift", "open", "|ASWebAuthenticationSession(url:url,callback:"),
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
        (CON, "loadDirectory", "transport.discover(", "loader.manifest("),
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
        (FAST, "metadata", "retry{//then//connection{//then//$flow.withValue(//then//send(request,.bytes("),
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
        (FAST, "connection", "budget.connections.acquire(", "budget.connections.release("),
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
    "auth.identity-broker-sse": [
        (AUTH + "CloudAuth.swift", "verifyGitHubIdentity", "AcceleratedDownload.metadata(",
         "CloudRequestBudget.shared.execute(", "http.identity("),
        (BROKER, "identity", "https://api.github.com/user", "identityWire.send("),
        (BROKER, "request", "case.events:request.httpMethod=GET", "default:request.httpMethod=POST"),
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
            if rel == "Sources/COpenSSL/crypto.h" and compact(file.read_text(encoding="utf-8")) == "#include<openssl/sha.h>":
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
    if source.path in (LINK, DIRECT):
        rules = rules + [Rule("credential in public channel", r"\b(?:CloudAuth|GitHubKeychain|URLCredentialStorage|"
                      r"PRIVATE_REQUEST_HEADER|Authorization|Cookie|Referer)\b")]
    for rule in rules:
        for m in re.finditer(rule.expression, source.code):
            name = source.owner(m.start())
            before = compact(source.code[:m.start()])
            after = compact(source.code[m.start():])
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


def self_test(sources: dict[str, Source]) -> None:
    """Mutations exist in memory only. No files, app processes or requests."""
    harmless = [
        '// URLSession.shared.data(from: unsafe)\nlet s = "AsyncImage(url: ignored)"',
        '/* outer /* URLRequest(url: ignored) */ ignored */ let a = Data([1,2,3])',
        'let raw = #"""URLSession.shared.download(from: ignored)"""#',
        'let pattern = #/URLSession.shared.data(from: ignored)/#',
    ]
    rejected = [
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

