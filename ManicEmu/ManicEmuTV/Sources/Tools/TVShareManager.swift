//
//  TVShareManager.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/20.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import GCDWebServer
import GCDWebUploader
import ProHUD

/// Download-only page for files shared from tvOS. Runs on port 6972.
final class TVShareManager: NSObject {
    static let port: UInt = 6972
    private static let sheetIdentifier = "TVShare"
    private static var active: TVShareManager?
    
    private let fileURLs: [URL]
    private var directory: String?
    private var uploader: GCDWebUploader?
    private var didFinish = false
    
    static func present(fileUrls: [URL]) {
        let urls = fileUrls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            UIView.makeToast(message: R.string.localizable.tvShareEmpty())
            return
        }
        active?.forceClose()
        let session = TVShareManager(fileURLs: urls)
        active = session
        session.begin()
    }
    
    private init(fileURLs: [URL]) {
        self.fileURLs = fileURLs
    }
    
    private func begin() {
        UIView.makeLoading()
        let urls = fileURLs
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let directory = Self.stage(urls)
            DispatchQueue.main.async {
                guard let self else {
                    if let directory {
                        try? FileManager.default.removeItem(atPath: directory)
                    }
                    UIView.hideLoading()
                    return
                }
                // A newer share owns the spinner.
                guard !self.didFinish else {
                    if let directory {
                        try? FileManager.default.removeItem(atPath: directory)
                    }
                    return
                }
                UIView.hideLoading()
                guard let directory else {
                    self.failToStart()
                    return
                }
                self.directory = directory
                self.startServer(in: directory)
            }
        }
    }
    
    private func startServer(in directory: String) {
        let server = TVDownloadOnlyUploader(uploadDirectory: directory)
        server.allowHiddenItems = true
        server.addHandler(forMethod: "GET", path: "/", request: GCDWebServerRequest.self) { _ in
            TVUploaderPage.response(resource: "TVShare",
                                    title: "Download",
                                    prologue: "<p>Download the shared files. Uploading is turned off.</p>")
        }
        uploader = server
        guard server.start(withPort: Self.port, bonjourName: nil) else {
            failToStart()
            return
        }
        showSheet()
    }
    
    private func failToStart() {
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        uploader = nil
        removeDirectory()
        UIView.makeToast(message: R.string.localizable.tvShareStartFailed())
    }
    
    private func forceClose() {
        guard !didFinish else { return }
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        Sheet.find(identifier: Self.sheetIdentifier).forEach { $0.pop() }
        stopServer()
        removeDirectory()
    }
    
    private func showSheet() {
        let navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.tvShareTitle(),
                                                                 titleIcon: .symbol(.squareAndArrowUp))
        let header = ASListPage.Supplementary.texts([
            .mediumText(R.string.localizable.tvShareDetail(address), numberOfLines: 0)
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
        let directory = directory
        self.directory = nil
        DispatchQueue.global(qos: .userInitiated).async {
            if server?.isRunning == true {
                server?.stop()
            }
            if let directory {
                try? FileManager.default.removeItem(atPath: directory)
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
    
    private func removeDirectory() {
        guard let directory else { return }
        self.directory = nil
        try? FileManager.default.removeItem(atPath: directory)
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
    
    /// Hard-link when the file is on the same volume so a large ROM is not copied twice.
    private static func stage(_ urls: [URL]) -> String? {
        let directory = R.Path.Temp.appendingPathComponent("TVShare-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        var used = Set<String>()
        var staged = 0
        for url in urls {
            let rawName = url.lastPathComponent
            let name = uniqueName(rawName.isEmpty ? "file" : rawName, used: &used)
            let destination = URL(fileURLWithPath: directory).appendingPathComponent(name)
            do {
                try FileManager.default.linkItem(at: url, to: destination)
                staged += 1
            } catch {
                do {
                    try FileManager.default.copyItem(at: url, to: destination)
                    staged += 1
                } catch {
                    continue
                }
            }
        }
        guard staged > 0 else {
            try? FileManager.default.removeItem(atPath: directory)
            return nil
        }
        return directory
    }
    
    private static func uniqueName(_ name: String, used: inout Set<String>) -> String {
        if used.insert(name).inserted {
            return name
        }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var index = 1
        while true {
            let candidate = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            if used.insert(candidate).inserted {
                return candidate
            }
            index += 1
        }
    }
}

/// Refuses every change. The page only lists and downloads the staged files.
final class TVDownloadOnlyUploader: GCDWebUploader {
    override func shouldUploadFile(atPath path: String, withTemporaryFile tempPath: String) -> Bool { false }
    override func shouldMoveItem(fromPath: String, toPath: String) -> Bool { false }
    override func shouldDeleteItem(atPath path: String) -> Bool { false }
    override func shouldCreateDirectory(atPath path: String) -> Bool { false }
}
