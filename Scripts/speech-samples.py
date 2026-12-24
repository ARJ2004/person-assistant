"""Fetches short samples of open speech for scoring, and makes calls of them. Nothing of it is kept in the repository.

usage: speech-samples.py <folder> [a|b]

The samples are split in two halves with different speakers: "a" to choose settings with, "b" to confirm them with.
Only Python's own library is needed.
"""
import csv, io, json, random, re, struct, sys, tarfile, time, urllib.parse, urllib.request, wave
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SERVER = "https://datasets-server.huggingface.co"
FLEURS = "https://huggingface.co/datasets/google/fleurs/resolve/main/data/hi_in"

# What is used, from whom, and under which licence.
SOURCES = {
    "edacc": "EdAcc, Indian English speakers, conversations over video calls. CC BY-SA 4.0. huggingface.co/datasets/edinburghcstr/edacc",
    "mucs": "MUCS 2021 Hindi-English test set (OpenSLR 104), spoken tutorials. CC BY-SA 4.0. Read from huggingface.co/datasets/dianavdavidson/MUCS-Hinglish",
    "fleurs": "FLEURS Hindi test set, read aloud. CC BY 4.0. huggingface.co/datasets/google/fleurs",
}


def get(url, tries=6):
    for attempt in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "speech-samples"}), timeout=120) as answer:
                return answer.read()
        except OSError as problem:
            if attempt == tries - 1: raise
            print(f"again after {problem}", file=sys.stderr)
            time.sleep(3 * 2 ** attempt)


def rows(dataset, split, where=None, offset=0, length=100, config="default"):
    question = {"dataset": dataset, "config": config, "split": split, "offset": offset, "length": length}
    if where: question["where"] = where
    answer = json.loads(get(f"{SERVER}/{'filter' if where else 'rows'}?{urllib.parse.urlencode(question)}"))
    return [entry["row"] for entry in answer["rows"]]


