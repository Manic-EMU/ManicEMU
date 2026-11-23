//
//  TVDocumentsManager.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/20.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import GCDWebServer
import GCDWebUploader
import ProHUD

/// Wi-Fi file manager for the tvOS Documents directory. Runs on port 6971.
final class TVDocumentsManager: NSObject {
    static let port: UInt = 6971
    private static let sheetIdentifier = "TVDocuments"
    private static var active: TVDocumentsManager?
    
    private var uploader: GCDWebUploader?
    private var didFinish = false
    
#if DEBUG
    private static let isDEBUG = true
#else
    private static let isDEBUG = false
#endif
    
    static func present() {
        if Self.isDEBUG {
            UIView.makeToast(message: "Already running at \(active?.address ?? "NULL")!")
            return
        }
        active?.forceClose()
        let session = TVDocumentsManager()
        active = session
        session.begin()
    }
    
#if DEBUG
    static func debug() {
        active?.forceClose()
        let session = TVDocumentsManager()
        active = session
        session.begin()
    }
#endif
    
    private func begin() {
        guard Self.prepareDirectory() else {
            failToStart()
            return
        }
#if DEBUG
        let server = GCDWebUploader(uploadDirectory: TVStorage.cachesPath)
#else
        let server = GCDWebUploader(uploadDirectory: R.Path.Document)
#endif
        server.allowHiddenItems = true
        registerHandlers(on: server)
        uploader = server
        guard server.start(withPort: Self.port, bonjourName: nil) else {
            failToStart()
            return
        }
#if !DEBUG
        showSheet()
#endif
    }
    
    /// The built-in POST /move renames collisions to "name (1)". These handlers replace that for this server only.
    private func registerHandlers(on server: GCDWebUploader) {
        let root = server.uploadDirectory
        server.addHandler(forMethod: "GET", path: "/js/tv-documents.js", request: GCDWebServerRequest.self) { _ in
            guard let path = Bundle.main.path(forResource: "tv-documents", ofType: "js"),
                  let response = GCDWebServerFileResponse(file: path) else {
                return GCDWebServerResponse(statusCode: 404)
            }
            response.setValue("no-cache", forAdditionalHeader: "Cache-Control")
            return response
        }
        server.addHandler(forMethod: "GET", path: "/", request: GCDWebServerRequest.self) { _ in
            TVUploaderPage.response(resource: "TVDocuments",
                                    title: "Documents",
                                    prologue: "<p>Upload, download, create folders, and manage every file in Documents.</p>")
        }
        server.addHandler(forMethod: "POST", path: "/copy", request: GCDWebServerURLEncodedFormRequest.self) { request in
            guard let request = request as? GCDWebServerURLEncodedFormRequest else {
                return TVDocumentsTransfer.failure(400, "Missing form.")
            }
            return TVDocumentsTransfer.perform(arguments: Self.formArguments(request), root: root, copying: true)
        }
        server.addHandler(forMethod: "POST", path: "/move", request: GCDWebServerURLEncodedFormRequest.self) { request in
            guard let request = request as? GCDWebServerURLEncodedFormRequest else {
                return TVDocumentsTransfer.failure(400, "Missing form.")
            }
            return TVDocumentsTransfer.perform(arguments: Self.formArguments(request), root: root, copying: false)
        }
    }
    
    private func failToStart() {
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        uploader = nil
        UIView.makeToast(message: R.string.localizable.tvDocumentsStartFailed())
    }
    
    private func forceClose() {
        guard !didFinish else { return }
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        Sheet.find(identifier: Self.sheetIdentifier).forEach { $0.pop() }
        stopServer()
    }
    
    private func showSheet() {
        let navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.tvDocumentsPageTitle(),
                                                                 titleIcon: .symbol(.folder))
        let header = ASListPage.Supplementary.texts([
            .mediumText(R.string.localizable.tvDocumentsPageDetail(address), numberOfLines: 0)
        ], pin: true)
        let page = ASListPage(navigation: navigation,
                              sections: [ASListPage.Section(cells: [], header: header)],
                              pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
        ASSheetView.show(.init(style: .listPage(page)),
                         identifier: Self.sheetIdentifier,
                         action: { action, _ in
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            return .none
        }, dismiss: { [weak self] in
            self?.handleDismiss()
        })
    }
    
    private func handleDismiss() {
        guard !didFinish else { return }
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        let server = uploader
        uploader = nil
        DispatchQueue.global(qos: .userInitiated).async {
            if server?.isRunning == true {
                server?.stop()
            }
        }
    }
    
    private func stopServer() {
        let server = uploader
        uploader = nil
        if server?.isRunning == true {
            server?.stop()
        }
    }
    
