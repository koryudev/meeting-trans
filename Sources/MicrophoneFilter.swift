import Foundation

/// Causal microphone processing. One output per input sample, with no lookahead.
/// The session input lock serializes this state with capture, pause and device changes.
final class MicrophoneFilter {
    private struct Band {
        let coefficient: Float
        var low: Float = 0
        var energy: Float = 0
        var floor: Float = 0.0000001
        var gain: Float = 1

        mutating func split(_ sample: Float, residual: inout Float) -> Float {
            low += coefficient * (sample - low)
            let value = low - residual
            residual = low
            energy += value * value
            return value * gain
        }

        // Only slowly raise the noise estimate during a loud onset. Recover
        // gain quickly for speech and avoid hard muting quiet consonants.
        mutating func update(_ count: Int) {
            let power = energy / Float(count)
            energy = 0
            let speed: Float = power < floor ? 0.22 : power < floor * 3 ? 0.065 : 0.008
            floor += speed * (min(power, max(1e-7, floor * 12)) - floor)
            let desired = max(0.34, 1 - 1.1 * floor / (power + 1e-12))
            gain += (desired - gain) * (desired > gain ? 0.95 : 0.18)
        }
    }

    private let rate: Double
    private let hop: Int
    private var count = 0
    private var bands: [Band]
    private let b0, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0
    private var expected: Double?

    init(rate: Double) {
        self.rate = rate
        hop = max(1, Int(rate * 0.005))
        let k = tan(Double.pi * 85 / rate)
        let norm = 1 / (1 + sqrt(2.0) * k + k*k)
        b0 = norm
        a1 = 2 * (k*k - 1) * norm
        a2 = (1 - sqrt(2.0) * k + k*k) * norm
        bands = []
        let frequencies: [Double] = [200, 500, 1200, 2800, 6000]
        for frequency in frequencies where frequency < 0.45 * rate {
            let pole = exp(-2.0 * Double.pi * frequency / rate)
            bands.append(Band(coefficient: Float(1.0 - pole)))
        }
        bands.append(Band(coefficient: 1))
    }

    func continues(rate: Double, at pts: Double) -> Bool {
        self.rate == rate && (expected.map { abs(pts - $0) < 0.02 } ?? true)
    }

    func process(_ input: [Float], at pts: Double) -> [Float] {
        expected = pts + Double(input.count) / rate
        var output = input
        for i in output.indices {
            let x = Double(input[i].isFinite ? input[i] : 0)
            let y = b0*x + z1
            z1 = -2*b0*x - a1*y + z2
            z2 = b0*x - a2*y
            var previous: Float = 0, value: Float = 0
            for band in bands.indices { value += bands[band].split(Float(y), residual: &previous) }
            output[i] = min(1, max(-1, value))
            count += 1
            if count == hop {
                for band in bands.indices { bands[band].update(count) }
                count = 0
            }
        }
        return output
    }
}