def sound(data):
    """16 kHz samples as whole numbers, from a WAV file."""
    with wave.open(io.BytesIO(data)) as file:
        if file.getsampwidth() != 2: raise ValueError(f"{file.getsampwidth() * 8} bits")
        samples = struct.unpack(f"<{file.getnframes() * file.getnchannels()}h", file.readframes(file.getnframes()))
        samples, rate = samples[::file.getnchannels()], file.getframerate()
    if rate == 16_000: return list(samples)
    if rate % 16_000 == 0:
        step = rate // 16_000
        return [sum(samples[i:i + step]) // step for i in range(0, len(samples) - step + 1, step)]
    raise ValueError(f"{rate} Hz")


def english(half):
    """Whole passages of a conversation, in order, because short answers and restarts are part of a call."""
    found = []
    for split in ("validation", "test"):
        page = 0
        while page < 40:
            batch = rows("edinburghcstr/edacc", split, "\"accent\"='Indian English'", page * 100)
            found += [(split, row) for row in batch]
            if len(batch) < 100: break
            page += 1
    talks = {}
    for split, row in found:
        talks.setdefault(row["speaker"].rsplit("-", 1)[0], []).append(row)
    names = sorted(talks)
    print("conversations", {name: len(talks[name]) for name in names})
    chosen = [name for i, name in enumerate(names) if i % 2 == (half == "b")]
    result = []
    for name in chosen:
        # The start of each has the participants reading their numbers.
        lines = [r for r in talks[name][12:] if "IGNORE_TIME" not in r["text"] and "<FOREIGN" not in r["text"]]
        want = 480 // len(chosen)
        taken, words = [], 0
        for row in lines:
            taken.append(row)
            words += len(row["text"].split())
            if words >= want * 2.3: break
        result += [("edacc", row["speaker"], row["text"], row["audio"][0]["src"]) for row in taken]
    return result


def mixed(half):
    """Runs of sentences from many tutorials, so no speaker weighs too much."""
    result, seen = [], set()
    offsets = range(20 if half == "a" else 120, 3_100, 200)
    with ThreadPoolExecutor(4) as pool:
        for batch in pool.map(lambda offset: rows("dianavdavidson/MUCS-Hinglish", "test", offset=offset, length=5), offsets):
            for row in batch:
                if row["transcript"] in seen: continue
                seen.add(row["transcript"])
                result.append(("mucs", row["speaker_id"], row["transcript"], row["audio"][0]["src"]))
    return result


def hindi(half, count=30):
    table = csv.reader(io.StringIO(get(f"{FLEURS}/test.tsv").decode()), delimiter="\t", quoting=csv.QUOTE_NONE)
    wanted, seen = {}, set()
    for line in table:
        # Each sentence was read by up to three people. One is enough.
        if line[0] in seen or int(line[0]) % 2 != (half == "b"): continue
        seen.add(line[0])
        wanted[line[1]] = line[2]
    names = random.Random(7).sample(sorted(wanted), count)
    result = []
    with tarfile.open(fileobj=io.BytesIO(get(f"{FLEURS}/audio/test.tar.gz"))) as archive:
        for member in archive:
            name = Path(member.name).name
            if name in names: result.append(("fleurs", name, wanted[name], archive.extractfile(member).read()))
    return result


def level(samples):
    loud = sorted(abs(s) for s in samples)
    return max(1, loud[int(len(loud) * 0.95)])


def call(name, clips, folder, seed):
    """Puts clips one after the other as in a call: other pauses, other levels, a quiet room behind it."""
    draw = random.Random(seed)
    audio, lines = [], []
    volumes = {}
    pause = lambda seconds: [draw.randint(-12, 12) for _ in range(int(seconds * 16_000))]
    audio += pause(1)
    for clip in clips:
        # From someone close to the microphone to someone far from it. 95 % of the samples stay under this.
        volume = volumes.setdefault(clip["speaker"], draw.choice([1_200, 2_500, 4_500, 7_000]))
        factor = volume / level(clip["samples"])
        start = len(audio) / 16_000
        audio += [max(-32_000, min(32_000, int(s * factor) + draw.randint(-12, 12))) for s in clip["samples"]]
        lines.append({"start": round(start, 2), "end": round(len(audio) / 16_000, 2), "set": clip["set"], "text": clip["text"]})
        audio += pause(draw.choice([0.1, 0.3, 0.5, 0.8, 1.2, 2.0, 3.0]))
    with wave.open(str(folder / f"{name}.wav"), "wb") as file:
        file.setnchannels(1); file.setsampwidth(2); file.setframerate(16_000)
        file.writeframes(struct.pack(f"<{len(audio)}h", *audio))
    minutes = len(audio) / 16_000 / 60
    print(f"{name}: {minutes:.1f} minutes, {len(lines)} clips, {len(volumes)} speakers")
    return {"name": name, "file": f"{name}.wav", "lines": lines}


def words_to_expect(calls, seed):
    """Names and terms that are said, and as many that nobody says, as a project's list would hold."""
    said = re.findall(r"[A-Za-z]{5,}", " ".join(line["text"] for c in calls for line in c["lines"]))
    count = {}
    for word in said: count[word.lower()] = count.get(word.lower(), 0) + 1
    rare = sorted(w for w, n in count.items() if n <= 3 and len(w) >= 7)
    said = random.Random(seed).sample(rare, min(12, len(rare)))
    never = [w for w in ["Orders Portal", "HR App", "challan", "inward", "TDS", "gunny bag", "GSTIN", "Kaveri", "Ishaan", "mandi", "indent", "ledger"]
             if w.lower() not in count]
    return {"said": said, "never": never}


def main():
    folder, half = Path(sys.argv[1]), (sys.argv[2:] or ["a"])[0]
    folder.mkdir(parents=True, exist_ok=True)
    pools = {}
    for name, found in (("english", english(half)), ("mixed", mixed(half)), ("hindi", hindi(half))):
        with ThreadPoolExecutor(6) as pool:
            data = list(pool.map(lambda c: c[3] if isinstance(c[3], bytes) else get(c[3]), found))
        clips = [{"set": c[0], "speaker": c[1], "text": c[2], "samples": sound(d)} for c, d in zip(found, data)]
        pools[name] = [c for c in clips if len(c["samples"]) > 4_000]
    draw = random.Random(3)
    # A stand-up: mostly English, some of it mixed, a little pure Hindi, in turns of a few sentences.
    turns, left = [], {name: list(clips) for name, clips in pools.items()}
    for name in draw.sample(["english"] * 9 + ["mixed"] * 6 + ["hindi"] * 3, 18):
        size = {"english": 6, "mixed": 3, "hindi": 2}[name]
        turns += left[name][:size]
        left[name] = left[name][size:]
    calls = [call("english", pools["english"][:70], folder, 1), call("mixed", pools["mixed"][:45], folder, 2),
             call("hindi", pools["hindi"][:24], folder, 3), call("meeting", turns, folder, 4)]
    for one in calls: one["words"] = words_to_expect([one], 5)
    (folder / "samples.json").write_text(json.dumps({"half": half, "sources": SOURCES, "calls": calls}, ensure_ascii=False, indent=1))
    print("\n".join(SOURCES.values()))


main()
