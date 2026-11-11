#!/usr/bin/env python3
"""Promo audio: one voice clip per on-screen beat, a spatial stereo ambient bed, and timings.json for the renderer.
Narrator: Kokoro (neural, runs locally; model files in build/promo/models). KOKORO_VOICE / SPEED override it,
e.g. KOKORO_VOICE=am_fenrir. Set VOICE=<macOS voice> to use `say` instead."""
import json, subprocess, wave, os
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "../../build/promo"); os.makedirs(OUT, exist_ok=True)
SR = 44100
SAY_VOICE, RATE = os.environ.get("VOICE"), int(os.environ.get("RATE", "205"))
KOKORO_VOICE, SPEED = os.environ.get("KOKORO_VOICE", "am_michael"), float(os.environ.get("SPEED", "1.08"))

# (what the voice says, what the screen shows — <em> marks the highlighted words,
#  the real app screenshot behind it: file in build/promo/shots plus the x, y, width of the region to show)
BEATS = [
    ("Meet Proxima.",                          "Meet <em>Proxima.</em>",                 None),
    ("See every request, live.",               "See <em>every request,</em> live.",      ("traffic.png", 570, 150, 1700)),
    ("Rewrite any response with Map Local.",   "Rewrite it with <em>Map Local.</em>",    ("maplocal.png", 1420, 1010, 1440)),
    ("Delay and throttle anything.",           "<em>Delay</em> and <em>throttle.</em>",  ("delay.png", 570, 104, 1500)),
    ("Read every web socket message.",         "Every <em>WebSocket</em> message.",      ("websocket.png", 530, 1010, 1640)),
    ("Only on the domains you choose.",        "Only the domains <em>you choose.</em>",  ("domains.png", 570, 104, 1700)),
    ("Proxima. Free, native, and yours.",      "@logo",                                  None),
]
LEAD, GAP, TAIL = 0.5, 0.95, 2.1

def run(*a): subprocess.run(a, check=True, capture_output=True)
def load(p):
    with wave.open(p) as w: return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768

kokoro = None
if not SAY_VOICE:
    import soundfile as sf
    from kokoro_onnx import Kokoro
    kokoro = Kokoro(f"{OUT}/models/kokoro-v1.0.onnx", f"{OUT}/models/voices-v1.0.bin")

TRIM = "silenceremove=start_periods=1:start_threshold=-48dB"
clips = []
for i, (line, _, _) in enumerate(BEATS):
    raw, fx = f"{OUT}/vo{i}.raw.wav", f"{OUT}/vo{i}.wav"
    if kokoro:
        samples, sr = kokoro.create(line, voice=KOKORO_VOICE, speed=SPEED, lang="en-us")
        sf.write(raw, samples, sr)
    else:
        run("say", "-v", SAY_VOICE, "-r", str(RATE), "-o", raw, "--file-format=WAVE", f"--data-format=LEI16@{SR}", line)
    run("ffmpeg", "-y", "-i", raw, "-af",
        f"{TRIM},areverse,{TRIM},areverse,highpass=f=70,"
        "acompressor=threshold=-20dB:ratio=2.5:attack=5:release=120,loudnorm=I=-15:TP=-2:LRA=7",
        "-ac", "1", "-ar", str(SR), "-c:a", "pcm_s16le", fx)
    clips.append(load(fx))

beats, t = [], LEAD
for (line, show, shot), c in zip(BEATS, clips):
    d = len(c) / SR
    beats.append({"voice": t, "vdur": d, "show": show, "shot": shot}); t += d + GAP
total = t - GAP + TAIL
for i, b in enumerate(beats):
    b["start"] = b["voice"] - 0.14
    b["end"] = beats[i + 1]["voice"] - 0.14 if i + 1 < len(beats) else total
json.dump({"total": total, "beats": beats}, open(f"{OUT}/timings.json", "w"), indent=1)

n = int(total * SR); tt = np.arange(n) / SR
voice = np.zeros(n, dtype=np.float32)
for b, c in zip(beats, clips):
    a = int(b["voice"] * SR); voice[a:a + len(c)] += c[: n - a]

