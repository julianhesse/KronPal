"""Generate and audit KronPal reminders by default, or use --completions or --alarms. Requires numpy, scipy and ffmpeg."""
import argparse
from pathlib import Path
import subprocess
import numpy as np
from numpy import exp, sin, pi
from scipy import signal

RATE = 44100
OUT = Path(__file__).resolve().parents[1] / "KronPal" / "Sounds"
SCALE = (0, 2, 4, 7, 9, 12)
# Root, subtask duration, task duration, group melody, project melody
SETS = {
    "felt": (220, .57, .86, (0, 4, 7), (0, 7, 9, 4, 2, 0)),
    "cedar": (392, .23, .38, (0, 7, 4, 12), (0, 4, 7, 12, 7, 0)),
    "dew": (440, .33, .50, (0, 2, 7), (0, 2, 7, 9, 4, 0)),
    "porcelain": (493.883, .56, .82, (0, 7, 12), (0, 7, 4, 9, 7, 0)),
    "velvet": (196, .46, .72, (0, 9, 7), (0, 4, 9, 7, 2, 0)),
}


def voice(material, f, t, rng):
    phase = 2*pi*f*t

    def grain(low, high):
        band = signal.butter(2, [low, high], fs=RATE, btype="bandpass", output="sos")
        return signal.sosfilt(band, rng.standard_normal(len(t)))

    if material == "felt":
        # Paired strings with stiffness, hammer and soundboard.
        y = .37*grain(180, 1500)*exp(-85*t)
        for n, amp in enumerate((1, .61, .32, .11, .065, .035), 1):
            p = phase*n*np.sqrt(1+.00022*(n*n-1))
            y += amp*exp(-(5+2*n)*t)*(.6*sin(p)+.4*sin(1.0027*p))
        return y*(1-exp(-440*t))
    if material == "cedar":
        # Dry impact and short, non-harmonic cavity modes.
        y = 1.15*grain(620, 4200)*exp(-135*t)
        for ratio, amp, decay in [(1, 1, 31), (1.56, .53, 56), (2.73, .42, 94), (4.21, .19, 151)]:
            y += amp*sin(phase*ratio)*exp(-decay*t)
        return np.tanh(1.65*y)*(1-exp(-950*t))
    if material == "dew":
        # A contracting bubble rises rapidly into tune.
        p = 2*pi*f*(t-.0039*(1-exp(-95*t)))
        return (sin(p)+.22*sin(2*p)*exp(-60*t)+.18*grain(900, 3200)*exp(-85*t))*(1-exp(-330*t))*exp(-19*t)
    if material == "porcelain":
        # Closely spaced rim modes and a quickly damped ceramic clink.
        y = .62*sin(phase)+.38*sin(phase+2*pi*3.2*t)
        y += .32*sin(2.64*phase)*exp(-13*t)+.105*sin(4.53*phase)*exp(-33*t)
        return y*(1-exp(-650*t))*exp(-6*t)
    # Detuned pulse pair through a closing low-pass, with soft saturation.
    y = sin(phase)+.74*sin(.994*phase)
    for n in range(2, 15):
        y += 1.6*sin(pi*.36*n)/n*sin(phase*n)*exp(-n*10*t)
    return np.tanh(y*.95)*(1-exp(-130*t))*exp(-9*t)


