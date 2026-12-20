"""Writes Sources/CuttleCore/NamesThatAreWords.swift: common US first names and surnames that are also
dictionary words ("pearl", "will", "green"), so the dictionary veto doesn't drop them.

  python training/names_that_are_words.py training/work/data/ssa/names.parquet training/work/data/census/Names_2010Census.csv

Inputs (public domain): Social Security baby names, national (one row per name, sex and year; the
nkrishnaswami/us-ssa-baby-names-national parquet on Hugging Face), and the 2010 Census surname list
(https://www2.census.gov/topics/genealogy/2010surnames/names.zip).
"""
import csv, os, sys
import pandas as pd

ssa_path, census_path = sys.argv[1], sys.argv[2]
web2 = open("/usr/share/dict/web2").read().split()
proper = set(open("/usr/share/dict/propernames").read().split()) | {w for w in web2 if w[:1].isupper()}
# Lowercase dictionary words with no capitalised entry: the ones the veto would otherwise drop.
words = {w for w in web2 if w.islower() and w.capitalize() not in proper}

ssa = pd.read_parquet(ssa_path)
ssa = ssa[ssa.year >= 1930].groupby(ssa.name.str.lower())["count"].sum()
first = set(ssa[ssa >= 2000].index)
last = set()
for r in csv.DictReader(open(census_path)):
    try:
        if int(r["count"]) >= 5000:
            last.add(r["name"].lower())
    except ValueError:
        pass
names = sorted((first | last) & words)

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
out = os.path.join(root, "Sources/CuttleCore/NamesThatAreWords.swift")
lines, cur = [], "       "
for n in names:
    item = f' "{n}",'
    if len(cur) + len(item) > 116:
        lines.append(cur)
        cur = "       "
    cur += item
lines.append(cur)
with open(out, "w") as f:
    f.write("""// Generated from public-domain US data: Social Security baby names (given to at least 2,000 babies
// since 1930) and 2010 Census surnames (at least 5,000 people), kept to the ones that are also
// ordinary English words. "Pearl", "Will", "Green": a name even though the dictionary has the word.
// Regenerate with training/names_that_are_words.py.

extension PIIDetector {
    static let namesThatAreWords: Set<String> = [
""" + "\n".join(lines) + "\n    ]\n}\n")
print(len(names), "names ->", out)
