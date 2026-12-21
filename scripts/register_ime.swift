#!/usr/bin/env swift
//
//  register_ime.swift
//  Registers and enables Volley Input Method in macOS Text Input Sources (Carbon TIS API).
//

import Carbon
import Foundation

let args = CommandLine.arguments
let appPath = args.count > 1
    ? args[1]
    : (NSHomeDirectory() as NSString).appendingPathComponent("Library/Input Methods/volley.app")
let bundleURL = URL(fileURLWithPath: appPath)

let targetBundleID = "cn.netkiller.inputmethod.volley"
let targetModeID = "cn.netkiller.inputmethod.volley.shuangpin"

print("Registering Input Method at: \(bundleURL.path)")
let regStatus = TISRegisterInputSource(bundleURL as CFURL)
if regStatus != noErr {
    fputs("Warning: TISRegisterInputSource returned status \(regStatus)\n", stderr)
} else {
    print("TISRegisterInputSource succeeded.")
}

// Query all input sources (including disabled ones) to find Volley
let filter = [kTISPropertyBundleID as String: targetBundleID] as CFDictionary
if let listRef = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] {
    print("Found \(listRef.count) matching input source(s):")
    for src in listRef {
        let idPtr = TISGetInputSourceProperty(src, kTISPropertyInputSourceID)
        let namePtr = TISGetInputSourceProperty(src, kTISPropertyLocalizedName)
        let typePtr = TISGetInputSourceProperty(src, kTISPropertyInputSourceType)
        let id = idPtr.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? "<unknown>"
        let name = namePtr.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? "<unknown>"
        let type = typePtr.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? "<unknown>"
        print("  - id=\(id), name=\(name), type=\(type)")

        let enableStatus = TISEnableInputSource(src)
        if enableStatus == noErr {
            print("    Enabled: \(id)")
        } else {
            fputs("    Warning: TISEnableInputSource(\(id)) returned \(enableStatus)\n", stderr)
        }

        if id == targetModeID {
            let selectStatus = TISSelectInputSource(src)
            if selectStatus == noErr {
                print("    Selected as current input source: \(id)")
            } else {
                fputs("    Warning: TISSelectInputSource(\(id)) returned \(selectStatus)\n", stderr)
            }
        }
    }
} else {
    fputs("Warning: No input sources found for bundle ID \(targetBundleID) yet. You may need to add it in System Settings -> Keyboard -> Input Sources.\n", stderr)
}