# ---- spatial ambient bed (stereo): wide detuned pads, a panning arp with ping-pong echoes, a soft heartbeat, long reverb
rng = np.random.default_rng(11)
L, R = np.zeros(n, np.float32), np.zeros(n, np.float32)       # reverberated layer
subL = np.zeros(n, np.float32)                                # dry centre layer
bpm = 100; beat = 60 / bpm; bar = 4 * beat
chords = [(110.0, 130.81, 164.81, 220.0), (87.31, 130.81, 174.61, 220.0), (130.81, 164.81, 196.0, 261.63), (98.0, 146.83, 196.0, 246.94)]
def tone(f, k, harm=5, roll=1.6): return sum(np.sin(2 * np.pi * f * m * k) / m ** roll for m in range(1, harm + 1))
def add(buf, at, sig, g=1.0):
    a = int(at * SR)
    if 0 <= a < n: buf[a:a + len(sig)] += (sig[: n - a] * g).astype(np.float32)

clen = 2 * bar
for ci in range(int(total / clen) + 2):                       # pads: slow hann swells, different detune per ear
    k = np.arange(int(clen * 1.5 * SR)) / SR; w = np.hanning(len(k))
    for f in chords[ci % 4]:
        add(L, ci * clen - clen * .25, tone(f * 0.996, k) * w, 0.07)
        add(R, ci * clen - clen * .25, tone(f * 1.004, k) * w, 0.07)
        add(L, ci * clen - clen * .25, np.sin(2 * np.pi * f * 2.003 * k) * w, 0.025)
        add(R, ci * clen - clen * .25, np.sin(2 * np.pi * f * 1.997 * k) * w, 0.025)
step = beat / 2
for s in range(int(total / step)):                            # arp: orbits left↔right, echoes bounce to the other ear
    at = s * step
    if at < bar: continue
    ch = chords[int(at / clen) % 4]; f = ch[[0, 2, 1, 3, 2, 3, 1, 2][s % 8]] * 2
    e = np.exp(-np.arange(int(0.5 * SR)) / (0.11 * SR)); k = np.arange(len(e)) / SR
    p = (np.sin(2 * np.pi * at / 4.8) + 1) / 2; gl, gr = np.cos(p * np.pi / 2), np.sin(p * np.pi / 2)
    pl = (np.sin(2 * np.pi * f * k) + 0.35 * np.sin(4 * np.pi * f * k)) * e * 0.10
    add(L, at, pl, gl); add(R, at, pl, gr)
    add(R, at + 0.45, pl, gl * 0.45); add(L, at + 0.45, pl, gr * 0.45)
    add(L, at + 0.90, pl, gl * 0.2);  add(R, at + 0.90, pl, gr * 0.2)
for b in range(int(total / beat)):                            # heartbeat sub on 1 and the "and" of 2
    for off, g in ((0, 0.55), (1.5 * beat, 0.3)) if b % 4 == 0 else ():
        e = np.exp(-np.arange(int(0.4 * SR)) / (0.09 * SR)); k = np.arange(len(e)) / SR
        add(subL, b * beat + off, np.sin(2 * np.pi * (46 * k + 1.2 * (1 - np.exp(-k / 0.03)))) * e, g)

def reverb(x, seed, decay=1.1, length=3.2):
    r = np.random.default_rng(seed); m = int(length * SR)
    ir = r.standard_normal(m) * np.exp(-np.arange(m) / (decay * SR))
    ir = np.convolve(ir, np.ones(10) / 10, mode="same")       # darken the tail
    N = 1 << int(np.ceil(np.log2(n + m)))
    y = np.fft.irfft(np.fft.rfft(x, N) * np.fft.rfft(ir, N), N)[:n]
    return (y / (np.max(np.abs(y)) + 1e-9)).astype(np.float32)
wetL, wetR = reverb(L, 1), reverb(R, 2)                       # decorrelated tails = width
mL = L * 0.9 + wetL * 0.42 + wetR * 0.10 + subL
mR = R * 0.9 + wetR * 0.42 + wetL * 0.10 + subL

fade = np.clip(tt / 0.6, 0, 1) * np.clip((total - tt) / 1.6, 0, 1)
venv = np.abs(voice); win = int(0.14 * SR)
c = np.cumsum(np.insert(venv, 0, 0.0)); venv = np.concatenate([(c[win:] - c[:-win]) / win, np.zeros(win - 1)])
duck = 1 - 0.5 * np.clip(venv * 9, 0, 1)
out = np.stack([np.tanh((voice + mL * fade * duck * 0.8) * 1.1), np.tanh((voice + mR * fade * duck * 0.8) * 1.1)], axis=1) * 0.92
with wave.open(f"{OUT}/audio.wav", "w") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes((out * 32767).astype(np.int16).tobytes())
print(json.dumps({"voice": SAY_VOICE or KOKORO_VOICE, "total": round(total, 2), "beats": len(beats)}))
