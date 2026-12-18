// Moonlight's input, as Sill input events (docs/SILL-CLIENT-SPEC.md §6). SillInputHook.m sends every
// LiSend* pointer, button, wheel, key and text call here while a Sill Mac is streamed. Moonlight's keys
// are Windows virtual-key codes with Moonlight modifier bits; Sill wants USB HID usages with
// UIKeyModifierFlags bits. Ctrl is Control, Win is Command, Alt is Option.

import Foundation
import UIKit
import StreamProtocol

enum SillKeys {
    /// Windows virtual-key code → USB HID usage (page 7); nil for keys the Mac has no use for.
    static func hid(vk: Int) -> UInt16? {
        switch vk {
        case 0x41...0x5A: return UInt16(0x04 + vk - 0x41)          // A-Z
        case 0x31...0x39: return UInt16(0x1E + vk - 0x31)          // 1-9
        case 0x30: return 0x27
        case 0x0D: return 0x28                                     // Enter
        case 0x1B: return 0x29                                     // Esc
        case 0x08: return 0x2A                                     // Backspace
        case 0x09: return 0x2B                                     // Tab
        case 0x20: return 0x2C                                     // Space
        case 0xBD: return 0x2D                                     // -
        case 0xBB: return 0x2E                                     // =
        case 0xDB: return 0x2F                                     // [
        case 0xDD: return 0x30                                     // ]
        case 0xDC: return 0x31                                     // \
        case 0xBA: return 0x33                                     // ;
        case 0xDE: return 0x34                                     // '
        case 0xC0: return 0x35                                     // `
        case 0xBC: return 0x36                                     // ,
        case 0xBE: return 0x37                                     // .
        case 0xBF: return 0x38                                     // /
        case 0xE2: return 0x64                                     // ISO \ (102nd key)
        case 0x14: return 0x39                                     // Caps Lock
        case 0x70...0x7B: return UInt16(0x3A + vk - 0x70)          // F1-F12
        case 0x7C...0x87: return UInt16(0x68 + vk - 0x7C)          // F13-F24
        case 0x2C: return 0x46                                     // Print Screen
        case 0x91: return 0x47                                     // Scroll Lock
        case 0x13: return 0x48                                     // Pause
        case 0x2D: return 0x49                                     // Insert
        case 0x24: return 0x4A                                     // Home
        case 0x21: return 0x4B                                     // Page Up
        case 0x2E: return 0x4C                                     // Delete
        case 0x23: return 0x4D                                     // End
        case 0x22: return 0x4E                                     // Page Down
        case 0x27: return 0x4F                                     // Right
        case 0x25: return 0x50                                     // Left
        case 0x28: return 0x51                                     // Down
        case 0x26: return 0x52                                     // Up
        case 0x90: return 0x53                                     // Num Lock (Clear)
        case 0x6F: return 0x54                                     // keypad /
        case 0x6A: return 0x55                                     // keypad *
        case 0x6D: return 0x56                                     // keypad -
        case 0x6B: return 0x57                                     // keypad +
        case 0x61...0x69: return UInt16(0x59 + vk - 0x61)          // keypad 1-9
        case 0x60: return 0x62                                     // keypad 0
        case 0x6E: return 0x63                                     // keypad .
        case 0x5D: return 0x65                                     // Menu
        case 0xAD: return 0x7F                                     // Mute
        case 0xAF: return 0x80                                     // Volume Up
        case 0xAE: return 0x81                                     // Volume Down
        case 0x11, 0xA2: return 0xE0                               // Ctrl → Control
        case 0x10, 0xA0: return 0xE1                               // Shift
        case 0x12, 0xA4: return 0xE2                               // Alt → Option
        case 0x5B: return 0xE3                                     // Win → Command
        case 0xA3: return 0xE4
        case 0xA1: return 0xE5
        case 0xA5: return 0xE6
        case 0x5C: return 0xE7
        default: return nil
        }
    }

    /// Moonlight's MODIFIER_* bits → UIKeyModifierFlags raw bits.
    static func flags(moonlight m: UInt8) -> UInt64 {
        var f: UIKeyModifierFlags = []
        if m & 0x01 != 0 { f.insert(.shift) }
        if m & 0x02 != 0 { f.insert(.control) }
        if m & 0x04 != 0 { f.insert(.alternate) }
        if m & 0x08 != 0 { f.insert(.command) }
        return UInt64(f.rawValue)
    }
}

extension SillSession {
    /// A relative move in Moonlight's units (about a pixel of a 1920-wide picture).
    @objc(inputMoveByX:y:) public func inputMoveBy(x dx: Int, y dy: Int) {
        let (w, h) = videoAspectReference()
        inputQueue.async { self.moveCursor(toX: self.cursor.0 + Double(dx) / w, y: self.cursor.1 + Double(dy) / h) }
    }

    /// An absolute position as a 0…1 fraction of the picture.
    @objc(inputPositionX:y:) public func inputPosition(x: Double, y: Double) {
        inputQueue.async { self.moveCursor(toX: x, y: y) }
    }

    /// Moonlight's BUTTON_LEFT 1, MIDDLE 2, RIGHT 3; the Mac takes left and right.
    @objc(inputButton:down:) public func inputButton(_ button: Int, down: Bool) {
        let action: PointerAction
        switch button {
        case 1: action = down ? .leftDown : .leftUp
        case 3: action = down ? .rightDown : .rightUp
        default: return
        }
        inputQueue.async { self.sendNow(.pointer(action, x: self.cursor.0, y: self.cursor.1)) }
    }

    /// Wheel amounts in Moonlight's units (120 a notch; positive y is up, positive x is right).
    @objc(inputScrollX:y:) public func inputScroll(x: Int, y: Int) {
        let step = 0.04   // of the picture, per notch
        inputQueue.async {
            let c = self.cursor
            self.sendNow(.scroll(x: c.0, y: c.1, dx: -Double(x) / 120 * step, dy: Double(y) / 120 * step))
        }
    }

    @objc(inputKey:down:modifiers:) public func inputKey(_ vk: Int, down: Bool, modifiers: UInt8) {
        guard let usage = SillKeys.hid(vk: vk) else { return }
        let flags = SillKeys.flags(moonlight: modifiers)
        inputQueue.async { self.sendNow(.key(hidUsage: usage, down: down, modifiers: flags)) }
    }

    @objc(inputText:) public func inputText(_ text: String) {
        inputQueue.async { self.sendNow(.text(text)) }
    }

    /// A trackpad gesture (kind 28); false when this Mac's Sill doesn't take them. Main queue.
    @objc(inputGesture:fingers:) public func inputGesture(_ name: String, fingers: Int) -> Bool {
        catalog.gesture(name, fingers: fingers)
    }
}
