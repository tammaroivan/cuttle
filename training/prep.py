"""Training lines for the name model -> work/train.jsonl.

  python training/prep.py [--no-fewnerd] [--no-gliner]

Real data: Gretel finance, Nemotron train split, issue threads and emails labelled by teacher.py,
README lines and source code (negatives). Synthetic: names in chat/notes/email/git formats,
name-like words used as words, and form roles. 12,000 Few-NERD sentences (CC BY-SA 4.0) teach people
versus products, places and organisations; --no-fewnerd leaves them out, and the model then misses more
plain names ("Arjun Mehta", "Daniel"): 297 of 335 test values against 304.

README lines in which GLiNER sees a person are dropped (they probably credit a real one); that needs
`pip install gliner`. --no-gliner skips the filter.

Held-out honesty: words the previous tagger got wrong in the test sets (Stripe, JWTs, Hover,
Grantor, Grantee, Creditor, Madam, Will, Grace, April, ...) are never used here.
"""
import ast, glob, json, os, random, re, sys
import pandas as pd

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
os.chdir(os.path.join(HERE, "work"))
rng = random.Random(11)
OUT = open("train.jsonl", "w")
counts = {}


def emit(source, text, spans):
    OUT.write(json.dumps({"text": text, "spans": spans}) + "\n")
    counts[source] = counts.get(source, 0) + 1
    # Some people type everything in lowercase: teach that a name stays a name.
    if any(s["label"] == "NAME" for s in spans) and not source.startswith("synthetic") and rng.random() < 0.12:
        OUT.write(json.dumps({"text": text.lower(), "spans": spans}) + "\n")
        counts["lowercased"] = counts.get("lowercased", 0) + 1


def lines(source, text, spans, keep_neg=0.33):
    for m in re.finditer(r"[^\n]+", text):
        a, b = m.span()
        if len(text[a:b].strip()) < 3 or b - a > 600:
            continue
        inside = [{"start": s["start"] - a, "end": s["end"] - a, "label": s["label"]}
                  for s in spans if s["start"] >= a and s["end"] <= b]
        if not inside and rng.random() > keep_neg:
            continue
        emit(source, text[a:b], inside)


# ------------------------------------------------------------------ real labelled data
G = {"name": "NAME", "first_name": "NAME", "last_name": "NAME", "street_address": "ADDRESS",
     "customer_id": "ID", "employee_id": "ID", "passport_number": "ID", "ssn": "ID",
     "driver_license_number": "ID", "user_name": "USER"}
N = {"first_name": "NAME", "last_name": "NAME", "street_address": "ADDRESS", "ssn": "ID", "tax_id": "ID",
     "certificate_license_number": "ID", "customer_id": "ID", "employee_id": "ID", "user_name": "USER"}

g = pd.read_parquet("data/gretel/en-train.parquet").sample(2000, random_state=11)
for _, r in g.iterrows():
    lines("gretel", r.generated_text, [dict(s, label=G[s["label"]]) for s in json.loads(r.pii_spans) if s["label"] in G])

nt = pd.read_parquet("data/nemotron/train.parquet")
first_names, last_names = set(), set()
for _, r in nt.sample(3000, random_state=11).iterrows():
    spans = ast.literal_eval(r.spans)
    for s in spans:
        v = r.text[s["start"]:s["end"]]
        if s["label"] == "first_name" and v.isalpha():
            first_names.add(v)
        if s["label"] == "last_name" and v.replace("-", "").replace("'", "").isalpha():
            last_names.add(v)
    lines("nemotron", r.text, [dict(s, label=N[s["label"]]) for s in spans if s["label"] in N])
first_names, last_names = sorted(first_names), sorted(last_names)

