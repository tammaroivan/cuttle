# The name model

On macOS 14 and later Cuttle finds names in prose with a small model of its own instead of Apple's
`NLTagger`. This page covers what it is, what it costs, how it was trained and how well it does.

## What it is

- A Create ML word tagger (`Resources/NameTagger.mlmodelc`, 1.5 MB) on top of the multilingual BERT
  embedding that ships with macOS (`NLContextualEmbedding`, Latin script). Only the small tagging head is
  Cuttle's; the embedding is part of the OS, so the app stays small.
- Labels each word as a name or not. It was also trained on usernames, addresses and ID numbers, but
  Cuttle's rules already catch those better, so only its names are used.
- Runs on the device. Nothing leaves the Mac.

## What it costs

| | |
|---|---|
| App size | +1.5 MB |
| Memory | about +40–45 MB once loaded |
| Paste of text that was copied normally | under 1 ms (the work is done when you copy, see below) |
| Paste of text Cuttle hasn't seen (3 KB) | about 200 ms |

The model costs about 0.7 ms per word, so Cuttle starts reading text when it is **copied**, in the
background, and the paste picks up the result. If you paste before that run finishes, the paste waits up to
0.4 s for it and otherwise falls back to `NLTagger`. The model loads in the background when Cuttle starts.

## How it fits with the rules

The model only suggests names. Every suggestion goes through the same checks as before:

- product, tool and role words (Slack, Retry, Notary…), greetings and codes are dropped;
- a lone word the system dictionary (`/usr/share/dict/web2`) knows only in lowercase is dropped
  ("Grantor", "Gauze", "daemon"), unless it is also a common first name or surname (Pearl, Will, Green);
- `inv.customerName` and other code is dropped;
- a known first name right next to a name the model is sure of joins it ("ask Tom Okafor").

Names it finds are then spread through the rest of the paste like any other ("Sarah Connor … Sarah says").

Cuttle falls back to `NLTagger` on macOS 13, while the model is loading or macOS is still downloading the
embedding, for text over 50,000 characters (a big log, where field masking does most of the work), and for
a paste over about 8,000 characters that wasn't read when it was copied.

## Training data

87,960 lines, mixed so the model sees names in the places people paste them from, and sees plenty of
capitalised words that aren't names:

| Source | Used for | Licence |
|---|---|---|
| [Gretel synthetic PII (finance, multilingual)](https://huggingface.co/datasets/gretelai/synthetic_pii_finance_multilingual) | names, addresses, IDs in documents | Apache 2.0 |
| [NVIDIA Nemotron-PII](https://huggingface.co/datasets/nvidia/Nemotron-PII), train split | names and PII across many document types | CC BY 4.0 |
| [Few-NERD](https://huggingface.co/datasets/DFKI-SLT/few-nerd) | people versus products, places, organisations | CC BY-SA 4.0 |
| Public GitHub issues and comments, and the Enron emails, labelled by [openai/privacy-filter](https://huggingface.co/openai/privacy-filter) | names in real issue threads and email | only confident labels kept |
| Project READMEs, Python standard library, Cuttle's own source | capitalised words that aren't names | lines with a person in them removed |
| US Social Security baby names and the 2010 Census surname list | which dictionary words are also names | public domain |
| Generated sentences | lowercase chat ("ask robin"), sign-offs, cc lines | |

Nemotron-PII: NVIDIA, CC BY 4.0. Few-NERD: Ding et al., *Few-NERD: A Few-Shot Named Entity Recognition
Dataset*, ACL 2021, CC BY-SA 4.0.

Nothing from the test sets below was used in training. GitHub repositories and Enron mailboxes were split
by name, so the test sets come from repos and mailboxes the model never saw.

## How well it does

`swift run cuttle-bench --strict Benchmarks/<set>` (add `--no-name-model` for the middle column). A value counts as caught only if every character of
it is masked. *Wrong masks* are masked spans that aren't personal data.

| Set | Values | Cuttle 0.3.2 | No model (macOS 13) | With the model |
|---|---:|---:|---:|---:|
| [Real issue threads and emails](../Benchmarks/realistic-wild) (GitHub, Enron) | 77 | 62%, 10 wrong | 74%, 10 wrong | **95%, 4 wrong** |
| [Everyday text](../Benchmarks/realistic) (chats, notes, forms, code review) | 194 | 62%, 12 wrong | 76%, 10 wrong | **90%, 3 wrong** |
| [Prose](../Benchmarks/prose) | 64 | 61%, 9 wrong | 62%, 5 wrong | **86%, 0 wrong** |
| [Developer formats](../Benchmarks/corpus) (logs, config) | 142 | 96% | 96% | **96%** |

On NVIDIA's Nemotron-PII test split (733 values, documents of many kinds) Cuttle catches 77%.

The real-world set (`realistic-wild`) is text from public GitHub issues and the Enron emails, from
repos and mailboxes kept out of training. It was labelled with a large model first and checked by hand,
then every name, email address, phone number and personal GitHub handle in it was replaced with a made-up
one. The rest of the text is as it was published, so it can still be searched for.

Splitting by mailbox didn't fully separate people: Enron staff write to each other, so some of the
original names (about half, mostly common first names) also appear in training. The made-up names
can't have been seen in training, and the model scored the same on the original names and the made-up ones.

## What it still misses

- Single first names that are also words, especially in lowercase chat: "pearl", "cliff", "dale", "Grant".
- Rare names on their own with nothing around them that says "person": "Jarrah", "Kiri", "Bogdan".
- Names in a table row or SQL result, where there are no sentences to read.
- Possessives of places and products are sometimes taken for names ("Florida's", "Jellyfin's").

For a name Cuttle keeps missing, select it and press ⌥⌘M to add it to **Always mask**.

## Rebuilding it

The scripts are in [`training/`](../training): download the data, label the issue threads and emails
with the teacher, build the training lines, train with Create ML and compile. See
[training/README.md](../training/README.md).
