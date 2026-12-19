//
//  TVCursorView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/20.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit

/// Pointer drawn over the tvOS game picture.
/// Sliding the Remote app touchpad moves the pointer. A click is the only press.
final class TVCursorView: BaseView {
    
    private static weak var active: TVCursorView?
    private static let installLock = NSLock()
    private static var didInstallSink = false
    private static var installed = false
    
    private let cursorView = ASIconView()
    private let cursorLength: CGFloat = 56
    /// Platform asked for no hand. Touch injection still runs.
    private var allowsCursor = true
    /// Fingertip, in this view. The hand points up-left, so this is the icon's top-left.
    private var cursorPoint = CGPoint.zero
    private var pointReady = false
    private var appliedX = CGFloat.greatestFiniteMagnitude
    private var appliedY = CGFloat.greatestFiniteMagnitude
    /// Axis delta of 1 used to cross the whole picture. 50% of that, so a light swipe stays precise.
    private let travelScale: CGFloat = 0.5
    /// Movement past this before the click commits is a slide, not a press.
    private let clickSlop: CGFloat = 80
    /// A click that is still held and has not slid becomes a press. A faster slide cancels it.
    private let commitDelay: TimeInterval = 0.07
    /// A tap shorter than one frame is invisible to the core. Keep the press down at least this long.
    static let minimumCorePress: TimeInterval = 0.12
    /// Touch-surface click is physically down.
    private var clickHeld = false
    /// Click is down, but not sent yet. A slide in this window cancels it.
    private var pendingPress = false
    /// How far the pointer has traveled since this click began.
    private var travelSincePress: CGFloat = 0
    /// Pad values are outside the idle zone.
    private var padContact = false
    /// Native cores receive local picture coordinates. Libretro handles its own hover events.
    var nativeTouch: ((CGPoint, Bool) -> Void)?
    private var touchDown = false
    /// Gamepad stick or d-pad is driving a DOS/Wii touch. Centering is the lift.
    private var controllerSliding = false
    /// Press was requested. Retried from layout if the picture had no size yet.
    private var wantsTouch = false
    private var touchDownAt: CFTimeInterval = 0
    private var showingTap = false
    private var hideWork: DispatchWorkItem?
    private var commitWork: DispatchWorkItem?
    private var releaseWork: DispatchWorkItem?
    /// Leaving the window. Do not flash the hand on the way out.
    private var retiring = false
    
    /// Hides or shows the hand. A hidden hand still moves the core's pointer.
    func setCursorVisible(_ visible: Bool) {
        allowsCursor = visible
        if !visible {
            cursorView.isHidden = true
        }
    }
    
    /// Core must not stay pressed after the game pauses or the screen goes away.
    static func endActiveTouch() {
        let end: () -> Void = { active?.finishTouch(keepVisible: false) }
        if Thread.isMainThread {
            end()
        } else {
            DispatchQueue.main.async(execute: end)
        }
    }
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = false
        TVCursorView.installSinkIfNeeded()
        
