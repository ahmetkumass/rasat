// The settings shown in the window, kept in UserDefaults. Ranges are the steppers' ranges.

import Foundation

enum Settings {
    private static let d = UserDefaults.standard

    static let firstRange: ClosedRange<Double> = 0...10, firstStep = 0.5
    static let intervalRange: ClosedRange<Double> = 1...30, intervalStep = 0.5
    static let attachRange: ClosedRange<Double> = 1...10

    /// Take photos while a microphone is running (Dictation). Off: nothing is taken or attached
    /// automatically; Take Photo and Claude's `look` tool still work. On by default.
    static var captureOn: Bool {
        get { d.object(forKey: "captureOnDictation") as? Bool ?? true }
        set { d.set(newValue, forKey: "captureOnDictation") }
    }
    /// Seconds from Dictation start to the first photo.
    static var firstDelay: Double {
        get { (d.object(forKey: "firstDelay") as? Double ?? 2).clamped(to: firstRange) }
        set { d.set(newValue, forKey: "firstDelay") }
    }
    /// Seconds between photos after the first.
    static var interval: Double {
        get { (d.object(forKey: "interval") as? Double ?? 3).clamped(to: intervalRange) }
        set { d.set(newValue, forKey: "interval") }
    }
    /// How many of the newest photos the plugin attaches to a message. All go to the archive.
    static var attachCount: Int {
        get { Int((d.object(forKey: "attachCount") as? Double ?? 3).clamped(to: attachRange)) }
        set { d.set(Double(newValue), forKey: "attachCount") }
    }
    /// The camera picked in the window (AVCaptureDevice.uniqueID). Nil until one is picked.
    static var cameraID: String? {
        get { d.string(forKey: "cameraID") }
        set { d.set(newValue, forKey: "cameraID") }
    }

    static var asFields: [String: Any] {
        ["capture": captureOn, "first_delay": firstDelay, "interval": interval, "attach": attachCount]
    }
}

extension Double {
    func clamped(to r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}
