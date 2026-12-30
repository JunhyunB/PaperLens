"""Reads the lines of a summary video aloud with a text-to-speech model on this Mac (MLX). Started by Narrator.swift.

stdin: one JSON object {model, revision, voice?, language?, temperature?, tokensPerSecond?, syllables?, slack?, tempo, mark, out, lines: [{id, text, takes: [0, 1, ...]}]}.
stdout: one JSON object per line: download {done, total}, ready, line {id, take, seconds, pace}, end, error {text}.
Every take is written to <out>/<id>.<take>.wav (24 kHz, mono). Nothing is sent anywhere; only the model is downloaded, once.
"""
import json
import math
import os
import sys
import threading
import time
import wave
from pathlib import Path

# Libraries print to stdout, too: keep the real one for our own lines.
channel = os.fdopen(os.dup(1), "w", encoding="utf-8", buffering=1)
os.dup2(2, 1)


def say(event, **fields):
    channel.write(json.dumps({"event": event, **fields}, ensure_ascii=False) + "\n")
    channel.flush()


def fetch(model, revision, mark):
    """Folder of the model. Downloads what is missing from the Hugging Face cache.
    `mark` is written when everything is there, so an interrupted download is finished next time and no network is needed afterwards."""
    from huggingface_hub import HfApi, snapshot_download
    from huggingface_hub.constants import HF_HUB_CACHE
    if Path(mark).exists():
        try:
            return snapshot_download(model, revision=revision, local_files_only=True)
        except Exception:
            pass
    try:
        total = sum(f.size or 0 for f in HfApi().model_info(model, revision=revision, files_metadata=True).siblings)
    except Exception:
        # No network: what is in the cache has to do.
        return snapshot_download(model, revision=revision, local_files_only=True)
    blobs = Path(HF_HUB_CACHE) / ("models--" + model.replace("/", "--")) / "blobs"
    done = threading.Event()

    def watch():
        while not done.wait(1):
            here = sum(f.stat().st_size for f in blobs.glob("*") if f.is_file()) if blobs.exists() else 0
            say("download", done=min(here, total), total=total)

    threading.Thread(target=watch, daemon=True).start()
    try:
        folder = snapshot_download(model, revision=revision)
    finally:
        done.set()
    Path(mark).parent.mkdir(parents=True, exist_ok=True)
    Path(mark).write_text(revision or "")
    return folder


def loudness(a, rate):
    """Level of each 10 ms in dB."""
    import numpy as np
    hop, win = rate // 100, rate // 50
    n = max(1, (len(a) - win) // hop + 1)
    at = np.minimum(np.arange(win)[None] + hop * np.arange(n)[:, None], len(a) - 1)
    return 20 * np.log10(np.sqrt((a[at] ** 2).mean(1)) + 1e-7), hop


def tidy(a, rate, longest=0.42, keep=0.30):
    """No silence at the ends, no pause longer than a breath, and every line equally loud."""
    import numpy as np
    db, hop = loudness(a, rate)
    voiced = np.flatnonzero(db > db.max() - 38)
    a = a[max(0, voiced[0] * hop - rate // 25):min(len(a), voiced[-1] * hop + rate // 8)]
    db, hop = loudness(a, rate)
    quiet, out, last, i = db < db.max() - 38, [], 0, 0
    while i < len(quiet):
        j = i
        while j < len(quiet) and quiet[j]:
            j += 1
        if (j - i) * hop > longest * rate:
            cut, middle = (j - i) * hop - int(keep * rate), (i + j) // 2 * hop
            out.append(a[last:middle - cut // 2])
            last = middle + (cut - cut // 2)
        i = max(j, i + 1)
    out.append(a[last:])
    a = np.concatenate(out)
    edge = rate // 125
    a[:edge] *= np.linspace(0, 1, edge)
    a[-edge:] *= np.linspace(1, 0, edge)
    db, _ = loudness(a, rate)
    loud = 10 ** (db[db > db.max() - 25] / 20)
    a = a * (10 ** (-19 / 20) / np.sqrt((loud ** 2).mean()))
    return a * min(1.0, 0.92 / abs(a).max())


def faster(a, rate, tempo):
    """The same voice at another pace: overlapping pieces, each moved to where it continues the last one best (WSOLA)."""
    import numpy as np
    if abs(tempo - 1) < 0.005:
        return a
    size, reach = rate * 40 // 1000, rate * 10 // 1000
    half = size // 2
    window = np.hanning(size + 1)[:size]
    count = int(len(a) / tempo / half) + 1
    padded = np.concatenate([np.zeros(reach), a, np.zeros(size + 2 * reach + int(half * tempo) + 1)])
    out = np.zeros(count * half + size)
    at = reach
    for k in range(count):
        want = int(k * half * tempo) + reach
        if k:
            follow = padded[at + half:at + half + size]
            region = padded[want - reach:want + reach + size]
            if len(region) < size + 1 or len(follow) < size:
                break
            score = np.correlate(region, follow, "valid")
            energy = np.sqrt(np.convolve(region ** 2, np.ones(size), "valid")) + 1e-6
            at = want - reach + int(np.argmax(score / energy))
        else:
            at = want
        out[k * half:k * half + size] += padded[at:at + size] * window
    return out[:int(len(a) / tempo)]


def syllables(text):
    return sum("가" <= c <= "힣" for c in text)


def main():
    job = json.load(sys.stdin)
    folder = fetch(job["model"], job.get("revision"), job["mark"])
    os.environ["HF_HUB_OFFLINE"] = "1"
    import mlx.core as mx
    import numpy as np
    from mlx_audio.tts.utils import load_model
    voice = load_model(Path(folder))
    native, rate = voice.sample_rate, 24000
    out = Path(job["out"])
    out.mkdir(parents=True, exist_ok=True)
    say("ready")
    for line in job["lines"]:
        n = max(1, syllables(line["text"]))
        for take in line.get("takes") or [0]:
            mx.random.seed(1000 * take + 7)
            # How each model is called comes with the job (Narrator.swift): they differ in names and units.
            call = {"text": line["text"]}
            for key, name in (("voice", "voice"), ("language", "lang_code"), ("temperature", "temperature")):
                if job.get(key) is not None:
                    call[name] = job[key]
            if job.get("tokensPerSecond"):
                # A line that does not end by itself is cut off here and caught by its pace. Some models go on with invented
                # words after a short line, so for them the limit is close to the time the line needs.
                call["max_tokens"] = int(job["tokensPerSecond"] * (n / (job.get("syllables") or 2.2) + job.get("slack", 4)))
            sound = np.concatenate([np.asarray(r.audio, dtype=np.float64).reshape(-1) for r in voice.generate(**call)])
            if native != rate:
                from scipy.signal import resample_poly
                common = math.gcd(rate, native)
                sound = resample_poly(sound, rate // common, native // common)
            sound = faster(tidy(sound, rate), rate, job.get("tempo", 1.0))
            with wave.open(str(out / f"{line['id']}.{take}.wav"), "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(rate)
                w.writeframes((np.clip(sound, -1, 1) * 32767).astype("<i2").tobytes())
            seconds = len(sound) / rate
            say("line", id=line["id"], take=take, seconds=round(seconds, 4), pace=round(n / seconds, 2))
    say("end")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        say("error", text=f"{type(e).__name__}: {e}")
        raise
