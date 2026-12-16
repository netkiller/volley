//
//  MorseAudioSidetone.swift
//  volley
//
//  Low-latency, click-free CW sine-wave sidetone generator (300–2000 Hz)
//  powered by AVAudioEngine + AVAudioSourceNode with smooth 5ms envelope ramping.
//

import AVFoundation
import Foundation
import os

final class MorseAudioSidetone {
    static let shared = MorseAudioSidetone()

    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "MorseAudio")

    private final class OscillatorState {
        let lock = OSAllocatedUnfairLock()
        var targetGate: Float = 0.0
        var currentGain: Float = 0.0
        var frequencyHz: Double = 700.0
        var phase: Double = 0.0
        let amplitude: Float = 0.22
    }

    private let oscState = OscillatorState()
    private let controlQueue = DispatchQueue(label: "cn.netkiller.volley.morse-audio", qos: .userInteractive)
    private var engine: AVAudioEngine? = nil
    private var sourceNode: AVAudioSourceNode? = nil
    private var idleStopWorkItem: DispatchWorkItem? = nil
    private var previewStopWorkItem: DispatchWorkItem? = nil

    private init() {}

    func setKeyDown(_ isDown: Bool, frequencyHz: Int) {
        let clampedHz = Double(min(2000, max(300, frequencyHz)))
        oscState.lock.withLock {
            oscState.frequencyHz = clampedHz
            oscState.targetGate = isDown ? 1.0 : 0.0
        }

        controlQueue.async { [weak self] in
            guard let self else { return }
            self.previewStopWorkItem?.cancel()
            self.previewStopWorkItem = nil

            if isDown {
                self.idleStopWorkItem?.cancel()
                self.idleStopWorkItem = nil
                self.ensureEngineRunningLocked()
            } else {
                self.scheduleIdleStopLocked()
            }
        }
    }

    /// Plays a brief preview beep when adjusting the sidetone frequency slider in Preferences.
    func playPreviewTone(frequencyHz: Int, durationMs: Int = 140) {
        let clampedHz = Double(min(2000, max(300, frequencyHz)))
        oscState.lock.withLock {
            oscState.frequencyHz = clampedHz
            oscState.targetGate = 1.0
        }

        controlQueue.async { [weak self] in
            guard let self else { return }
            self.idleStopWorkItem?.cancel()
            self.idleStopWorkItem = nil
            self.previewStopWorkItem?.cancel()
            self.ensureEngineRunningLocked()

            let stopWork = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.oscState.lock.withLock {
                    self.oscState.targetGate = 0.0
                }
                self.scheduleIdleStopLocked()
            }
            self.previewStopWorkItem = stopWork
            self.controlQueue.asyncAfter(deadline: .now() + .milliseconds(durationMs), execute: stopWork)
        }
    }

    func stop() {
        oscState.lock.withLock {
            oscState.targetGate = 0.0
            oscState.currentGain = 0.0
        }
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.idleStopWorkItem?.cancel()
            self.idleStopWorkItem = nil
            self.previewStopWorkItem?.cancel()
            self.previewStopWorkItem = nil
            self.teardownEngineLocked()
        }
    }

    // MARK: - Private Audio Engine Management (controlQueue only)

    private func ensureEngineRunningLocked() {
        if let engine, engine.isRunning {
            return
        }

        if engine == nil {
            let newEngine = AVAudioEngine()
            let outputFormat = newEngine.outputNode.outputFormat(forBus: 0)
            let sampleRate = outputFormat.sampleRate > 0 ? outputFormat.sampleRate : 44_100.0
            let channelCount = max(1, Int(outputFormat.channelCount))
            guard let renderFormat = AVAudioFormat(
                standardFormatWithSampleRate: sampleRate,
                channels: AVAudioChannelCount(channelCount)
            ) else {
                return
            }

            let state = oscState
            // 5ms click-free attack/release ramp
            let rampStep = Float(1.0 / max(1.0, sampleRate * 0.005))
            let twoPiOverSR = (2.0 * Double.pi) / sampleRate

            let node = AVAudioSourceNode(format: renderFormat) { _, _, frameCount, audioBufferList -> OSStatus in
                let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                let (targetGate, freqHz, amp, startGain, startPhase) = state.lock.withLock {
                    (state.targetGate, state.frequencyHz, state.amplitude, state.currentGain, state.phase)
                }

                var gain = startGain
                var phase = startPhase
                let phaseInc = freqHz * twoPiOverSR
                let frames = Int(frameCount)

                // Fast silent path
                if targetGate == 0.0 && gain <= 0.00001 {
                    for buffer in abl {
                        if let mData = buffer.mData {
                            memset(mData, 0, Int(buffer.mDataByteSize))
                        }
                    }
                    state.lock.withLock {
                        state.currentGain = 0.0
                    }
                    return noErr
                }

                for frame in 0..<frames {
                    if gain < targetGate {
                        gain = min(targetGate, gain + rampStep)
                    } else if gain > targetGate {
                        gain = max(targetGate, gain - rampStep)
                    }
                    let sample = sin(phase) * Double(gain * amp)
                    phase += phaseInc
                    if phase >= 2.0 * Double.pi {
                        phase -= 2.0 * Double.pi
                    }

                    let sampleF = Float(sample)
                    for buffer in abl {
                        if let ptr = buffer.mData?.assumingMemoryBound(to: Float.self) {
                            ptr[frame] = sampleF
                        }
                    }
                }

                state.lock.withLock {
                    state.currentGain = gain
                    state.phase = phase
                }
                return noErr
            }

            newEngine.attach(node)
            newEngine.connect(node, to: newEngine.mainMixerNode, format: renderFormat)
            newEngine.prepare()
            self.engine = newEngine
            self.sourceNode = node
        }

        do {
            try engine?.start()
        } catch {
            Self.logger.error("Failed to start Morse sidetone AVAudioEngine: \(error.localizedDescription, privacy: .public)")
            teardownEngineLocked()
        }
    }

    private func scheduleIdleStopLocked() {
        idleStopWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let isStillIdle = self.oscState.lock.withLock { self.oscState.targetGate == 0.0 }
            if isStillIdle {
                self.teardownEngineLocked()
            }
        }
        idleStopWorkItem = work
        controlQueue.asyncAfter(deadline: .now() + .seconds(12), execute: work)
    }

    private func teardownEngineLocked() {
        engine?.stop()
        if let node = sourceNode {
            engine?.detach(node)
        }
        sourceNode = nil
        engine = nil
    }
}
