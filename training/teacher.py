"""Label real informal text with openai/privacy-filter (the teacher) for the small tagger (the student).

  python training/teacher.py collect     -> work/unlabelled-{train,test}.jsonl
  python training/teacher.py label work/unlabelled-train.jsonl work/labelled-train.jsonl [limit]

Labelling runs openai/privacy-filter (Apache 2.0) through transformers on the GPU (MPS): about 18,000
chunks take several hours. It resumes where it stopped.

Sources: GitHub issue/comment bodies (repos split train/test by a hash of the name, so test text
never comes from a training repo) and Enron emails.
"""
import glob, hashlib, json, os, random, re, sys, time

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "work"))

rng = random.Random(23)
TEACHER = {"private_person": "NAME", "private_address": "ADDRESS", "account_number": "ID"}


def is_test_repo(name):
    return int(hashlib.sha1(name.encode()).hexdigest(), 16) % 5 == 0


def clean_github(body):
    body = re.sub(r"<!--.*?-->", "", body or "", flags=re.S)          # issue-template comments
    body = re.sub(r"!\[[^\]]*\]\([^)]*\)", "", body)                    # images
    body = re.sub(r"<img[^>]*>", "", body)
    body = re.sub(r"\n{3,}", "\n\n", body)
    return body.strip()


def chunks(text, limit=1200):
    """Paragraph groups of at most ~limit chars: enough context for the teacher, short enough to be fast."""
    out, cur = [], ""
    for para in re.split(r"(\n\n+)", text):
        if len(cur) + len(para) > limit and cur.strip():
            out.append(cur)
            cur = ""
        cur += para
    if cur.strip():
        out.append(cur)
    return [c[:limit * 2] for c in out]


def collect():
    train, test = [], []
    for f in sorted(glob.glob("data/github/raw/*.json")):
        repo = os.path.basename(f).split(".")[0]
        try:
            items = json.load(open(f))
            if not isinstance(items, list):
                continue
        except Exception:
            continue
        for it in items:
            if it.get("type") == "Bot" or (it.get("user") or "").endswith("[bot]"):
                continue
            body = clean_github(it.get("body"))
            if len(body) < 40:
                continue
            text = (it.get("title") + "\n\n" + body) if it.get("title") else body
            for c in chunks(text):
                if sum(ch.isascii() for ch in c) < 0.97 * len(c):    # English only
                    continue
                (test if is_test_repo(repo) else train).append({"source": "github", "repo": repo, "text": c})
    import pandas as pd
    df = pd.read_parquet("data/enron/train-0.parquet")
    col = "body" if "body" in df.columns else df.columns[-1]
    df = df.sample(min(len(df), 12000), random_state=23)
    for i, (_, r) in enumerate(df.iterrows()):
        head = ""
        for k in ("from", "to", "subject"):
            v = r[k] if isinstance(r[k], str) else ""
            v = re.sub(r"[\[\]']", "", v).strip(", ")
            if v:
                head += f"{k.capitalize()}: {v}\n"
        body = str(r[col])
        body = re.split(r"\n-+ ?(Original Message|Forwarded by)", body)[0]   # quoted history repeats
        text = (head + "\n" + body).strip()
        if len(text) < 60:
            continue
        for c in chunks(text):
            # Split by mailbox, so the same people never appear in both.
            (test if is_test_repo(str(r["file_name"]).split("/")[0]) else train).append({"source": "enron", "text": c})
    rng.shuffle(train)
    rng.shuffle(test)
    for name, rows in (("train", train), ("test", test)):
        with open(f"unlabelled-{name}.jsonl", "w") as fh:
            for r in rows:
                fh.write(json.dumps(r) + "\n")
        print(name, len(rows), {s: sum(r["source"] == s for r in rows) for s in ("github", "enron")})


def label(inp, out, limit=None):
    from transformers import pipeline
    nlp = pipeline("token-classification", model="openai/privacy-filter", aggregation_strategy="simple",
                   device="mps")
    rows = [json.loads(l) for l in open(inp)][: int(limit) if limit else None]
    done = set()
    if os.path.exists(out):
        done = {json.loads(l)["text"] for l in open(out)}
    rows = [r for r in rows if r["text"] not in done]
    rows.sort(key=lambda r: len(r["text"]))     # similar lengths per batch: little padding
    fh = open(out, "a")
    t0 = time.time()
    batch = 16
    for i in range(0, len(rows), batch):
        part = rows[i:i + batch]
        preds = nlp([r["text"] for r in part], batch_size=batch)
        for r, p in zip(part, preds):
            r["teacher"] = [{"start": e["start"], "end": e["end"], "label": e["entity_group"],
                             "score": round(float(e["score"]), 3)} for e in p]
            fh.write(json.dumps(r) + "\n")
        fh.flush()
        if (i // batch) % 20 == 0:
            n = i + len(part)
            rate = n / (time.time() - t0)
            print(f"{n}/{len(rows)}  {rate:.1f}/s  eta {(len(rows) - n) / max(rate, 1e-6) / 60:.0f} min", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "collect":
        collect()
    else:
        label(*[os.path.basename(a) if a.startswith("work/") else a for a in sys.argv[2:]])
