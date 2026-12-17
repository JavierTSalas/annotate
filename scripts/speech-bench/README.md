# Word errors of the speech engines

Simulated speech only: `say` writes the sentences to files and plays nothing. No recording of a person is used.
macOS only. Python 3 with no packages.

```bash
B=$(mktemp -d); A=.build/debug/annotate
export ANNOTATE_SUPPORT_DIR=$B/support ANNOTATE_SETTINGS_FILE=$B/settings.json
mkdir -p "$ANNOTATE_SUPPORT_DIR"
# The model is in the real support folder. A link gives it to the test without a copy or a download.
ln -s ~/Library/Application\ Support/Annotate/speech-models "$ANNOTATE_SUPPORT_DIR/speech-models"
python3 scripts/speech-bench/make.py $B     # the audio: demo, plain, tech, each clean and noisy
python3 scripts/speech-bench/run.py $A $B   # wrong words, Apple and Parakeet, with the dictionary of that folder
python3 scripts/speech-bench/names.py $A $B # 20 names of people, 80 mentions, with and without the dictionary
```

Without the two variables the scripts stop, because `names.py` writes the dictionary of `ANNOTATE_SUPPORT_DIR`.
To give `run.py` a dictionary, add words first: `$A dictionary add Supabase`.

| Wrong words, 17 Dec 2026 | Apple | Parakeet | Apple + 28 words | Parakeet + 28 words |
| --- | --- | --- | --- | --- |
| Software talk | 20.0 % | 13.6 % | 13.6 % | 3.6 % |
| Software talk, noisy | 29.3 % | 17.1 % | 24.3 % | 11.4 % |
| Everyday talk | 1.1 % | 1.1 % | 1.1 % | 1.1 % |

| Wrong names, 80 mentions | Apple | Parakeet | Parakeet + dictionary |
| --- | --- | --- | --- |
| Clean | 41.2 % | 35.0 % | 28.8 % |
| Noisy | 51.2 % | 41.2 % | 28.8 % |

The voices may say rare names wrong, so the figures for names are a lower bound of what a person gets.