if "--no-fewnerd" not in sys.argv:
    f = pd.read_parquet("data/fewnerd/train.parquet")
    has_ent = f.ner_tags.map(lambda t: any(x != 0 for x in t))
    for _, r in f[has_ent].sample(12000, random_state=11).iterrows():
        text, spans = "", []
        for tok, tag in zip(r.tokens, r.ner_tags):
            if text and not (tok in {".", ",", ";", ":", "!", "?", ")", "'s", "%"} or text.endswith("(")):
                text += " "
            start = len(text)
            text += tok
            if tag == 7:   # person
                if spans and spans[-1]["end"] == start - 1:
                    spans[-1]["end"] = len(text)
                else:
                    spans.append({"start": start, "end": len(text), "label": "NAME"})
        emit("fewnerd", text, spans)

# ------------------------------------------------------------------ real negatives
CREDIT = re.compile(r"@|\bby\b|author|thank|contribut|maintain|copyright|©|created|founded|sponsor|backer|"
                    r"\bteam\b|twitter|linkedin|license|written|core|people|member|translat|special|"
                    r"\bceo\b|\bcto\b|founder|ama\b|interview|talk|podcast", re.I)


def clean_md(line):
    line = re.sub(r"<[^>]+>", " ", line)
    line = re.sub(r"!\[[^\]]*\]\([^)]*\)", " ", line)
    line = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", line)
    line = re.sub(r"https?://\S+", " ", line)
    return re.sub(r"\s+", " ", line).strip(" -*#>|")


readme_lines = []
for path in sorted(glob.glob("data/readmes/*.md")):
    if "cuttle" in path.lower():
        continue
    ls = []
    for raw in open(path, errors="ignore"):
        line = clean_md(raw)
        if len(line) < 12 or len(line) > 400 or CREDIT.search(line):
            continue
        if sum(c.isascii() for c in line) < 0.9 * len(line):
            continue
        ls.append(line)
    rng.shuffle(ls)
    readme_lines += ls[:60]

code_lines = []
stdlib = os.path.dirname(os.__file__)
for path in rng.sample(sorted(glob.glob(f"{stdlib}/*.py")), 80):
    ls = [l.rstrip() for l in open(path, errors="ignore")
          if 8 < len(l.strip()) < 200 and not CREDIT.search(l) and "Guido" not in l]
    rng.shuffle(ls)
    code_lines += ls[:40]
for path in sorted(glob.glob(f"{REPO}/Sources/**/*.swift", recursive=True)):
    if "NamesThatAreWords" in path:   # a list of names, not prose
        continue
    ls = [l.strip() for l in open(path, errors="ignore")
          if 10 < len(l.strip()) < 200 and not l.strip().startswith("@") and not CREDIT.search(l)]
    rng.shuffle(ls)
    code_lines += ls[:30]

# Drop README lines where GLiNER sees a person: they probably credit a real one.
if "--no-gliner" not in sys.argv:
    from gliner import GLiNER
    gl = GLiNER.from_pretrained("gravitee-io/gliner-pii-detection", load_onnx_model=True, onnx_model_file="model.quant.onnx")
    kept = [line for line in readme_lines if not gl.predict_entities(line, ["person"], threshold=0.4)]
    print(f"README lines: {len(readme_lines)} -> {len(kept)} after GLiNER person filter")
    readme_lines = kept
for l in readme_lines:
    emit("readme", l, [])
for l in code_lines:
    emit("code", l, [])

# ------------------------------------------------------------------ distilled: privacy-filter on GitHub + Enron
def merged(spans):
    out = []
    for e in sorted(spans, key=lambda e: e["start"]):
        if out and out[-1]["label"] == e["label"] and e["start"] - out[-1]["end"] <= 1:
            out[-1]["end"] = e["end"]; out[-1]["score"] = min(out[-1]["score"], e["score"])
        else:
            out.append(dict(e))
    return out

