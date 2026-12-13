import Foundation

public func stretched(n: Double, s: Double, knee: Double, ceiling: Double) -> Double {
    let u = min(max((s - knee) / (1 - knee), 0), 1)
    return pow(n, 1 - u) * pow(max(ceiling, n), u)
}

public func factorToSend(slider: Double, level: Double, factor: Double, headroom: Double,
                         panelMax: Double, ceiling: Double, brightnessCap: Double, sent: Double) -> Double? {
    let native = level / factor / headroom
    guard native > 0 else { return nil }
    let cap = min(panelMax, brightnessCap)
    let want = min(16, max(1, min(stretched(n: native, s: slider, knee: 0.5, ceiling: ceiling), cap / headroom) / native))
    if want > sent, level >= cap * 0.999 { return nil }
    return abs(want - sent) / sent > 0.02 ? want : nil
}
