import SwiftUI
import UIKit
import AVFoundation

// A single recognizer owns the entire press, even when the finger slides off the button.
private struct EntryTouch: UIViewRepresentable {
    let tap: () -> Void
    let handle: (UIGestureRecognizer.State, CGFloat) -> Void
    final class Coordinator: NSObject {
        var owner: EntryTouch
        var start: CGFloat = 0
        init(_ owner: EntryTouch) { self.owner = owner }
        @objc func tapped() { owner.tap() }
        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            let y = gesture.location(in: nil).y
            if gesture.state == .began { start = y }
            owner.handle(gesture.state, start - y)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        let hold = UILongPressGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.32
        let tap = UITapGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.tapped))
        tap.require(toFail:hold)
        v.addGestureRecognizer(hold)
        v.addGestureRecognizer(tap)
        return v
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.owner = self }
}

struct PressToSpeak: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.scenePhase) private var scene
    @StateObject private var voice = VoiceCapture()
    @State private var holding = false
    @State private var cancelZone = false
    @State private var waiting = false
    @State private var origin: ViewScope?
    @State private var tick = 0
    let tint: Color
    let ink: Color
    let tap: () -> Void

    private func reset() {
        voice.cancel()
        holding = false
        cancelZone = false
        waiting = false
        origin = nil
    }
    private func send() {
        let words = voice.partial
        guard origin == model.scope, scene == .active, !AppLockManager.shared.isLocked else { reset(); return }
        reset()
        if !words.isEmpty { EntryRouter.shared.open("voice", text:words) }
    }
    private func handle(_ state: UIGestureRecognizer.State, _ distance: CGFloat) {
        switch state {
        case .began:
            guard !waiting else { return }
            origin = model.scope
            holding = true
            tick += 1
            voice.begin(hold:true)
        case .changed:
            if holding { cancelZone = distance > 54 }
        case .ended:
            guard holding else { return }
            if distance > 54 { reset(); return }
            holding = false
            if voice.phase == .requesting {
                reset()
                model.problem = "请先允许语音和麦克风权限，再长按说话。"
            } else if !voice.active { send() }
            else { waiting = true; voice.finish() }
        case .failed, .cancelled: reset()
        default: break
        }
    }

    private var prompt: String {
        if cancelZone { return "松开取消" }
        if voice.phase == .requesting { return "正在准备麦克风…" }
        if waiting { return "识别中…" }
        return "松开识别 · 上滑取消"
    }

    private var touchSurface: some View {
        EntryTouch(tap:{ if !waiting { tap() } },handle:{ state, height in
            self.handle(state,height)
        })
    }
    private var symbol: some View {
        let name: String = (holding || waiting) ? "waveform" : "plus"
        let fill: Color = cancelZone ? Color.red : tint
        return Image(systemName:name)
            .font(.title2.weight(.semibold))
            .foregroundStyle(ink)
            .frame(width:56,height:56)
            .background(fill,in:Circle())
            .overlay { touchSurface }
    }
    private var control: some View {
        symbol
            .overlay(alignment:.bottomTrailing) {
                if holding || waiting {
                    Text(prompt).font(.subheadline.weight(.medium)).fixedSize()
                        .padding(.horizontal,16).padding(.vertical,12)
                        .background(.regularMaterial,in:Capsule()).offset(y:-68).allowsHitTesting(false)
                }
            }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("记一笔").accessibilityAddTraits(.isButton)
            .accessibilityHint("长按说话，松开识别，上滑取消")
            .accessibilityAction { tap() }
            .accessibilityAction(named:Text("记收入")) { EntryRouter.shared.open("income") }
            .accessibilityAction(named:Text("问账本")) { EntryRouter.shared.open("ask") }
    }
    private var observed: some View {
        control
            .sensoryFeedback(.impact(weight:.medium),trigger:tick)
            .sensoryFeedback(.selection,trigger:cancelZone)
            .onChange(of:voice.completion) { if waiting { send() } }
            .onChange(of:voice.error) {
                if !voice.error.isEmpty && origin != nil {
                    let reason = voice.error
                    let cancelled = cancelZone
                    reset()
                    if !cancelled { model.problem = reason + " 可点＋后使用右上角语音。" }
                }
            }
    }
    var body: some View {
        observed
            .onChange(of:scene) { if scene == .background || (scene != .active && voice.phase == .listening) { reset() } }
            .onChange(of:model.scope) { reset() }
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in reset() }
            .onDisappear { reset() }
    }
}
