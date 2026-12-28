import Foundation

public enum USBError: Error, Equatable, LocalizedError {
    case notConnected, updateMode, busy, unplugged, cancelled
    /// Another of Line 6's devices is there, and no HX Effects.
    case otherModel(String)
    /// The unit stopped answering.
    case silent(String)
    case refused(String)
    case unexpected(String)
    /// A slot that reads back differently from what was stored in it.
    case damaged(String)
    /// A slot that no longer holds what it did when the presets were read.
    case changed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: "No HX Effects on USB."
        case .otherModel(let name): "The \(name) is plugged in, and this only works with the HX Effects. Nothing was sent to it."
        case .updateMode: "The HX Effects is in update mode: turn it off and on first."
        case .busy: "Another program is using the HX Effects. Quit HX Edit and Line 6 Updater, then try again."
        case .unplugged: "The HX Effects left USB."
        case .cancelled: "Cancelled."
        case .silent(let what): "\(what). The unit's USB connection may be stuck: unplug the USB cable and plug it back in, then try again."
        case .refused(let what), .unexpected(let what): what
        case .damaged(let slot):
            "\(slot) reads back differently after three writes. Don't load it on the unit: it could freeze. Turn the unit off and on, then send the preset to \(slot) again."
        case .changed(let slot): "\(slot) has changed on the unit since its presets were read, so nothing was sent. Read the unit again first."
        }
    }
}

/// The two bulk endpoints of the unit's data interface.
protocol USBLink: AnyObject {
    func write(_ packet: [UInt8]) throws
    /// The next packet from the unit, or nil if none comes in time. Throws once the unit is gone.
    func read(within seconds: TimeInterval) throws -> [UInt8]?
    func close()
}
