#!/usr/bin/env python3
"""Builds the promo voice-over + music and writes timings.json (scene starts follow the voice)."""
import json, subprocess, wave, os, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "../../build/promo"); os.makedirs(OUT, exist_ok=True)
VOICE, RATE, SR = "Daniel", 232, 44100

LINES = [
    "Root access granted. This is Proxima. A native Mac proxy, for developers who want to see everything.",
    "It doesn't hijack your whole internet. You choose the apps, sites and domains. Everything else passes through, untouched.",
    "Watch every request, live. Grouped by app, simulator, and real device.",
    "Map Local. Rewrite any response with your own JSON. No backend required.",
    "Delay one endpoint. Throttle a whole domain. Break it, before your users do.",
    "Web sockets, message by message. JSON that folds. Shortcuts for everything.",
    "Discover every host on the wire, and promote it with one click.",
    "It even speaks M C P, so your A I agent can drive the proxy.",
    "No subscription. No license. No cloud. Proxima. Free, native, and entirely yours.",
]
LEAD, PAD, TAIL = 1.2, 0.5, 2.4

def run(*a): subprocess.run(a, check=True, capture_output=True)
def load(p):
    with wave.open(p) as w: return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768

# --- voice: slightly deeper, compressed, a touch of slapback for the "terminal in a server room" feel
clips = []
for i, line in enumerate(LINES):
    raw, fx = f"{OUT}/vo{i}.raw.wav", f"{OUT}/vo{i}.wav"
    run("say", "-v", VOICE, "-r", str(RATE), "-o", raw, "--file-format=WAVE", f"--data-format=LEI16@{SR}", line)
    run("ffmpeg", "-y", "-i", raw, "-af",
        "silenceremove=stop_periods=-1:stop_duration=0.2:stop_threshold=-45dB:stop_silence=0.17," f"asetrate={SR}*0.93,aresample={SR},atempo=1.07,highpass=f=85,"
        "acompressor=threshold=-20dB:ratio=3.5:attack=5:release=120,"
        "aecho=0.8:0.45:55:0.14,silenceremove=start_periods=1:start_threshold=-50dB,volume=1.9",
        "-ac", "1", "-ar", str(SR), fx)
    clips.append(load(fx))

starts, t = [], LEAD
for c in clips:
    starts.append(t); t += len(c) / SR + PAD
total = t - PAD + TAIL
scenes = [{"start": (0 if i == 0 else starts[i] - 0.35),
           "end": (starts[i + 1] - 0.35 if i + 1 < len(starts) else total)} for i in range(len(starts))]
json.dump({"total": total, "scenes": scenes, "voice": starts}, open(f"{OUT}/timings.json", "w"), indent=1)

n = int(total * SR)
voice = np.zeros(n, dtype=np.float32)
for s, c in zip(starts, clips):
    a = int(s * SR); voice[a:a + len(c)] += c[: n - a]

# --- music: 112 BPM synthwave pulse (kick, saw bass, arp, hats), ducked under the voice
bpm = 112; beat = 60 / bpm; tt = np.arange(n) / SR
rng = np.random.default_rng(7)
def env(length, decay): return np.exp(-np.arange(int(length * SR)) / (decay * SR))
def add(buf, at, sig):
    a = int(at * SR)
    if a < n: buf[a:a + len(sig)] += sig[: n - a]
music = np.zeros(n, dtype=np.float32)
roots = [55.0, 43.65, 65.41, 49.0]            # A1 F1 C2 G1
arps = [[220, 261.63, 329.63, 440], [174.61, 220, 261.63, 349.23], [261.63, 329.63, 392, 523.25], [196, 246.94, 293.66, 392]]
nbeats = int(total / beat) + 1
for b in range(nbeats):
    bar = (b // 4) % 4; at = b * beat
    if b >= 2:                                   # kick
        e = env(0.28, 0.07); k = np.arange(len(e)) / SR
        add(music, at, np.sin(2 * np.pi * (48 * k + 60 * 0.03 * (1 - np.exp(-k / 0.03)))) * e * 0.9)
    for h in range(2):                           # bass 8ths
        e = env(beat / 2, 0.11); k = np.arange(len(e)) / SR; f = roots[bar]
        saw = sum(np.sin(2 * np.pi * f * m * k) / m for m in range(1, 7))
        add(music, at + h * beat / 2, saw * e * 0.33)
    if b >= 8:
        for h in range(4):                       # 16th arp
            e = env(beat / 4, 0.05); k = np.arange(len(e)) / SR; f = arps[bar][(b * 4 + h) % 4]
            add(music, at + h * beat / 4, (np.sin(2 * np.pi * f * k) + 0.4 * np.sin(4 * np.pi * f * k)) * e * 0.12)
        e = env(0.05, 0.012)                     # off-beat hat
        add(music, at + beat / 2, rng.standard_normal(len(e)).astype(np.float32) * e * 0.10)
pad = sum(np.sin(2 * np.pi * f * tt) for f in (110, 164.81, 220.5)) * 0.035      # drone
music += pad.astype(np.float32)
fade = np.clip(tt / 1.0, 0, 1) * np.clip((total - tt) / 2.0, 0, 1)
# sidechain: follow the voice envelope and duck the bed
venv = np.abs(voice); win = int(0.12 * SR)
c = np.cumsum(np.insert(venv, 0, 0.0)); venv = np.concatenate([(c[win:] - c[:-win]) / win, np.zeros(win - 1)])
duck = 1 - 0.55 * np.clip(venv * 9, 0, 1)
mix = voice * 1.0 + music * fade * duck * 0.42
mix = np.tanh(mix * 1.15) * 0.92
with wave.open(f"{OUT}/audio.wav", "w") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes((mix * 32767).astype(np.int16).tobytes())
print(json.dumps({"total": round(total, 2), "scenes": [(round(s["start"], 2), round(s["end"], 2)) for s in scenes]}))