dropped = 0
for line in open("labelled-train.jsonl"):
    r = json.loads(line)
    text, spans = r["text"], merged(r["teacher"])
    for m in re.finditer(r"[^\n]+", text):
        a, b = m.span()
        if len(text[a:b].strip()) < 3 or b - a > 600:
            continue
        people = [e for e in spans if e["label"] == "private_person" and e["start"] < b and e["end"] > a]
        if any(e["score"] < 0.8 for e in people):
            dropped += 1          # the teacher isn't sure: don't teach a guess
            continue
        inside = []
        for e in people:
            s0, e0 = max(e["start"], a), min(e["end"], b)
            v = text[s0:e0]
            lead = len(v) - len(v.lstrip(" "))
            s0 += lead; v = v.strip()
            if v.startswith("@"):
                inside.append({"start": s0 + 1 - a, "end": e0 - a, "label": "USER"})
            else:
                inside.append({"start": s0 - a, "end": e0 - a, "label": "NAME"})
        if not inside and rng.random() > 0.4:
            continue
        emit("distilled-" + r["source"], text[a:b], inside)
print("dropped uncertain lines:", dropped)

# ------------------------------------------------------------------ synthetic
# Name-like words, none of them in the test sets.
WORD_NAMES = ["Hope", "June", "May", "Dawn", "Rich", "Pat", "Sunny", "Ray", "Jack", "Frank", "Art", "Chase",
              "Hunter", "Ivy", "Lily", "Summer", "Autumn", "Miles", "Drew", "Victor", "Sterling", "Penny",
              "Ruby", "Holly", "River", "Reed", "Wade", "Lance", "Mercy", "Chance", "Brook", "Amber", "Crystal",
              "Gene", "Earl", "Bob", "Sky", "Hazel", "Iris", "Willow", "Basil", "Forrest", "Skip", "Bud"]
WORD_USES = {
    "Hope": ["I hope this helps", "hope you're well", "we hope to ship it Friday"],
    "June": ["due in June", "the June release", "from June to August"],
    "May": ["you may need to restart", "this may take a while", "it may fail silently"],
    "Dawn": ["at dawn", "it dawned on me that"], "Rich": ["rich text editor", "a rich set of APIs"],
    "Pat": ["a personal access token (PAT)"], "Sunny": ["sunny with a high of 24"],
    "Ray": ["ray tracing", "an x-ray of the codebase"], "Jack": ["the headphone jack", "jack up the timeout"],
    "Frank": ["to be frank", "a frank discussion"], "Art": ["the art direction", "state of the art"],
    "Chase": ["chase the bug", "cut to the chase"], "Hunter": ["a bug hunter"],
    "Ivy": ["poison ivy"], "Summer": ["over the summer", "the summer sale"],
    "Autumn": ["autumn colours"], "Miles": ["miles per hour", "miles away"],
    "Drew": ["she drew a diagram", "drew attention to"], "Victor": ["the victor of the match"],
    "Penny": ["not a penny more"], "Ruby": ["written in Ruby", "Ruby on Rails app"],
    "Holly": ["holly and ivy"], "River": ["along the river"], "Reed": ["a reed instrument"],
    "Wade": ["wade through the logs"], "Lance": ["a lance corporal"], "Mercy": ["at the mercy of the API"],
    "Chance": ["there's a chance it breaks", "by chance"], "Brook": ["will not brook delay"],
    "Amber": ["the amber warning light"], "Crystal": ["crystal clear"], "Gene": ["gene expression data"],
    "Bob": ["bob your head"], "Sky": ["the sky is the limit"], "Hazel": ["hazel eyes"],
    "Iris": ["the iris of the eye"], "Willow": ["a willow tree"], "Basil": ["fresh basil"],
    "Skip": ["skip this step", "skip to content"], "Bud": ["nip it in the bud"],
    "Lily": ["a lily pad"], "Sterling": ["pounds sterling", "a sterling effort"], "Forrest": [],
    "Earl": ["the Earl Grey tea"],
}
ROLES = ["Lessor", "Lessee", "Buyer", "Seller", "Borrower", "Lender", "Licensor", "Licensee", "Landlord",
         "Tenant", "Employer", "Employee", "Contractor", "Client", "Vendor", "Purchaser", "Assignor",
         "Assignee", "Mortgagor", "Mortgagee", "Trustee", "Beneficiary", "Guarantor", "Debtor", "Applicant",
         "Claimant", "Plaintiff", "Defendant", "Insured", "Policyholder", "Patient", "Recipient", "Witness",
         "Executor", "Testator", "Owner", "Agent", "Principal", "Subscriber", "Participant", "Customer",
         "Supplier", "Consultant", "Developer", "Administrator", "Reviewer", "Approver", "Signatory"]
