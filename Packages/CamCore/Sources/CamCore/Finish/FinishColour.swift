import Foundation

/// The last step of a finished copy: from the look's linear Display P3 to a Rec.709 file. Finish.metal does the same.
public enum FinishColour {
    /// Between what Windows and the iPhone make of a Rec.709 file. Phone check C compares both screens.
    public static let gamma = 2.2
    /// Colors less vivid than this share of what Rec.709 can hold stay as they are.
    public static let softStart = 0.9

    /// Linear in, linear out, always 0...1. Greys and the brightness stay exact: a color that is too vivid for Rec.709
    /// moves towards the grey of its own brightness, the more the further out it is.
    public static func rec709(p3 light: (Double, Double, Double)) -> (Double, Double, Double) {
        let inside = { (value: Double) in min(max(value, 0), 1) }
        let c = CubeLook.p3To709((inside(light.0), inside(light.1), inside(light.2)))
        let grey = 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
        guard grey > 0 else { return (0, 0, 0) }
        guard grey < 1 else { return (1, 1, 1) }
        // How far the worst channel is from grey, where 1 is the edge of Rec.709.
        let reach = max((max(c.0, c.1, c.2) - grey) / (1 - grey), (grey - min(c.0, c.1, c.2)) / grey)
        guard reach > softStart else { return c }
        let over = reach - softStart, room = 1 - softStart
        let scale = (softStart + room * over / (over + room)) / reach
        return (inside(grey + (c.0 - grey) * scale), inside(grey + (c.1 - grey) * scale), inside(grey + (c.2 - grey) * scale))
    }

    /// The codes of the file, 0...1.
    public static func codes(p3 light: (Double, Double, Double)) -> (Double, Double, Double) {
        let c = rec709(p3: light)
        return (pow(c.0, 1 / gamma), pow(c.1, 1 / gamma), pow(c.2, 1 / gamma))
    }

    /// 10-bit video range with the BT.709 matrix, not rounded.
    public static func yCbCr10(codes c: (Double, Double, Double)) -> (y: Double, cb: Double, cr: Double) {
        let y = 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
        return (64 + 876 * y, 512 + 896 * (c.2 - y) / 1.8556, 512 + 896 * (c.0 - y) / 1.5748)
    }
}
