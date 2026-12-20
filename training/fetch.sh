#!/bin/zsh
# Downloads everything the name model is trained on into training/work/data (about 1 GB).
# Needs curl, unzip and an authenticated GitHub CLI (`gh auth login`) for the issue threads and READMEs.
set -e
HERE=${0:A:h}
D=$HERE/work/data
mkdir -p $D/{gretel,nemotron,fewnerd,enron,ssa,census,github/raw,readmes}
hf=https://huggingface.co/datasets

get() { [[ -s $2 ]] || curl -sSL -A "Mozilla/5.0" -o $2 $1; }

# Synthetic PII documents (Apache 2.0) and NVIDIA's Nemotron-PII (CC BY 4.0; train split only,
# the test split is for evaluation).
get $hf/gretelai/synthetic_pii_finance_multilingual/resolve/main/data/English_train-00000-of-00001.parquet $D/gretel/en-train.parquet
get https://huggingface.co/api/datasets/nvidia/Nemotron-PII/parquet/default/train/0.parquet $D/nemotron/train.parquet
get $hf/nvidia/Nemotron-PII/resolve/main/data/test-00000-of-00001.parquet $D/nemotron/test.parquet
# Few-NERD (CC BY-SA 4.0): people versus products, places and organisations.
get https://huggingface.co/api/datasets/DFKI-SLT/few-nerd/parquet/supervised/train/0.parquet $D/fewnerd/train.parquet

# The Enron emails (released by FERC; first of three shards).
get $hf/corbt/enron-emails/resolve/main/data/train-00000-of-00003.parquet $D/enron/train-0.parquet

# Public-domain US name lists, for names_that_are_words.py.
get $hf/nkrishnaswami/us-ssa-baby-names-national/resolve/main/names_ranks_counts.parquet $D/ssa/names.parquet
get https://www2.census.gov/topics/genealogy/2010surnames/names.zip $D/census/names.zip
unzip -o -q $D/census/names.zip -d $D/census

# Issue threads from the repos in repos-issues.txt, and READMEs from repos-readmes.txt.
while read r; do
  f=$D/github/raw/${r//\//_}
  [[ -s $f.issues.json ]] || gh api "repos/$r/issues?state=all&per_page=40&sort=created" \
    --jq '[.[] | {user: .user.login, type: .user.type, title, body}]' > $f.issues.json 2>/dev/null || true
  [[ -s $f.comments.json ]] || gh api "repos/$r/issues/comments?per_page=100&sort=created&direction=desc" \
    --jq '[.[] | {user: .user.login, type: .user.type, body}]' > $f.comments.json 2>/dev/null || true
done < $HERE/repos-issues.txt
while read r; do
  f=$D/readmes/${r//\//_}.md
  [[ -s $f ]] || gh api "repos/$r/readme" -H "Accept: application/vnd.github.raw" > $f 2>/dev/null || true
done < $HERE/repos-readmes.txt

du -sh $D