PRODUCTS = ["Notion", "Figma", "Slack", "Vercel", "Linear", "Jira", "Confluence", "Sentry", "Datadog",
            "Postgres", "Redis", "Kafka", "Docker", "Kubernetes", "Terraform", "Grafana", "Netlify", "Heroku",
            "Supabase", "Firebase", "Twilio", "Shopify", "Zapier", "Airtable", "Asana", "Trello", "Miro",
            "Loom", "Zoom", "Okta", "Auth0", "Cloudflare", "Fastly", "Braintree", "Plaid", "Segment",
            "Mixpanel", "Amplitude", "Intercom", "Zendesk", "HubSpot", "Salesforce", "Xcode", "Homebrew",
            "Raycast", "Alfred", "Obsidian", "Bear", "Things", "Tailscale", "Bitwarden", "Dropbox"]
UI_WORDS = ["Save", "Cancel", "Undo", "Redo", "Settings", "Preferences", "Open", "Close", "Delete", "Archive",
            "Share", "Export", "Import", "Refresh", "Sync", "Pin", "Mute", "Snooze", "Search", "Filter"]
ACRONYMS = ["APIs", "SDKs", "CLIs", "URLs", "UUIDs", "PRs", "OKRs", "KPIs", "SLAs", "ETAs", "PDFs", "CSVs",
            "CTAs", "VMs", "GPUs", "TLDs", "DNS", "OAuth", "SAML", "SSO", "CORS", "gRPC", "YAML", "TOML"]
TEAMS = ["#eng-platform", "#design", "#support", "#growth", "#infra", "#mobile"]


def person(lower=False, title=False, single=False, ambiguous=False):
    fn = rng.choice(WORD_NAMES) if ambiguous else rng.choice(first_names)
    name = fn if single else f"{fn} {rng.choice(last_names)}"
    if title:
        name = f"{rng.choice(['Dr', 'Dr.', 'Prof.', 'Mr', 'Ms', 'Mrs', 'Mx'])} {name}"
    return name.lower() if lower else name


def fill(template, **people):
    """Template with {a}, {b}... -> text and NAME spans."""
    text, spans, pos = "", [], 0
    for m in re.finditer(r"\{(\w+)\}", template):
        text += template[pos:m.start()]
        v = people[m.group(1)]
        if m.group(1).startswith("x"):     # non-name fillers
            text += v
        else:
            spans.append({"start": len(text), "end": len(text) + len(v), "label": "NAME"})
            text += v
        pos = m.end()
    return text + template[pos:], spans


