# Training the name model

How `Resources/NameTagger.mlmodelc` is built. What the model is and how well it does:
[docs/NAME-MODEL.md](../docs/NAME-MODEL.md).

Everything runs on a Mac with Apple silicon, macOS 14 or later. Downloads and outputs go in
`training/work/`, which git ignores. Python 3.11+ with `pandas pyarrow`, plus `transformers torch` for
the teacher and `gliner` for the README filter.

```sh
training/fetch.sh                                   # datasets, issue threads, READMEs (~1 GB)
python training/teacher.py collect                  # GitHub issues + Enron -> unlabelled chunks
python training/teacher.py label work/unlabelled-train.jsonl work/labelled-train.jsonl   # hours; resumable
python training/prep.py                             # -> work/train.jsonl (~88,000 lines)
swiftc -O training/train.swift -o training/work/train
training/work/train training/work/train.jsonl training/work/NameTagger.mlmodel           # ~40 min
xcrun coremlcompiler compile training/work/NameTagger.mlmodel Resources/
```

Then check it against the test sets, which were never used for training:

```sh
swift build -c release --product cuttle-bench
for s in realistic-wild realistic prose corpus; do .build/release/cuttle-bench --strict Benchmarks/$s; done
python training/nemotron_bench.py && .build/release/cuttle-bench --strict training/work/nemotron
```

`cuttle-bench --name-model PATH` tries a model without copying it into `Resources/`, and
`--name-threshold` changes how sure it must be (0.7 by default).

## Notes

- **Train/test split.** `teacher.py` puts a GitHub repo or an Enron mailbox in the test split when a hash
  of its name says so (one in five), so the people in `Benchmarks/realistic-wild` never appear in
  training. That test set was then annotated by hand and its names, emails and phone numbers replaced
  with made-up ones.
- **The teacher** is [openai/privacy-filter](https://huggingface.co/openai/privacy-filter). Only its
  person labels with a score of at least 0.8 are used, and a line where it is unsure of any person is
  dropped rather than taught as a guess.
- **Held-out words.** The synthetic sentences in `prep.py` never use the product names, roles and
  ambiguous first names that appear in the test sets.
- **Test repos aren't listed.** `repos-issues.txt` holds only the repos `teacher.py` puts in the training
  split, so the real repos behind `Benchmarks/realistic-wild` aren't named here.
- **Not byte-for-byte reproducible.** `repos-issues.txt` came from GitHub searches for recently updated
  repos with 800–15,000 stars, and their issues change over time; the source-code negatives come from
  Cuttle's current `Sources/`. With the same downloads, `prep.py` gives the same file.
- **Few-NERD** (CC BY-SA 4.0) teaches people versus products, places and organisations. Without it
  (`prep.py --no-fewnerd`) the model caught 297 of 335 test values instead of 304, missing plain names
  such as "Arjun Mehta" and "Daniel".
- `names_that_are_words.py` regenerates `Sources/CuttleCore/NamesThatAreWords.swift` from the SSA
  and Census lists.
