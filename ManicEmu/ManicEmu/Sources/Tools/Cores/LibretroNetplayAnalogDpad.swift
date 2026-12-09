//
//  LibretroNetplayAnalogDpad.swift
//  ManicEmu
//
//  RetroArch netplay only serializes JOYPAD bits. Analog axes from moveStick
//  are dropped. This helper mirrors each port's analog stick onto that port's
//  D-pad while netplay is active, OR'd with the physical D-pad so they do not
//  cancel each other.
//

import CoreGraphics
import Foundation

final class LibretroNetplayAnalogDpad {
    var threshold: CGFloat = 0.35

    /// Controller player indexes assigned by the app are 0...3.
    private static let portCount = 4

    private struct DpadBits {
        var up = false
        var down = false
        var left = false
        var right = false
    }

    private struct PortState {
        var stick = CGPoint.zero
        var dpadFromButtons = DpadBits()
        var dpadFromStick = DpadBits()
        var dpadSent = DpadBits()
    }

    private var ports = [PortState](repeating: PortState(), count: LibretroNetplayAnalogDpad.portCount)
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: Notification.Name(rawValue: "LibretroNetplayEventNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshAllStickDpads()
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Always sends analog via `moveStick`. During netplay, also maps that port's stick onto its D-pad.
    func moveStick(isLeft: Bool, x: CGFloat, y: CGFloat, playerIndex: Int, forceSyncDpad: Bool = false) {
        guard let port = portIndex(playerIndex) else { return }
        ports[port].stick = CGPoint(x: x, y: y)
        LibretroCore.sharedInstance().moveStick(isLeft, x: x, y: y, playerIndex: UInt32(port))
        refreshStickDpad(port: port, forceSyncDpad: forceSyncDpad)
    }

    /// Returns `true` when `button` is a D-pad direction (already applied to this port).
    @discardableResult
    func handleDpad(_ button: LibretroButton, pressed: Bool, playerIndex: Int) -> Bool {
        switch button {
        case .up, .down, .left, .right:
            break
        default:
            return false
        }
        guard let port = portIndex(playerIndex) else { return false }
        switch button {
        case .up: ports[port].dpadFromButtons.up = pressed
        case .down: ports[port].dpadFromButtons.down = pressed
        case .left: ports[port].dpadFromButtons.left = pressed
        case .right: ports[port].dpadFromButtons.right = pressed
        default: return false
        }
        syncDpad(port: port)
        return true
    }

    private func portIndex(_ playerIndex: Int) -> Int? {
        guard playerIndex >= 0, playerIndex < Self.portCount else { return nil }
        return playerIndex
    }

    private func refreshAllStickDpads() {
        for port in ports.indices {
            refreshStickDpad(port: port)
        }
    }

    private func refreshStickDpad(port: Int, forceSyncDpad: Bool = false) {
        if LibretroNetplaySession.shared.isNetplay || forceSyncDpad {
            let stick = ports[port].stick
            ports[port].dpadFromStick.up = stick.y > threshold
            ports[port].dpadFromStick.down = stick.y < -threshold
            ports[port].dpadFromStick.left = stick.x < -threshold
            ports[port].dpadFromStick.right = stick.x > threshold
        } else {
            ports[port].dpadFromStick = DpadBits()
        }
        syncDpad(port: port)
    }

    private func syncDpad(port: Int) {
        var sent = ports[port].dpadSent
        let buttons = ports[port].dpadFromButtons
        let stick = ports[port].dpadFromStick
        let player = UInt32(port)
        syncBit(buttons.up || stick.up, &sent.up, .up, player)
        syncBit(buttons.down || stick.down, &sent.down, .down, player)
        syncBit(buttons.left || stick.left, &sent.left, .left, player)
        syncBit(buttons.right || stick.right, &sent.right, .right, player)
        ports[port].dpadSent = sent
    }

    private func syncBit(_ on: Bool, _ was: inout Bool, _ button: LibretroButton, _ player: UInt32) {
        guard on != was else { return }
        was = on
        if on {
            LibretroCore.sharedInstance().press(button, playerIndex: player)
        } else {
            LibretroCore.sharedInstance().release(button, playerIndex: player)
        }
    }
}
