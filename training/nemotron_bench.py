"""Nemotron-PII test split -> cuttle-bench samples in work/nemotron (a seeded sample of 200 documents).

  python training/nemotron_bench.py && swift run cuttle-bench --strict training/work/nemotron
"""
import ast, os, sys
import pandas as pd

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "work"))

KIND = {
    "first_name": "NAME", "last_name": "NAME", "email": "EMAIL", "phone_number": "PHONE", "fax_number": "PHONE",
    "street_address": "ADDRESS", "postcode": "ADDRESS", "date_of_birth": "DOB", "ssn": "ID", "tax_id": "ID",
    "certificate_license_number": "ID", "credit_debit_card": "CARD", "cvv": "CARD", "ipv4": "IP", "ipv6": "IP",
    "user_name": "USER", "customer_id": "USER", "employee_id": "USER",
    "password": "SECRET", "api_key": "SECRET", "http_cookie": "SECRET", "pin": "SECRET",
}

n = int(sys.argv[1]) if len(sys.argv) > 1 else 200
out = "nemotron"
os.makedirs(out, exist_ok=True)
for f in os.listdir(out):
    os.remove(os.path.join(out, f))
df = pd.read_parquet("data/nemotron/test.parquet")
parts = [df[(df.document_format == fmt) & (df.locale == loc)].sample(n // 4, random_state=7)
         for fmt in ("structured", "unstructured") for loc in ("us", "intl")]
written = 0
for _, row in pd.concat(parts).iterrows():
    text, spans = row.text, sorted(ast.literal_eval(row.spans), key=lambda s: s["start"])
    if "{{" in text or "}}" in text or any(a["end"] > b["start"] for a, b in zip(spans, spans[1:])):
        continue
    body, cursor = [], 0
    for s in spans:
        body.append(text[cursor:s["start"]])
        body.append("{{%s:%s}}" % (KIND.get(s["label"], "any"), text[s["start"]:s["end"]]))
        cursor = s["end"]
    body.append(text[cursor:])
    title = f"{row.document_format} {row.locale}: {row.document_type}"[:80]
    with open(f"{out}/{written:03d}.txt", "w") as fh:
        fh.write(f"## {title}\n" + "".join(body))
    written += 1
print("wrote", written)
