//
//  TVControllerServer.swift
//  ManicEmuTV
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import Network
import CryptoKit
import Device
import ProHUD
import KeychainAccess

/// Available in every library mode, including the launch screen.
final class TVControllerServer {
    static let shared = TVControllerServer()
    private var listener: NWListener?
    private var link: TVControllerLink?
    private static let approvalSheet = "TVControllerApproval"
    private static let trustStore = Keychain(service: R.Config.AppIdentifier + ".tv-controller")
        .accessibility(.afterFirstUnlockThisDeviceOnly)
    private var awaitingApproval = false
    private(set) var port: UInt16 = 0 {
        didSet { TVTransferClient.shared.announceControllerPort() }
    }

    private var deviceName: String {
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name != "Apple TV" { return name }
        switch Device.version(detectSimulator: true) {
        case .appleTV4K3: return "Apple TV 4K 3rd"
        case .appleTV4K2: return "Apple TV 4K 2nd"
        case .appleTV4K4: return "Apple TV 4K 4th"
        case .appleTV4K: return "Apple TV 4K"
        case .appleTVHD: return "Apple TV HD"
        default: return "Apple TV"
        }
    }

    private var pad: MFiGameController?
    private static let physicalInputs = TVControllerLink.inputs.map { AnyInput($0) } + TVControllerLink.extraKeys.map {
        AnyInput(stringValue: $0, intValue: nil, type: .controller(.mfi))
    }
    private var lastState = TVControllerLink.neutral
    private var nextRequest: TimeInterval = 0
    private var retry: DispatchWorkItem?

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: TVControllerLink.parameters)
            self.listener = listener
            listener.service = .init(name: deviceName, type: TVControllerLink.service)
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                guard let self, let listener, self.listener === listener, self.link == nil,
                      ProcessInfo.processInfo.systemUptime >= self.nextRequest else {
                    connection.cancel()
                    return
                }
                self.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                if case .ready = state {
                    self.port = listener.port?.rawValue ?? 0
                } else if case .failed = state {
                    self.stop()
                    self.retryLater()
                }
            }
            listener.start(queue: .main)
        } catch {
            retryLater()
        }
    }

    private func retryLater() {
        let item = DispatchWorkItem { [weak self] in self?.start() }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    func stop() {
        retry?.cancel()
        listener?.cancel()
        listener = nil
        port = 0
        link?.close()
    }

    private func accept(_ connection: NWConnection) {
        let link = TVControllerLink(connection)
        self.link = link
        link.disconnected = { [weak self] in
            guard let self else { return }
            self.link = nil
            if self.awaitingApproval {
                self.awaitingApproval = false
                Sheet.find(identifier: Self.approvalSheet).forEach { $0.pop() }
            }
            if let pad = self.pad {
                self.apply(TVControllerLink.neutral, to: pad)
                self.pad = nil
                // Drain releases on the HID queue before removing the player and its receivers.
                ExternalInputDispatch.async {
                    DispatchQueue.main.async {
                        ExternalGameControllerManager.shared.disconnectRemoteGamepad(pad)
                    }
                }
            }
        }
        var request: [UInt8]?
        var challenge = [UInt8]()
        link.received = { [weak self, weak link] kind, payload in
            guard let self, let link, self.link === link else { return }
            guard !self.awaitingApproval else { return link.close() }
            if let pad = self.pad {
                guard kind == .state else { return link.close() }
                self.apply(payload, to: pad)
            } else if let request {
                let message = TVControllerLink.proofMessage(request: request, challenge: challenge)
                let key = Data(request.prefix(32))
                guard let model = String(bytes: request.dropFirst(32).prefix(while: { $0 != 0 }), encoding: .utf8),
                      !model.isEmpty, model.utf8.allSatisfy({ (32...126).contains($0) }) else { return link.close() }
                switch kind {
                case .pairedProof:
                    guard TVTransferClient.shared.acceptsControllerProof(payload, for: message) else { return link.close() }
                    self.activate(link, model: model)
                case .signature:
                    guard let identity = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
                          identity.isValidSignature(Data(payload), for: message) else { return link.close() }
                    self.authorize(link, model: model, key: key)
                default: link.close()
                }
            } else {
                guard kind == .request else { return link.close() }
                request = payload
                challenge = (0..<64).map { _ in UInt8.random(in: .min ... .max) }
                link.send(.challenge, challenge)
            }
        }
        link.start()
    }

    private func authorize(_ link: TVControllerLink, model: String, key: Data) {
        let identifier = key.base64EncodedString()
        if (try? Self.trustStore.get(identifier)) == "allowed" {
            return activate(link, model: model)
        }
        awaitingApproval = true
        link.awaitApproval()
        link.send(.waiting)
        UIView.makeAlert(identifier: Self.approvalSheet,
                         title: R.string.localizable.tvControllerTitle(),
                         detail: R.string.localizable.tvControllerRequest(model),
                         cancelTitle: R.string.localizable.tvControllerDeny(),
                         confirmTitle: R.string.localizable.tvControllerAllow(),
                         hideAction: { [weak self, weak link] result in
            guard let self, let link, self.link === link, self.awaitingApproval else { return }
            self.awaitingApproval = false
            guard result == .confirm else {
                self.nextRequest = ProcessInfo.processInfo.systemUptime + 2
                return link.close()
            }
            do {
                try Self.trustStore.set("allowed", key: identifier)
            } catch {
                Log.error("[TVController] Unable to remember the approved controller.")
            }
            self.activate(link, model: model)
        })
    }

    private func activate(_ link: TVControllerLink, model: String) {
        let name = "\(R.string.localizable.tvControllerTitle()) (\(model))"
        pad = ExternalGameControllerManager.shared.connectRemoteGamepad(name: name)
        link.send(.accepted)
        link.activate()
    }

    /// Preserve custom MFi mappings and add the keys that only exist on some console skins.
    func mapping(for controller: GameController, gameType: GameType,
                 custom: GameControllerInputMapping?) -> GameControllerInputMapping? {
        guard let remote = controller as? MFiGameController, remote.controller.isSnapshot,
              let core = Delta.core(for: gameType),
              var mapping = custom ?? (remote.defaultInputMapping as? GameControllerInputMapping) else { return custom }
        for name in TVControllerLink.extraKeys where mapping.inputMappings[name] == nil {
            if let input = core.gameInputType.init(stringValue: name), input.intValue != nil {
                mapping.inputMappings[name] = AnyInput(input)
            }
        }
        return mapping
    }

    private func apply(_ state: [UInt8], to pad: MFiGameController) {
        guard state != lastState else { return }
        let previous = lastState
        lastState = state
        ExternalInputDispatch.async {
            for (index, input) in Self.physicalInputs.enumerated() where previous[index] != state[index] {
                let value = Double(state[index]) / 255
                if value == 0 || (input.isContinuous && value <= Double(pad.deadZone)) {
                    pad.deactivate(input)
                } else {
                    pad.activate(input, value: input.isContinuous ? value : 1)
                }
            }
        }
    }
}
