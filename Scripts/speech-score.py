"""Compares what models heard with what was said, and prints word errors in percent.

usage: speech-score.py <samples.json> <results.jsonl>...

English is compared word by word. Hindi may come in either script, so both sides are first written in English letters
by a simple scheme and words that sound nearly alike count as the same. That's rough: a wrong ending can pass, and a
right word in an unusual spelling can fail. The letter rate next to it has no such tolerance. Compare models with
these numbers, not with those of other publications.
"""
import json, re, sys, unicodedata
from collections import defaultdict

VOWELS = dict(zip("अआइईउऊऋएऐओऔऍऑ", "a aa i ee u oo ri e ai o au e o".split()))
SIGNS = dict(zip("ािीुूृेैोौॅॉ", "aa i ee u oo ri e ai o au e o".split()))
LETTERS = dict(zip("कखगघङचछजझञटठडढणतथदधनपफबभमयरलवशषसहळ",
                   "k kh g gh n ch chh j jh n t th d dh n t th d dh n p ph b bh m y r l v sh sh s h l".split()))
ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
TENS = "zero ten twenty thirty forty fifty sixty seventy eighty ninety".split()
FILLERS = {"uh", "um", "hmm", "mm", "mhm", "ah", "er", "erm", "eh", "huh", "uhm", "oh", "hm", "mmm", "uhhuh"}
SAME = {"okay": "ok", "gonna": "going to", "wanna": "want to", "cannot": "can not", "yep": "yeah", "alright": "all right", "'cause": "because", "cause": "because",
        "i'm": "i am", "it's": "it is", "that's": "that is", "don't": "do not", "didn't": "did not", "can't": "can not", "i've": "i have", "you're": "you are",
        "they're": "they are", "we're": "we are", "isn't": "is not", "wasn't": "was not", "doesn't": "does not", "won't": "will not", "i'll": "i will", "i'd": "i would",
        "there's": "there is", "what's": "what is", "he's": "he is", "she's": "she is", "we've": "we have", "wouldn't": "would not", "haven't": "have not", "you've": "you have",
        "let's": "let us", "they've": "they have", "you'll": "you will", "we'll": "we will", "aren't": "are not", "couldn't": "could not"}


def english_letters(text):
    """Devanagari in English letters, without the silent a at the end of a word."""
    result = []
    for word in re.split(r"(\s+)", unicodedata.normalize("NFD", text)):
        out, silent = "", False
        for sign in word:
            if sign in LETTERS:
                out += ("a" if silent else "") + LETTERS[sign]
                silent = True
            elif sign in SIGNS: out, silent = out + SIGNS[sign], False
            elif sign in VOWELS: out, silent = out + ("a" if silent else "") + VOWELS[sign], False
            elif sign == "्": silent = False
            elif sign in "ंँ": out, silent = out + ("a" if silent else "") + "n", False
            # The dot under a letter: ph becomes f, j becomes z. The one under d is written as r or d, so it stays d.
            elif sign == "़": out = re.sub(r"(dh|d|ph|j)$", lambda end: {"dh": "dh", "d": "d", "ph": "f", "j": "z"}[end.group()], out)
            elif "०" <= sign <= "९": out, silent = out + str(ord(sign) - ord("०")), False
            else: out, silent = out + ("a" if silent and not sign.isascii() else "") + sign, False
        result.append(out)
    return "".join(result)


