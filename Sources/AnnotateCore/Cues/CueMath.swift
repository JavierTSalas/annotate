import Foundation

/// The math of the cue synth, made from `+`, `-`, `*`, `/` and a rounding only.
///
/// The sine and the exponential of a system library can differ in the last
/// bit from one system to another. These operations are exact in IEEE 754,
/// so the samples are the same bits on each machine.
enum CueMath {
    static let pi = 3.141592653589793
    /// The natural logarithm of 10, divided by 20: decibels to an exponent.
    static let decibel = 0.11512925464970229

    /// 1/3!, 1/5! and so on to 1/19!, with the signs of the sine series.
    private static let sineTerms: [Double] = [
        -1.0 / 6.0, 1.0 / 120.0, -1.0 / 5_040.0, 1.0 / 362_880.0, -1.0 / 39_916_800.0,
        1.0 / 6_227_020_800.0, -1.0 / 1_307_674_368_000.0, 1.0 / 355_687_428_096_000.0,
        -1.0 / 121_645_100_408_832_000.0,
    ]

    /// 1/1!, 1/2! and so on to 1/10!.
    private static let expTerms: [Double] = [
        1.0, 1.0 / 2.0, 1.0 / 6.0, 1.0 / 24.0, 1.0 / 120.0, 1.0 / 720.0, 1.0 / 5_040.0,
        1.0 / 40_320.0, 1.0 / 362_880.0, 1.0 / 3_628_800.0,
    ]

    /// The sine of an angle in radians. The error is below 1e-13.
    static func sine(_ x: Double) -> Double {
        let turn = 2 * pi
        let turns = (x / turn).rounded()
        var r = x - turn * turns
        // Fold the angle into a quarter turn each side of zero. There the series is short.
        if r > pi / 2 { r = pi - r }
        if r < -pi / 2 { r = -pi - r }
        let r2 = r * r
        var sum = 0.0
        var index = sineTerms.count - 1
        while index >= 0 {
            sum = (sum + sineTerms[index]) * r2
            index -= 1
        }
        return r + r * sum
    }

    /// The cosine of an angle in radians.
    static func cosine(_ x: Double) -> Double {
        sine(x + pi / 2)
    }

    /// e to the power x, for the decays and the gains. The relative error is below 1e-12.
    static func exponential(_ x: Double) -> Double {
        if x < -700 { return 0 }
        // A small argument makes the series short. 10 squarings bring the result back.
        let small = x / 1_024
        var sum = 0.0
        var index = expTerms.count - 1
        while index >= 0 {
            sum = (sum + expTerms[index]) * small
            index -= 1
        }
        var result = 1 + sum
        for _ in 0..<10 { result *= result }
        return result
    }

    /// The linear gain of a level in decibels: -12 gives about 0.251.
    static func gain(decibels: Double) -> Double {
        exponential(decibels * decibel)
    }
}
