/// Smoothstep interpolation for opacity only. Clamping keeps custom ranges safe at their ends.
enum JimmyDesignFalloff {
    nonisolated static func opacity(at fraction: Double) -> Double {
        let t = min(max(fraction, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