def render(name, kind, step):
    base, small, full, group, project = SETS[name]
    duration = dict(subtask=small, task=full, group=1.32, project=2.55)[kind]
    y = np.zeros(round(RATE*duration))
    rng = np.random.default_rng(42+step)
    root = base*2**(SCALE[step]/12)

    def hit(start, note, gain, stretch=1):
        segment = y[round(start*RATE):]
        t = np.arange(len(segment))/RATE
        # Stretch decay without transposing the oscillator.
        segment += gain*voice(name, root*2**(note/12)*stretch, t/stretch, rng)

    if kind == "subtask":
        hit(0, 0, 1)
    elif kind == "task":
        hit(0, 0, 1, 1.25)
        hit(.058, 7, .46)
    elif kind == "group":
        for i, note in enumerate(group):
            hit(i*.143, note, .84+.05*i, 1.35)
        hit((len(group)-1)*.143, -12, .64, 1.75)
    else:
        for i, note in enumerate(project):
            hit((0, .175, .36, .69, .91, 1.27)[i], note, 1, 1.6)
        hit(0, -12, .5, 2)
        hit(.69, -5, .52, 2)
        for start, note, level in [(1.26, -12, .78), (1.32, 4, .49), (1.40, 7, .55), (1.52, 12, .32)]:
            hit(start, note, level, 2.45)
    # Small room reflections, progressively more space on larger milestones.
    if kind in ("group", "project"):
        room = rng.normal(size=round(.55*RATE))
        room = signal.sosfilt(signal.butter(2, 3200, fs=RATE, output="sos"), room)
        room *= exp(-np.arange(len(room))/RATE*10)
        room[:900] = 0
        y += (.14 if kind == "group" else .23)*signal.fftconvolve(y, room/np.linalg.norm(room))[:len(y)]
    y[-3500:] *= np.cos(np.linspace(0, pi/2, 3500))**2
    return np.pad(y, (441, 0)), root


def db(x):
    return 20*np.log10(max(x, 1e-12))


def level(y):
    # Maximum 400 ms K-weighted energy, including zero padding for short hits.
    weighted = signal.sosfilt([[1.530841,-2.65098,1.16908,1,-1.663655,.712595],
                               [1,-2,1,1,-1.98917,.9892]], y)
    window = int(.4*RATE)
    energy = np.cumsum(np.pad(weighted**2, (1, window)))
    return db(np.sqrt(max(energy[window:]-energy[:-window])/window))-.691


def encode(path, y):
    cmd = ["ffmpeg", "-loglevel", "error", "-y"]
    raw = ["-f", "f32le", "-ar", str(RATE), "-ac", "1"]
    subprocess.run(cmd+raw+["-i", "-", "-c:a", "aac", "-b:a", "96k", str(path)],
                   input=y.astype("<f4").tobytes(), check=True)
    data = subprocess.check_output(cmd+["-i", str(path)]+raw+["-"])
    return np.frombuffer(data, dtype="<f4").astype(float)


def audit(y, root, kind, name):
    peak = db(abs(signal.resample_poly(y, 4, 1)).max())
    onset = np.flatnonzero(abs(y)>.002)[0]*1000/RATE
    end = db(abs(y[-440:]).max())
    edge = db(max(abs(y[0]), abs(y[-1])))
    cents = 0
    if kind in ("task", "subtask"):
        section = y[round(.019*RATE):round(.067*RATE)]
        if name == "dew":  # Measure the settled pitch after the bubble attack.
            section = y[round(.05*RATE):round(.129*RATE)]
        spectrum = abs(np.fft.rfft(section*np.hanning(len(section)), RATE*4))
        cents = 1200*np.log2(spectrum.argmax()/4/root)
    if abs(cents)>=20 or edge>=-52 or end>=-55: print(kind, root, cents, edge, end)
    assert peak < -3 and onset < 15 and end < -55 and edge < -52 and abs(cents)<20
    assert len(y)/RATE <= dict(subtask=.6, task=.9, group=1.6, project=3.2)[kind]
    return len(y)/RATE, peak, db(np.sqrt(np.mean(y*y))), level(y), onset, end, edge, cents


# Duration and maximum 400 ms K level. Allow more headroom for the
# sustained breath and taps to balance integrated loudness across gestures.
REMINDERS = {
    "bowl": (3.1, -27.4),
    "clock": (2.65, -28.1),
    "mist": (2.85, -29.9),
    "willow": (1.55, -29.4),
    "bronze": (3.35, -27.1),
}