POS = [
    "{a}  {xt}", "{a} {xt}\nCan you take a look at the failing build?", "@{s} can you review this?",
    "{a} joined {xc}", "{s}: ok, merging now", "{s}: sounds good, thanks {s2}!", "[{xt}] {a}: deploy is done",
    "Attendees: {a}, {b}, {c}", "Present: {a}, {b} (notes), {c}", "Action: {s} to follow up with legal",
    "- {s} will send the draft by Friday", "Owner: {a}", "Decision: {s} and {s2} agreed to defer the launch",
    "Hi {s},", "Hey {s} -", "Thanks,\n{a}", "Cheers, {s}", "Best regards,\n{t}", "Kind regards, {a}",
    "{a} | Senior Engineer", "Author: {a} <{xe}>", "Signed-off-by: {a} <{xe}>", "Co-authored-by: {a} <{xe}>",
    "# TODO({xu}): remove after migration", "Reviewed by {a} on {xd}", "Assigned to {a}",
    "{a} commented on your pull request", "{a} mentioned you in {xc}", "Meeting with {t} at 3pm",
    "Call {s} back about the invoice", "Please forward this to {a} in accounts.", "cc: {a}, {b}",
    "From: {a}\nTo: {b}\nSubject: Q3 numbers", "Customer: {a}", "Patient name: {a}", "Contact person: {a}",
    "{a},{xe},{xd}", "{lo} reported the issue", "spoke to {lo} yesterday", "Interviewer: {t}",
    "Referee: {t}, Head of Data", "{w} said the build is green", "Ask {w} about the budget", "{w} {xt}",
    "Thanks {w}!", "@{w} the deploy failed again", "Dear {t},", "{a} (on leave until {xd})",
    "Emergency contact: {a}, {xp}", "{s} is out sick today, {s2} is covering", "Ping {s} if it breaks",
]
NEG = [
    "{xw}", "{xw}, so let me know.", "I think {xw}.", "Note: {xw}.",
    "The {xr} shall pay the deposit within 14 days.", "{xr}: ____________________", "Signature of {xr}",
    "The {xr} agrees to indemnify the {xr2}.", "{xr} Name: ________ Date: ________", "Name of {xr}:",
    "This agreement is between the {xr} and the {xr2}.", "{xr} signature", "{xr} details",
    "We moved the docs from {xpr} to {xpr2}.", "Errors are reported to {xpr}.", "Log in to {xpr} with SSO.",
    "Export the board from {xpr} as CSV.", "{xpr} webhook failed with 502", "Connect {xpr} and {xpr2}",
    "Click {xui} to keep your changes.", "{xui} | {xui2} | {xui3}", "Press {xui} or hit Escape.",
    "Validate the {xa} before storing them.", "Rotate the {xa} every 90 days.", "{xa} and {xa2} are cached.",
    "Dear Sir,", "To whom it may concern,", "Dear Customer,", "Hi team,", "Hello everyone,",
    "Thanks everyone!", "Best regards,\nThe Support Team", "Posted in {xc}", "Moved to {xc}",
]


def fillers():
    return dict(
        xt=rng.choice(["10:42 AM", "9:05", "Yesterday at 4:12 PM", "14:30", "Mon 08:00"]),
        xc=rng.choice(TEAMS), xe=f"{rng.choice(['dev', 'hello', 'j.doe', 'ops'])}@example.com",
        xd=rng.choice(["12 March", "2024-05-01", "Friday", "next week"]),
        xu=rng.choice(["jsmith", "akim", "dlee", "mrossi"]), xp="+1 555 0100",
        xw=(lambda u: u[0].upper() + u[1:] if rng.random() < 0.5 else u)(rng.choice([u for v in WORD_USES.values() for u in v])),
        xr=rng.choice(ROLES), xr2=rng.choice(ROLES), xpr=rng.choice(PRODUCTS), xpr2=rng.choice(PRODUCTS),
        xui=rng.choice(UI_WORDS), xui2=rng.choice(UI_WORDS), xui3=rng.choice(UI_WORDS),
        xa=rng.choice(ACRONYMS), xa2=rng.choice(ACRONYMS),
    )


for _ in range(6000):
    people = dict(a=person(), b=person(), c=person(), s=person(single=True), s2=person(single=True),
                  t=person(title=True), lo=person(lower=True, single=rng.random() < 0.3),
                  w=person(single=rng.random() < 0.6, ambiguous=True))
    emit("synthetic+", *fill(rng.choice(POS), **people, **fillers()))
for _ in range(4000):
    t = rng.choice(NEG)
    emit("synthetic-", *fill(t, **fillers()))

print(counts, f"{len(first_names)} first names, {len(last_names)} last names")
