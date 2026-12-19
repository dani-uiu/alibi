import Foundation

/// Seedable random source with the operations the simulators need (uniform, int, gaussian).
/// A class so simulators can share and advance one stream without `inout` plumbing.
public final class Rng {
    private var state: UInt64
    private var spareGaussian: Double?

    public init(seed: UInt64) {
        state = seed
    }

    public convenience init() {
        self.init(seed: UInt64.random(in: UInt64.min...UInt64.max))
    }

    /// SplitMix64: tiny, fast, good enough for motion noise.
    private func nextBits() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    public func nextDouble() -> Double {
        Double(nextBits() >> 11) * 0x1.0p-53
    }

    /// Uniform in [0, bound).
    public func nextInt(_ bound: Int) -> Int {
        precondition(bound > 0)
        return Int(nextBits() % UInt64(bound))
    }

    public func nextBool() -> Bool {
        nextBits() & 1 == 1
    }

    /// Standard normal (Marsaglia polar method, like java.util.Random.nextGaussian).
    public func nextGaussian() -> Double {
        if let spare = spareGaussian {
            spareGaussian = nil
            return spare
        }
        while true {
            let u = 2 * nextDouble() - 1
            let v = 2 * nextDouble() - 1
            let s = u * u + v * v
            if s > 0 && s < 1 {
                let m = (-2 * log(s) / s).squareRoot()
                spareGaussian = v * m
                return u * m
            }
        }
    }

    /// Exponentially distributed with the given mean.
    func exponential(mean: Double) -> Double {
        -mean * log(1 - nextDouble())
    }
}
