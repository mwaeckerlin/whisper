# Bugs

Fixed defects with their cause, fix and regression test, newest on top; the features are numbered in [FEATURES.md](FEATURES.md), the tests registered in [TESTS.md](TESTS.md).

- **2026-12-02, F2 — No progress of the model download in the log.** The first start logged no progress of the model file: a runner of the CI loaded a 3GB model after two minutes without the line `download 0% of`, and the measurement of six models found no progress line with the size of a model. Cause: Hugging Face answers the address with a redirect of 1157 bytes before the model file, the start program counted the progress of every response libcurl received, and it reports only rising steps. Fix: only the progress of the answer with status 200 counts. Test: `tests/run.sh` › download_reports_progress.
