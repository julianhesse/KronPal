import Foundation

/// Short, soft notes, like a small marimba.
nonisolated enum Chime {
  static func wav(_ cue: SoundCue) -> Data {
    switch cue {
    case .subtask(let step): wav([scale[step]])
    // A whole task gets a second note on top.
    case .task(let step): wav([scale[step], scale[step] + 7])
    case .group: wav([0, 4, 7, 12], gap: 0.09, tail: 0.9, decay: 6)
    case .project: wav([-12, -5, 0, 4, 7, 12, 16], gap: 0.12, tail: 1.6, decay: 3.5)
    }
  }

  /// Semitones of a pentatonic scale. Any of them sound good after each other.
  static let scale = [0, 2, 4, 7, 9, 12]

  /// A mono 16-bit WAV file with the notes shortly after each other.
  private static func wav(
    _ semitones: [Int], gap: Double = 0.075, tail: Double = 0.5, decay: Double = 11
  ) -> Data {
    let rate = 44_100
    let length = tail + gap * Double(semitones.count - 1)
    var samples = [Double](repeating: 0, count: Int(length * Double(rate)))
    for (i, semitone) in semitones.enumerated() {
      let pitch = 2 * Double.pi * 587.33 * pow(2, Double(semitone) / 12)
      for n in Int(Double(i) * gap * Double(rate))..<samples.count {
        let t = Double(n) / Double(rate) - Double(i) * gap
        // A short attack and a fade at the very end, so nothing clicks.
        let edge = min(1, max(0, t) / 0.004) * min(1, Double(samples.count - n) / 1_000)
        samples[n] +=
          0.14 * edge * (sin(pitch * t) * exp(-t * decay) + 0.25 * sin(pitch * 4 * t) * exp(-t * 45))
      }
    }
    var data = Data()
    func add<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    let size = UInt32(samples.count * 2)
    data.append(contentsOf: Array("RIFF".utf8))
    add(36 + size)
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(UInt32(rate))
    add(UInt32(rate * 2))
    add(UInt16(2))
    add(UInt16(16))
    data.append(contentsOf: Array("data".utf8))
    add(size)
    for sample in samples { add(Int16(max(-1, min(1, sample)) * 32_767)) }
    return data
  }
}