    private var address: String {
        let port = uploader?.serverURL?.port ?? Int(Self.port)
        if let ip = BonjourKit.shared.currentIPAddress, !ip.isEmpty {
            return "\(ip):\(port)"
        }
        if let host = uploader?.serverURL?.host, !host.isEmpty {
            return "\(host):\(port)"
        }
        return ":\(port)"
    }
    
    private static func formArguments(_ request: GCDWebServerURLEncodedFormRequest) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in request.arguments {
            result[String(describing: key)] = String(describing: value)
        }
        return result
    }
    
    private static func prepareDirectory() -> Bool {
        let path = R.Path.Document
        if FileManager.default.fileExists(atPath: path) {
            return true
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }
}

enum TVUploaderPage {
    static func response(resource: String, title: String, prologue: String) -> GCDWebServerResponse? {
        guard let path = Bundle.main.path(forResource: resource, ofType: "html"),
              let template = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let html = fill(template, [
            "device": jsEscape(UIDevice.current.name),
            "title": htmlEscape(title),
            "header": htmlEscape(title),
            "prologue": prologue,
            "epilogue": "",
            "footer": htmlEscape(R.Config.AppName + " " + version)
        ])
        guard let response = GCDWebServerDataResponse(html: html) else { return nil }
        response.setValue("no-cache", forAdditionalHeader: "Cache-Control")
        return response
    }
    
    /// Replaces `%key%` once, so a value that contains another placeholder is left alone.
    private static func fill(_ template: String, _ values: [String: String]) -> String {
        var result = ""
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "%",
               let end = template[index...].dropFirst().firstIndex(of: "%"),
               template.distance(from: template.index(after: index), to: end) > 0 {
                let key = String(template[template.index(after: index)..<end])
                if let value = values[key] {
                    result += value
                    index = template.index(after: end)
                    continue
                }
            }
            result.append(template[index])
            index = template.index(after: index)
        }
        return result
    }
    
    private static func htmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
    
    private static func jsEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "</", with: "<\\/")
    }
}

enum TVDocumentsTransfer {
    private struct Node {
        var exists: Bool
        var isDirectory: Bool
    }
    
    static func perform(arguments: [String: String], root: String, copying: Bool) -> GCDWebServerResponse {
        guard let oldRelative = cleaned(arguments["oldPath"]),
              let newRelative = cleaned(arguments["newPath"]),
              let source = resolve(oldRelative, root: root),
              let destination = resolve(newRelative, root: root) else {
            return failure(400, "That location isn’t available.")
        }
        let rootPath = standardized(root)
        if destination == rootPath {
            return failure(400, "That location isn’t available.")
        }
        let sourceNode = node(at: source)
        guard sourceNode.exists else {
            return failure(404, "That item no longer exists.")
        }
        if source == destination {
            return success()
        }
        if sourceNode.isDirectory && contains(source, path: destination) {
            return failure(403, "A folder can’t be moved or copied into itself.")
        }
        let parent = (destination as NSString).deletingLastPathComponent
        let parentNode = node(at: parent)
        guard parentNode.exists, parentNode.isDirectory else {
            return failure(400, "That location isn’t available.")
        }
        
        let destinationNode = node(at: destination)
        let policy = arguments["conflict"].flatMap { ConflictPolicy(rawValue: $0) }
        if !destinationNode.exists {
            return transfer(from: source, to: destination, copying: copying)
        }
        if sourceNode.isDirectory != destinationNode.isDirectory {
            return failure(400, "A file and a folder can't share the same name.")
        }
        guard let policy else {
            return conflict(isDirectory: sourceNode.isDirectory)
        }
        switch policy {
        case .overwrite where !sourceNode.isDirectory:
            return replaceExisting(from: source, to: destination, copying: copying)
        case .keep where !sourceNode.isDirectory:
            return transfer(from: source, to: uniquePath(for: destination), copying: copying)
        case .merge where sourceNode.isDirectory:
            return merge(from: source, to: destination, copying: copying)
        case .replace where sourceNode.isDirectory:
            return replaceExisting(from: source, to: destination, copying: copying)
        default:
            return failure(400, "That choice doesn’t apply to this item.")
        }
    }
    
    static func failure(_ status: Int, _ message: String) -> GCDWebServerResponse {
        json(["error": message], status: status)
    }
    
    private enum ConflictPolicy: String {
        case overwrite, keep, merge, replace
    }
    
    private static func success() -> GCDWebServerResponse {
        json([String: String](), status: 200)
    }
    
    private static func conflict(isDirectory: Bool) -> GCDWebServerResponse {
        json(["exists": NSNumber(value: true), "directory": NSNumber(value: isDirectory)], status: 409)
    }
    