def reminder(name):
    rng = np.random.default_rng(763)
    y = np.zeros(round(RATE*REMINDERS[name][0]))

    def strike(start, gain, attack, modes):
        # Each mode has frequency in Hz, amplitude and decay rate per second.
        part = y[round(start*RATE):]
        t = np.arange(len(part))/RATE
        tone = sum(a*sin(2*pi*f*t)*exp(-d*t) for f, a, d in modes)
        part += gain*(1-exp(-t/attack))**2*tone

    if name == "bowl":
        # A soft mallet excites the rim. The upper modes settle first.
        strike(0, 1, .018, [(392, 1, 1.65), (394.1, .16, 2),
                            (1051, .32, 3.7), (1968, .095, 6)])
    elif name == "clock":
        # A falling fourth, with a quieter second stroke.
        for start, f, gain in [(0, 523.25, 1), (.72, 392, .81)]:
            strike(start, gain, .014, [(f, 1, 3.5), (f*.5, .31, 4),
                                        (f*2.01, .24, 6), (f*3.04, .09, 9)])
    elif name == "mist":
        # A single breath through a pair of open pipes.
        t = np.arange(len(y))/RATE
        band = signal.butter(2, [420, 1450], fs=RATE, btype="bandpass", output="sos")
        air = signal.sosfilt(band, rng.standard_normal(len(t)))
        y = (.55*sin(2*pi*220*t) + sin(2*pi*330*t) + .32*sin(2*pi*331.2*t)
             + .24*sin(2*pi*660*t) + .48*air)
        y *= (1-exp(-t/.32))*exp(-1.95*t**1.5)
    elif name == "willow":
        # Two hollow taps on the same block, the second more muted.
        for start, gain in [(0, 1), (.41, .70)]:
            strike(start, gain, .009, [(348, 1, 12), (557, .58, 18),
                                        (927, .31, 27), (1490, .14, 43)])
    else:
        # Split casting modes beat slowly above a deep hum.
        strike(0, 1, .035, [(174.6, .63, 1.65), (349.2, 1, 1.3),
                            (350.4, .44, 1.5), (419, .21, 2.9), (701, .22, 3)])

    # Diffuse reflections soften the space between strokes.
    room = rng.normal(size=round(.9*RATE))
    room *= exp(-np.arange(len(room))/RATE*6)
    room[:round(.029*RATE)] = 0
    wet = signal.fftconvolve(y, room/np.linalg.norm(room))[:len(y)]
    y += (.15 if name == "willow" else .28)*wet
    y[-RATE//3:] *= np.cos(np.linspace(0, pi/2, RATE//3))**2
    return np.pad(y, (round(.015*RATE), 0))


# Duration, root frequency and (start, semitones, strength) for each call.
ALARMS = {
    "stride": (2.6, 349.23, [(0, 0, 1), (.23, 0, .74), (.57, 7, 1),
                             (1.14, 4, .85), (1.37, 7, .94)]),
    "lark": (2.8, 523.25, [(0, 4, .92), (.31, 7, 1), (.96, 4, .86),
                            (1.27, 2, .78), (1.58, 0, .9)]),
    "conga": (2.3, 220, [(0, 0, 1), (.36, 12, .87), (.54, 7, .71),
                          (.9, 0, 1), (1.26, 12, .8), (1.44, 12, .94)]),
    "sail": (3.1, 293.66, [(0, 0, 1), (0, 7, .65), (.74, 2, .9), (.74, 9, .63),
                            (1.48, 7, .85), (1.48, 12, .66)]),
    "prism": (2.9, 659.26, [(0, 0, 1), (.18, -5, .82), (.36, -9, .77),
                             (1, 0, .95), (1.18, -5, .8), (1.36, -2, .84)]),
}


def alarm(name):
    duration, root, notes = ALARMS[name]
    y = np.zeros(round(duration*RATE))
    rng = np.random.default_rng(814)
    for start, step, gain in notes:
        part = y[round(start*RATE):]
        t = np.arange(len(part))/RATE
        f = root*2**(step/12)
        p = 2*pi*f*t
        if name == "stride":
            # Plucked strings with a bright, quickly muted pick attack.
            tone = sum(a*sin(n*p)*exp(-(3.8+1.6*n)*t)
                       for n, a in enumerate((1, .53, .25, .16, .08), 1))
            attack = .004
        elif name == "lark":
            # Flute tonguing, then a small upward scoop and vibrato.
            q = p-2*pi*f*.002*(1-exp(-28*t))+.09*sin(2*pi*5*t)
            band = signal.butter(2, [750, 2400], fs=RATE, btype="bandpass", output="sos")
            air = signal.sosfilt(band, rng.standard_normal(len(t)))
            tone = (sin(q)+.15*sin(2*q)+.23*air)*exp(-14*t*t)
            attack = .023
        elif name == "conga":
            # A drumhead drops in pitch as the skin relaxes.
            q = p+2*pi*f*.006*(1-exp(-48*t))
            tone = (sin(q)+.78*sin(1.59*q)+.44*sin(2.14*q)*exp(-9*t))*exp(-9*t)
            attack = .003
        elif name == "sail":
            # Swelling pairs of reeds, slightly out of tune.
            tone = (sin(p)+.68*sin(1.004*p)+.34*sin(2*p)+.26*sin(3*p))*exp(-4*t*t)
            attack = .044
        else:
            # Glass bars with a brief shimmer above the ringing note.
            tone = sin(p+.67*exp(-14*t)*sin(2.41*p))*exp(-4*t)
            attack = .006
        part += gain*(1-exp(-t/attack))**2*tone

    # Two short reflections and a silent tail.
    for delay, gain in [(.061, .14), (.103, .08)]:
        offset = round(delay*RATE)
        y[offset:] += gain*y[:-offset]
    y[-RATE//3:] *= np.cos(np.linspace(0, pi/2, RATE//3))**2
    return np.pad(y, (441, 2205))


def make_alerts(alarms=False):
    sounds = ALARMS if alarms else REMINDERS
    prefix = "alarm" if alarms else "reminder"
    low, high_limit = (2, 5) if alarms else (1, 3.5)
    total = 0
    print("seconds, dBTP, max 400 ms K, onset ms, last 10 ms, edge, % power above 300 Hz")
    for name in sounds:
        target = -20 if alarms else REMINDERS[name][1]
        path = OUT/f"{prefix}-{name}.m4a"
        source = alarm(name) if alarms else reminder(name)
        y = encode(path, source*10**((target-level(source))/20))
        total += path.stat().st_size
        duration = len(y)/RATE
        peak = db(abs(signal.resample_poly(y, 4, 1)).max())
        onset = np.flatnonzero(abs(y)>.002)[0]*1000/RATE
        end = db(abs(y[-441:]).max())
        edge = db(max(abs(y[0]), abs(y[-1])))
        power = abs(np.fft.rfft(y))**2
        high = 100*power[np.fft.rfftfreq(len(y), 1/RATE)>300].sum()/power.sum()
        loudness = level(y)
        print(name, np.round([duration, peak, loudness, onset, end, edge, high], 3))
        if alarms:
            # Flag abrupt sample jumps inside the phrase as well as at the edges.
            assert abs(np.diff(y)).max() < .08
        assert low <= duration <= high_limit and peak <= -3 and onset < 30
        assert end < -65 and edge < -70 and high > 40 and abs(loudness-target) < .5
    print(total, "bytes")
    assert total < (400000 if alarms else 250000)


def main():
    OUT.mkdir(exist_ok=True, parents=True)
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--alarms", action="store_true", help="regenerate only the 5 alarms")
    mode.add_argument("--completions", action="store_true",
                      help="regenerate only the 70 completion sounds")
    args = parser.parse_args()
    if not args.completions:
        return make_alerts(args.alarms)

    t = np.arange(RATE//2)/RATE
    p = 2*pi*587.33*t
    reference = level(.14*np.minimum(t/.004, 1)*(sin(p)*exp(-11*t)+.25*sin(4*p)*exp(-45*t)))
    print("Marimba", reference)
    print("seconds, dBTP, RMS dBFS, K level, onset ms, last 10 ms, edge, cents")
    total = 0
    for name in SETS:
        results = []
        for kind, offset in [("subtask", -1.6), ("task", 0), ("group", 1), ("project", 1.8)]:
            for step in range(6 if kind in ("subtask", "task") else 1):
                suffix = f"-{step}" if kind in ("subtask", "task") else ""
                path = OUT/f"{name}-{kind}{suffix}.m4a"
                y, root = render(name, kind, step)
                decoded = encode(path, y*10**((reference+offset-level(y))/20))
                total += path.stat().st_size
                try:
                    results.append(audit(decoded, root, kind, name))
                except AssertionError:
                    print("Failed", path.name)
                    raise
        print(name, np.round([np.min(results, axis=0), np.max(results, axis=0)], 3))
    print(total, "bytes")
    assert total < 1500000


if __name__ == "__main__":
    main()