        cursorView.isUserInteractionEnabled = false
        cursorView.isHidden = true
        cursorView.sizeStyle = .fixSize(CGSize(width: cursorLength, height: cursorLength))
        // Shadow the glyph, not the clear 56pt box. ASIconView clips its image view by default.
        if let glyph = cursorView.subviews.first {
            glyph.clipsToBounds = false
            glyph.layer.shadowColor = UIColor.black.cgColor
            glyph.layer.shadowOpacity = 0.45
            glyph.layer.shadowRadius = 3
            glyph.layer.shadowOffset = CGSize(width: 0, height: 1)
        }
        addSubview(cursorView)
        cursorView.snp.makeConstraints { make in
            make.width.height.equalTo(cursorLength)
            make.left.equalToSuperview()
            make.top.equalToSuperview()
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError()
    }
    
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            retiring = true
            finishTouch(keepVisible: false)
        } else {
            retiring = false
        }
    }
    
    override func didMoveToWindow() {
        super.didMoveToWindow()
        TVCursorView.installLock.lock()
        if window != nil {
            TVCursorView.active = self
            TVCursorView.installed = true
        } else if TVCursorView.active === self {
            TVCursorView.active = nil
            TVCursorView.installed = false
        }
        TVCursorView.installLock.unlock()
        // Absolute pad positions must be on before the finger lands, or this stroke still uses the sliding window.
        MFiGameController.updateRemoteAppDpadReporting()
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        if !pointReady {
            pointReady = true
            cursorPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            cursorPoint.x = min(max(cursorPoint.x, 0), bounds.width)
            cursorPoint.y = min(max(cursorPoint.y, 0), bounds.height)
        }
        placeCursor()
        if wantsTouch, !touchDown {
            sendTouch()
        }
    }
    
    private static var isCapturing: Bool {
        installLock.lock()
        let ready = installed
        installLock.unlock()
        return ready && ExternalInputDispatch.sink == .gameplay
    }
    
    private static func installSinkIfNeeded() {
        installLock.lock()
        let already = didInstallSink
        if !already {
            didInstallSink = true
        }
        installLock.unlock()
        guard !already else { return }
        MFiGameController.shouldCaptureRemoteTrackpad = { isCapturing }
        MFiGameController.remoteTrackpadHandler = { sample in
            ExternalInputDispatch.performOnMain {
                active?.apply(sample)
            }
        }
    }
    
    private func apply(_ sample: MFiGameController.RemoteTrackpadSample) {
        guard !retiring, window != nil, ExternalInputDispatch.sink == .gameplay else {
            finishTouch(keepVisible: false)
            return
        }
        switch sample {
        case .move(let dx, let dy):
            padContact = true
            placeIfNeeded()
            let travel = nudge(dx: dx, dy: dy)
            if !allowsCursor {
                // The game draws its own cursor from a pressed pointer (DOS touchpad, Wii IR).
                sendTouch()
            } else {
                if pendingPress {
                    travelSincePress += travel
                    if travelSincePress > clickSlop {
                        pendingPress = false
                        commitWork?.cancel()
                        commitWork = nil
                    }
                }
                // A slide is a hover. Only a click that already landed keeps the finger down.
                if clickHeld, touchDown {
                    sendTouch()
                } else if !touchDown {
                    sendHover()
                }
            }
            presentCursor()
            scheduleHide()
        case .lift:
            padContact = false
            guard !clickHeld else { return }
            if !allowsCursor {
                // The slide's finger is up. Release immediately so a flick is not held into a click.
                releaseTouchNow()
                return
            }
            presentCursor()
            scheduleHide()
        case .press(let down):
            if down {
                beginClick()
            } else {
                endClick()
            }
        }
    }
    
    private func beginClick() {
        clickHeld = true
        travelSincePress = 0
        releaseWork?.cancel()
        releaseWork = nil
        placeIfNeeded()
        if !allowsCursor {
            pendingPress = false
            sendTouch()
        } else {
            // Wait briefly so a slide that also reports a click does not press the control under the pointer.
            pendingPress = true
            commitWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.pendingPress, self.clickHeld, self.travelSincePress <= self.clickSlop else { return }
                self.commitPress()
            }
            commitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + commitDelay, execute: work)
        }
        presentCursor()
        scheduleHide()
    }
    
    private func endClick() {
        clickHeld = false
        if !allowsCursor {
            // The stick is still down. Centering releases; a face-only tap keeps the minimum press.
            if controllerSliding || padContact {
                return
            }
            finishPress()
            return
        }
        if pendingPress {
            pendingPress = false
            commitWork?.cancel()
            commitWork = nil
            // Released before it could be a slide: this is the tap, even if it was very short.
            if travelSincePress <= clickSlop {
                commitPress()
            }
        }
        finishPress()
    }
    
    private func commitPress() {
        pendingPress = false
        commitWork = nil
        placeIfNeeded()
        sendTouch()
        presentCursor()
        scheduleHide()
    }
    
    private func placeIfNeeded() {
        guard !pointReady else { return }
        guard bounds.width > 1, bounds.height > 1 else { return }
        pointReady = true
        cursorPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        placeCursor()
    }
    
    /// Axis delta of 1 is about one full edge. Y from the pad is up. Returns how far the pointer moved.
    @discardableResult
    private func nudge(dx: Float, dy: Float) -> CGFloat {
        guard bounds.width > 1, bounds.height > 1 else { return 0 }
        let dxPt = CGFloat(dx) * bounds.width * travelScale
        let dyPt = CGFloat(dy) * bounds.height * travelScale
        cursorPoint.x = min(max(cursorPoint.x + dxPt, 0), bounds.width)
        cursorPoint.y = min(max(cursorPoint.y - dyPt, 0), bounds.height)
        placeCursor()
        return hypot(dxPt, dyPt)
    }
    
    private func placeCursor() {
        guard abs(appliedX - cursorPoint.x) > 0.5 || abs(appliedY - cursorPoint.y) > 0.5 else { return }
        appliedX = cursorPoint.x
        appliedY = cursorPoint.y
        cursorView.snp.updateConstraints { make in
            make.left.equalToSuperview().offset(cursorPoint.x)
            make.top.equalToSuperview().offset(cursorPoint.y)
        }
    }
    
    private func sendTouch() {
        wantsTouch = true
        guard bounds.width > 1, bounds.height > 1 else { return }
        let began = !touchDown
        dispatchTouch(pressed: true)
        touchDown = true
        if began {
            touchDownAt = CACurrentMediaTime()
        }
    }
    
    private func dispatchTouch(pressed: Bool) {
        if let nativeTouch {
            nativeTouch(cursorPoint, pressed)
        } else if pressed {
            LibretroCore.sharedInstance().sendTouchEventX(cursorPoint.x, y: cursorPoint.y)
        } else {
            LibretroCore.sharedInstance().releaseTouchEvent()
        }
    }

    private func sendHover() {
        guard nativeTouch == nil, bounds.width > 1, bounds.height > 1 else { return }
        LibretroCore.sharedInstance().sendHoverEventX(cursorPoint.x, y: cursorPoint.y)
    }
    
    private func releaseTouchNow() {
        releaseWork?.cancel()
        releaseWork = nil
        wantsTouch = false
        let wasDown = touchDown
        touchDown = false
        if wasDown {
            dispatchTouch(pressed: false)
        }
        presentCursor()
        scheduleHide()
    }
    
    /// Click ended. A press that is still held stays down. A short tap is held long enough for one poll.
    private func finishPress() {
        guard !clickHeld else { return }
        releaseWork?.cancel()
        releaseWork = nil
        guard touchDown else {
            presentCursor()
            scheduleHide()
            return
        }
        let elapsed = CACurrentMediaTime() - touchDownAt
        let wait = max(0, TVCursorView.minimumCorePress - elapsed)
        guard wait == 0 else {
            let work = DispatchWorkItem { [weak self] in
                self?.finishPress()
            }
            releaseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            return
        }
        wantsTouch = false
        touchDown = false
        dispatchTouch(pressed: false)
        presentCursor()
        scheduleHide()
    }
    
    private func finishTouch(keepVisible: Bool = true) {
        let wasDown = touchDown
        let wasHidden = cursorView.isHidden
        commitWork?.cancel()
        commitWork = nil
        releaseWork?.cancel()
        releaseWork = nil
        pendingPress = false
        clickHeld = false
        padContact = false
        controllerSliding = false
        wantsTouch = false
        touchDown = false
        if wasDown {
            dispatchTouch(pressed: false)
        }
        // After a touch, the point hand stays until the idle timer. A platform with no hand stays blank.
        guard keepVisible, allowsCursor, !retiring, wasDown || !wasHidden else {
            cursorView.isHidden = true
            return
        }
        presentCursor()
        scheduleHide()
    }
    
    private func presentCursor() {
        guard allowsCursor else {
            cursorView.isHidden = true
            return
        }
        // Tap hand only while the core's finger is down. A slide is the pointing hand.
        let tap = touchDown
        if cursorView.isHidden || showingTap != tap {
            showingTap = tap
            cursorView.icon = .symbol(tap ? .handTapFill : .handPointUpLeftFill, colors: [R.Color.LabelPrimary.forceStyle(.dark)])
        }
        cursorView.isHidden = false
    }
    
    /// Gamepad stick or d-pad step. Same scale as a Remote sample: 1 is half the picture, positive Y is up.
    func moveController(dx: Float, dy: Float) {
        guard !retiring, window != nil, dx != 0 || dy != 0 else { return }
        placeIfNeeded()
        nudge(dx: dx, dy: dy)
        if !allowsCursor {
            controllerSliding = true
            releaseWork?.cancel()
            releaseWork = nil
            sendTouch()
        } else if touchDown {
            // Face button already lifted, but the minimum press is still down. Follow the pointer.
            sendTouch()
        } else {
            sendHover()
        }
        presentCursor()
        scheduleHide()
    }
    
    /// Stick and d-pad are centered. Same as the Remote pad lifting: release unless a face button or the Remote finger is still down.
    func controllerAxesIdle() {
        guard controllerSliding, !clickHeld else { return }
        controllerSliding = false
        guard !allowsCursor, !padContact else { return }
        releaseTouchNow()
    }
    
    /// Face button. Commits immediately so stick travel cannot cancel it the way a Remote slide can.
    /// Returns false when the picture is not on screen yet, so the caller can retry.
    @discardableResult
    func setControllerPressed(_ down: Bool) -> Bool {
        guard !retiring, window != nil else {
            if !down { finishTouch(keepVisible: false) }
            return !down
        }
        if down {
            beginClick()
            if pendingPress {
                commitWork?.cancel()
                commitWork = nil
                commitPress()
            }
        } else {
            endClick()
        }
        return true
    }
    
    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.padContact, !self.clickHeld, !self.touchDown, !self.pendingPress else { return }
            self.cursorView.isHidden = true
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
}
