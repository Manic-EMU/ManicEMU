//
//  TVControllerLink.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Network
import CryptoKit
#if os(iOS)
import KeychainAccess
#endif

/// A dedicated, ordered stream. Each state fits in one small write, including both sticks.
final class TVControllerLink {
    static let service = "_manicpad._tcp"
    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    // Wire order for version 2. Keep the most direct matches first for reverse skin mapping.
    static let inputs: [MFiGameController.Input] = [
        .menu, .up, .down, .left, .right, .a, .b, .x, .y, .start, .select,
        .leftShoulder, .rightShoulder, .leftTrigger, .rightTrigger,
        .leftThumbstickButton, .rightThumbstickButton,
        .leftThumbstickUp, .leftThumbstickDown, .leftThumbstickLeft, .leftThumbstickRight,
        .rightThumbstickUp, .rightThumbstickDown, .rightThumbstickLeft, .rightThumbstickRight
    ]
    // Extra keys are only mapped if the running core actually defines them.
    static let extraKeys = [
        "c", "z", "rightDpadUp", "rightDpadDown", "rightDpadLeft", "rightDpadRight",
        "num0", "num1", "num2", "num3", "num4", "num5", "num6", "num7", "num8", "num9",
        "star", "pound", "softkeyLeft", "softkeyRight", "fire"
    ]
    static let neutral = [UInt8](repeating: 0, count: inputs.count + extraKeys.count)
    enum Kind: UInt8 {
        case request = 1, challenge, signature, pairedProof, waiting, accepted, state, heartbeat
    }

    // Approval may complete while a read is pending. Every frame must keep the same size.
    private static let padding = [UInt8](repeating: 0, count: 64)

    static func proofMessage(request: [UInt8], challenge: [UInt8]) -> Data {
        Data("Manic TV Controller v2".utf8) + Data(request) + Data(challenge)
    }

    #if os(iOS)
    // A controller identity belongs to one phone, independently of synced skin preferences.
    private static let identity: Curve25519.Signing.PrivateKey? = {
        let storage = Keychain(service: R.Config.AppIdentifier + ".tv-controller")
            .accessibility(.afterFirstUnlockThisDeviceOnly)
        do {
            if let data = try storage.getData("identity") {
                return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
            }
            let key = Curve25519.Signing.PrivateKey()
            try storage.set(key.rawRepresentation, key: "identity")
            return key
        } catch {
            return nil
        }
    }()

    private static var request: [UInt8]? {
        guard let identity else { return nil }
        let model = TVHostServer.currentDeviceModel.utf8.prefix(32)
        return Array(identity.publicKey.rawRepresentation) + model + [UInt8](repeating: 0, count: 32 - model.count)
    }

    func respond(to challenge: [UInt8], paired: Bool) {
        guard let request = Self.request else { return close() }
        let message = Self.proofMessage(request: request, challenge: challenge)
        if paired {
            guard let proof = TVHostServer.shared.controllerProof(for: message) else { return close() }
            send(.pairedProof, Array(proof))
        } else if let signature = try? Self.identity?.signature(for: message) {
            send(.signature, Array(signature))
        } else {
            close()
        }
    }
    #endif

    var received: ((Kind, [UInt8]) -> Void)?
    var disconnected: (() -> Void)?
    private let connection: NWConnection
    private var closed = false
    private var timer: DispatchSourceTimer?
    private var deadline: TimeInterval = 0
    private var active = false
    private var pendingWrites = 0

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        deadline = ProcessInfo.processInfo.systemUptime + 8
        let timer = DispatchSource.makeTimerSource(queue: .main)
        self.timer = timer
        timer.schedule(deadline: .now() + 0.4, repeating: 0.4)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if ProcessInfo.processInfo.systemUptime >= self.deadline {
                self.close()
            } else if self.active {
                self.send(.heartbeat)
            }
        }
        timer.resume()
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                self.read()
                #if os(iOS)
                guard let request = Self.request else { return self.close() }
                self.send(.request, request)
                #endif
            case .failed, .cancelled:
                self.close()
            default: break
            }
        }
        connection.start(queue: .main)
    }

    func awaitApproval() {
        deadline = ProcessInfo.processInfo.systemUptime + 45
    }

    func activate() {
        active = true
        deadline = ProcessInfo.processInfo.systemUptime + 2
    }

    func send(_ kind: Kind, _ payload: [UInt8] = []) {
        guard !closed else { return }
        // Disconnect a stalled peer instead of replaying a growing queue of old presses.
        guard pendingWrites < 64, payload.count <= Self.padding.count else { return close() }
        var frame = Data([2, kind.rawValue])
        frame.append(contentsOf: payload)
        frame.append(contentsOf: Self.padding.dropFirst(payload.count))
        pendingWrites += 1
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.pendingWrites -= 1
            if error != nil { self.close() }
        })
    }

    private func read() {
        let length = 2 + Self.padding.count
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            guard let data, data.count == length, data.first == 2,
                  let kind = Kind(rawValue: data[data.startIndex + 1]) else { return self.close() }
            if self.active {
                self.deadline = ProcessInfo.processInfo.systemUptime + 2
            }
            if !self.active || kind != .heartbeat {
                let payload = data.dropFirst(2)
                self.received?(kind, Array(kind == .state ? payload.prefix(Self.neutral.count) : payload))
            }
            if complete || error != nil { self.close() }
            if !self.closed { self.read() }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        connection.cancel()
        disconnected?()
    }

    deinit {
        timer?.cancel()
        connection.cancel()
    }
}
