import Foundation

/// Row-major 3x3 matrices for linear light, all D65, so no chromatic adaptation is needed.
public struct Matrix3: Sendable, Equatable {
    public let rows: [Double]
    public init(_ rows: [Double]) {
        precondition(rows.count == 9)
        self.rows = rows
    }
    public func callAsFunction(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (rows[0] * v.0 + rows[1] * v.1 + rows[2] * v.2,
         rows[3] * v.0 + rows[4] * v.1 + rows[5] * v.2,
         rows[6] * v.0 + rows[7] * v.1 + rows[8] * v.2)
    }
    public func times(_ o: Matrix3) -> Matrix3 {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 {
            out[r * 3 + c] += rows[r * 3 + k] * o.rows[k * 3 + c]
        } } }
        return Matrix3(out)
    }
}

/// AWG is Apple Wide Gamut, the primaries of Apple Log 2:
/// R (0.725, 0.301), G (0.221, 0.814), B (0.068, -0.076), white D65 (0.3127, 0.3290).
public enum Gamut {
    public static let awgToXYZ = Matrix3([0.6514915, 0.2215531, 0.0774113, 0.2704813, 0.8160373, -0.0865185, -0.0233638, -0.0350876, 1.1475092])
    public static let xyzToAWG = Matrix3([1.7268435, -0.4753860, -0.1523360, -0.5704962, 1.3864728, 0.1430215, 0.0177152, 0.0327153, 0.8727243])
    public static let awgTo2020 = Matrix3([1.0281009, 0.0989788, -0.1270798, 0.0025203, 1.1708496, -0.1733700, -0.0220876, -0.0640504, 1.0861380])
    public static let rec2020ToAWG = Matrix3([0.9750429, -0.0768565, 0.1018136, 0.0008445, 0.8615375, 0.1376179, 0.0198782, 0.0492426, 0.9308793])
    public static let awgToP3 = Matrix3([1.3819790, -0.1934716, -0.1885074, -0.0641893, 1.2537948, -0.1896054, -0.0196064, -0.0877925, 1.1073990])
    public static let p3ToAWG = Matrix3([0.7313806, 0.1230514, 0.1455680, 0.0398801, 0.8139664, 0.1461534, 0.0161107, 0.0667084, 0.9171810])
    public static let awgTo709 = Matrix3([1.7072804, -0.5190199, -0.1882605, -0.1250107, 1.3146624, -0.1896516, -0.0436243, -0.1912144, 1.2348387])
    public static let rec709ToAWG = Matrix3([0.6081040, 0.2593534, 0.1325426, 0.0623155, 0.8046088, 0.1330756, 0.0311326, 0.1337558, 0.8351115])
    public static let rec2020ToP3 = Matrix3([1.3435783, -0.2821797, -0.0613986, -0.0652975, 1.0757879, -0.0104905, 0.0028218, -0.0195985, 1.0167767])
    public static let rec2020To709 = Matrix3([1.6604910, -0.5876411, -0.0728499, -0.1245505, 1.1328999, -0.0083494, -0.0181508, -0.1005789, 1.1187297])
    public static let xyzTo2020 = Matrix3([1.7166512, -0.3556708, -0.2533663, -0.6666844, 1.6164812, 0.0157685, 0.0176399, -0.0427706, 0.9421031])
}