    private static func json(_ object: Any, status: Int) -> GCDWebServerResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        let response = GCDWebServerDataResponse(data: data, contentType: "application/json")
        response.statusCode = status
        return response
    }
    
    private static func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
    
    private static func transfer(from source: String, to destination: String, copying: Bool) -> GCDWebServerResponse {
        do {
            if copying {
                try FileManager.default.copyItem(atPath: source, toPath: destination)
            } else {
                try FileManager.default.moveItem(atPath: source, toPath: destination)
            }
            return success()
        } catch {
            return failure(500, "Couldn’t finish moving or copying the item.")
        }
    }
    
    private static func replaceExisting(from source: String, to destination: String, copying: Bool) -> GCDWebServerResponse {
        do {
            try FileManager.default.removeItem(atPath: destination)
        } catch {
            return failure(500, "Couldn’t finish moving or copying the item.")
        }
        return transfer(from: source, to: destination, copying: copying)
    }
    
    private static func merge(from source: String, to destination: String, copying: Bool) -> GCDWebServerResponse {
        let sourceURL = URL(fileURLWithPath: source)
        let destinationURL = URL(fileURLWithPath: destination)
        do {
            try validateMerge(from: sourceURL, to: destinationURL)
            try applyMerge(from: sourceURL, to: destinationURL, moving: !copying)
            return success()
        } catch TransferFailure.typeMismatch {
            return failure(400, "A file and a folder can't share the same name.")
        } catch {
            return failure(500, "Couldn’t finish moving or copying the item.")
        }
    }
    
    private enum TransferFailure: Error {
        case typeMismatch
    }
    
    /// Same-name files are overwritten and same-name folders keep merging. A file/folder clash fails before anything is written.
    private static func validateMerge(from source: URL, to destination: URL) throws {
        let children = try FileManager.default.contentsOfDirectory(at: source,
                                                                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                    options: [])
        for child in children {
            let target = destination.appendingPathComponent(child.lastPathComponent)
            guard node(at: target.path).exists else { continue }
            let childDirectory = isDirectory(child)
            let targetDirectory = isDirectory(target)
            if childDirectory != targetDirectory {
                throw TransferFailure.typeMismatch
            }
            if childDirectory {
                try validateMerge(from: child, to: target)
            }
        }
    }
    
    private static func applyMerge(from source: URL, to destination: URL, moving: Bool) throws {
        let children = try FileManager.default.contentsOfDirectory(at: source,
                                                                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                    options: [])
        for child in children {
            let target = destination.appendingPathComponent(child.lastPathComponent)
            if !node(at: target.path).exists {
                if moving {
                    try FileManager.default.moveItem(at: child, to: target)
                } else {
                    try FileManager.default.copyItem(at: child, to: target)
                }
                continue
            }
            if isDirectory(child) {
                try applyMerge(from: child, to: target, moving: moving)
                if moving {
                    try FileManager.default.removeItem(at: child)
                }
            } else {
                try FileManager.default.removeItem(at: target)
                if moving {
                    try FileManager.default.moveItem(at: child, to: target)
                } else {
                    try FileManager.default.copyItem(at: child, to: target)
                }
            }
        }
        if moving {
            try FileManager.default.removeItem(at: source)
        }
    }
    
    private static func isDirectory(_ url: URL) -> Bool {
        node(at: url.path).isDirectory
    }
    
    private static func node(at path: String) -> Node {
        guard let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType else {
            return Node(exists: false, isDirectory: false)
        }
        return Node(exists: true, isDirectory: type == .typeDirectory)
    }
    
    private static func contains(_ ancestor: String, path: String) -> Bool {
        let prefix = ancestor.hasSuffix("/") ? ancestor : ancestor + "/"
        return path == ancestor || path.hasPrefix(prefix)
    }
    
    private static func uniquePath(for path: String) -> String {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else { return path }
        let directory = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        let base = (file as NSString).deletingPathExtension
        var retries = 0
        var candidate = path
        repeat {
            retries += 1
            let name = ext.isEmpty ? "\(base) (\(retries))" : "\(base) (\(retries)).\(ext)"
            candidate = (directory as NSString).appendingPathComponent(name)
        } while fileManager.fileExists(atPath: candidate)
        return candidate
    }
    
    private static func resolve(_ relative: String, root: String) -> String? {
        let normalized = normalize(stripSlash(relative))
        let rootPath = standardized(root)
        let relativePart = normalized.hasPrefix("/") ? String(normalized.dropFirst()) : normalized
        if relativePart.isEmpty {
            return rootPath
        }
        let absolute = standardized((root as NSString).appendingPathComponent(relativePart))
        if absolute != rootPath && !absolute.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") {
            return nil
        }
        return absolute
    }
    
    private static func stripSlash(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }
    
    private static func normalize(_ path: String) -> String {
        var components: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            let part = String(component)
            if part == ".." {
                if !components.isEmpty {
                    components.removeLast()
                }
            } else if !part.isEmpty && part != "." {
                components.append(part)
            }
        }
        if path.hasPrefix("/") {
            return "/" + components.joined(separator: "/")
        }
        return components.joined(separator: "/")
    }
    
    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