def number(match):
    digits = int(match.group())
    if len(match.group()) > 4: return " ".join(ONES[int(d)] for d in match.group())
    words = []
    if digits >= 1_000: words += [ONES[digits // 1_000], "thousand"]
    if digits % 1_000 >= 100: words += [ONES[digits % 1_000 // 100], "hundred"]
    rest = digits % 100
    if rest >= 20: words += [TENS[rest // 10]] + ([ONES[rest % 10]] if rest % 10 else [])
    elif rest or not words: words.append(ONES[rest])
    return " " + " ".join(words) + " "


def words(text):
    text = re.sub(r"<[^>]*>|\[[^\]]*\]", " ", text.lower().replace("’", "'"))
    text = english_letters(text)
    text = re.sub(r"\d+", number, text)
    result = []
    for word in re.findall(r"[^\W_]+(?:'[^\W_]+)?", text):
        if word in FILLERS: continue
        for part in SAME.get(word, word).split(): result.append(part)
    return result


def sound(word):
    """The same for the many ways to spell a Hindi word in English letters."""
    word = word.replace("'", "")
    for old, new in [("chh", "ch"), ("ph", "f"), ("ksh", "x"), ("ck", "k"), ("q", "k"), ("w", "v"), ("z", "j"), ("aa", "a"), ("ee", "i"), ("oo", "u"), ("ei", "e"),
                     ("ai", "e"), ("ou", "au"), ("iy", "i")]:
        word = word.replace(old, new)
    word = re.sub(r"(.)\1+", r"\1", word)
    word = re.sub(r"([bcdgjkpt])h", r"\1", word)
    word = re.sub(r"(?<=[aeiou])n$", "", word)
    word = re.sub(r"n(?=[bcdfgjkpstv])", "", word)
    return re.sub(r"(?<=.)y$", "i", word)


def distance(one, other):
    row = list(range(len(other) + 1))
    for i, a in enumerate(one, 1):
        before, row[0] = row[0], i
        for j, b in enumerate(other, 1):
            before, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, before + (a != b))
    return row[-1]


KNOWN = {}
def alike(one, other, loose):
    if one == other: return True
    if not loose: return False
    key = (one, other)
    if key not in KNOWN:
        a, b = sound(one), sound(other)
        longest = max(len(a), len(b))
        KNOWN[key] = a == b or (longest >= 4 and distance(a, b) <= (1 if longest < 7 else 2))
    return KNOWN[key]


def align(said, heard, loose):
    """For each word that was said, the word heard for it or None, and the words that nobody said, by the word before them."""
    table = [list(range(len(heard) + 1))]
    for i, a in enumerate(said, 1):
        above, row = table[-1], [i]
        for j, b in enumerate(heard, 1):
            row.append(min(above[j] + 1, row[-1] + 1, above[j - 1] + (0 if alike(a, b, loose) else 1)))
        table.append(row)
    pairs, i, j = [], len(said), len(heard)
    while i or j:
        if i and j and table[i][j] == table[i - 1][j - 1] + (0 if alike(said[i - 1], heard[j - 1], loose) else 1):
            i, j = i - 1, j - 1
            pairs.append((i, j))
        elif i and table[i][j] == table[i - 1][j] + 1:
            i -= 1
            pairs.append((i, None))
        else:
            j -= 1
            pairs.append((None, j))
    return pairs[::-1]


def errors(call, text):
    """Wrong, missing and made-up words for each kind of speech in a call, and how many were said."""
    said = [(word, line["set"]) for line in call["lines"] for word in words(line["text"])]
    heard = words(text)
    count, last = defaultdict(lambda: [0, 0, 0, 0]), said[0][1]
    # English lines of a call must not get the tolerance meant for Hindi, so an English word has to match exactly.
    pairs = align([w for w, _ in said], heard, True)
    for i, j in pairs:
        if i is None: count[last][2] += 1; continue
        word, last = said[i]
        count[last][3] += 1
        if j is None: count[last][1] += 1
        elif not alike(word, heard[j], last in ("mucs", "fleurs")): count[last][0] += 1
    return count


def letter_rate(call, text):
    said = " ".join(sound(w) for line in call["lines"] for w in words(line["text"]))
    return distance(said, " ".join(sound(w) for w in words(text))) / max(1, len(said))


NAMES = {"edacc": "English talk", "voices": "English read", "mucs": "Mixed", "fleurs": "Hindi"}


def report(samples, texts, parts):
    """texts: {setup: {call: text}}, parts: {(setup, call): from and until which second it was heard}"""
    whole = {call["name"]: call for call in samples["calls"]}
    print(f"{'setup':52} {'call':8} " + " ".join(f"{name:>12}" for name in NAMES.values()) + f" {'all words':>12} {'missing':>8} {'made up':>8} {'letters':>8}")
    for setup, heard in texts.items():
        for name, text in heard.items():
            first, last = parts[setup, name]
            calls = {name: {"lines": [line for line in whole[name]["lines"] if first < (line["start"] + line["end"]) / 2 < last]}}
            count = errors(calls[name], text)
            total = [sum(c[k] for c in count.values()) for k in range(4)]
            cells = [f"{100 * sum(count[k][:3]) / count[k][3]:12.1f}" if k in count else " " * 12 for k in NAMES]
            print(f"{setup:52} {name:8} {' '.join(cells)} {100 * sum(total[:3]) / total[3]:12.1f} {100 * total[1] / total[3]:8.1f} {100 * total[2] / total[3]:8.1f} "
                  + (f"{100 * letter_rate(calls[name], text):8.1f}" if name != "english" and total[3] < 1_600 else ""))


def main():
    samples = json.load(open(sys.argv[1]))
    texts, seconds, parts = {}, defaultdict(float), {}
    for path in sys.argv[2:]:
        for line in open(path):
            row = json.loads(line)
            setup = f"{row['model']} {row['pass']}"
            text = " ".join(part["text"] for part in row["lines"])
            heard = texts.setdefault(setup, {})
            heard[row["call"]] = heard.get(row["call"], "") + " " + text
            seconds[setup] += row["seconds"]
            parts[setup, row["call"]] = row["from"], row["until"]
    report(samples, texts, parts)
    for setup, time in seconds.items(): print(f"{setup:52} {time:6.0f} s of work")


if __name__ == "__main__": main()
