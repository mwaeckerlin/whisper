# Tests

Register of all tests, sorted by the [FEATURES.md](FEATURES.md) number each test covers. `npm test` runs the groups docs, compose, ownership, image, config and e2e in this order and stops at the first red group; `npm run test:<group>` runs one group. Each script runs all its cases, reports every result and fails at the end when one case failed. The guard `tests/docs-contract.sh` fails when a feature has no test entry here.

## E2E (`tests/run.sh` against `tests/docker-compose.yml`)

The stack starts on empty volumes; `client` speaks the sentences of `tests/client/en.txt` and `tests/client/de.txt` with espeak-ng into WAV files at build time and converts the German one into WebM with Opus. The defaults of model and address are read from the built image. Every case needs `first_start_healthy`; the cases of the read-only start need the downloaded model of the first start.

- **F1** `tests/run.sh` › transcribes_english_wav, transcribes_german_wav, transcribes_german_webm_opus — the text of the answer holds every key word of the spoken sentence (`hello test speech weather today`, `morgen test heute sonne`); the output names duration and word error rate.
- **F1** `tests/run.sh` › response_format_text, response_format_srt, response_format_vtt — `text` answers the plain words, `srt` numbered cues with ` --> `, `vtt` a body that starts with `WEBVTT`.
- **F1** `tests/run.sh` › request_without_file_refused — a request without `file` gets HTTP 400.
- **F1** `tests/run.sh` › audio_that_is_no_audio_refused, answers_after_refused_audio, no_upload_left_in_tmp — a text file in place of audio gets an error status, the next request is transcribed, and `/tmp` holds no file afterwards.
- **F1** `tests/run.sh` › load_route_absent, no_cross_origin_header — `POST /load` with `model=/etc/passwd` gets HTTP 404 and the server stays healthy; a transcription with an `Origin` header gets no `Access-Control-Allow-Origin`.
- **F2** `tests/run.sh` › first_start_healthy, downloads_default_model_into_empty_volume — the first start downloads the default model from its address into the empty volume and turns healthy.
- **F2** `tests/run.sh` › download_reports_progress — every progress line of the first start names the same size of more than 1MB, and the last one says `100%` (regression: the log showed no progress of the model file behind the 1157-byte redirect of Hugging Face).
- **F2** `tests/run.sh` › second_start_healthy, second_start_without_download — a new container on the same volume uses the file and logs no download.
- **F2** `tests/run.sh` › shared_volume_downloads_once — two containers started together on one empty volume with `ggml-tiny-q5_1.bin` turn healthy, one downloads and the other uses the downloaded file.
- **F2** `tests/run.sh` › unknown_model_leaves_no_model_file, failed_download_leaves_no_model_file, stopped_download_leaves_no_file — after a 404 and a failed download the volume holds no `.bin` file, after a stopped download neither a `.bin` nor a part file.
- **F3** `tests/run.sh` › offline_start_healthy, offline_transcribes_german_wav — a container on a network without internet, on the downloaded model mounted read-only, starts and transcribes.
- **F3** `tests/run.sh` › missing_model_without_internet_repeats_the_download, missing_model_without_internet_names_the_way_out — an empty volume without internet and with `WHISPER_MODEL_RETRY_DELAYS=1` repeats the download once and stops with status 1 and `download of <address> failed after 2 attempts; without network access, put the file into the volume /models`.
- **F3** `tests/run.sh` › missing_model_with_download_off_stops_with_error — an empty volume with `WHISPER_MODEL_DOWNLOAD=no` stops the start with `is not in /models and WHISPER_MODEL_DOWNLOAD=no forbids its download`, without a download attempt.
- **F3** `tests/run.sh` › unknown_model_stops_with_http_status — `ggml-does-not-exist.bin` stops the start at once with `the server answered HTTP 404`.
- **F3** `tests/run.sh` › unwritable_volume_stops_with_uid — a user the volume does not let write stops with `the volume /models must be writable by uid 65534`.
- **F4** `tests/run.sh` › detects_german, detects_english — `verbose_json` names `german` for the German sample and `english` for the English one with the default `WHISPER_LANGUAGE=auto`.
- **F4** `tests/run.sh` › language_of_the_request — `language=en` of a request on the German sample gives `english`.
- **F4** `tests/run.sh` › language_from_setting — with `WHISPER_LANGUAGE=de` the English sample gives `german`.
- **F6** `tests/run.sh` › transcribes_english_wav — the transcription runs on a machine without GPU.
- **F7** `tests/run.sh` › server_is_pid_1_as_uid_100 — process 1 of the running container is `whisper-server` with uid 100.
- **F7** `tests/run.sh` › offline_start_healthy, offline_transcribes_german_wav — the server runs with `read_only`, a tmpfs on `/tmp`, `cap_drop: [ALL]` and `no-new-privileges`.
- **F8** `tests/run.sh` › first_start_healthy, second_start_healthy, offline_start_healthy — services without a compose healthcheck turn healthy from the image's `HEALTHCHECK`.
- **F11** `tests/run.sh` › stops_on_sigterm — `docker stop` ends the server with exit code 0.
- **F11** `tests/run.sh` › stop_while_waiting_to_repeat_the_download, stopped_download_leaves_no_file — without internet and with `WHISPER_MODEL_RETRY_DELAYS=600`, `docker stop` while the start program waits to repeat the download ends the container within the stop timeout with status 143 and leaves neither a `.bin` nor a part file. A stop during a running transfer is not tested: a runner of the CI downloaded `ggml-large-v3.bin` (3GB) completely within two minutes, before the test could stop it.

## Config validation (`tests/config-validation.sh`)

- **F5** reject_model_path, reject_model_subdirectory, reject_model_hidden, reject_model_without_bin, reject_model_empty, reject_model_line_break, reject_url_http, reject_url_file, reject_url_space, reject_url_trailing_slash, reject_url_user_information, reject_url_without_host, reject_url_port_without_host, reject_url_query, reject_url_fragment, reject_url_empty, reject_url_short, reject_download_unknown, reject_retry_delays_comma, reject_retry_delays_negative, reject_retry_delays_too_long, reject_language_long, reject_language_unknown, reject_language_upper, reject_language_injection, reject_threads_zero, reject_threads_text, reject_threads_too_many — every malformed value stops the container with status 1 and `invalid <VARIABLE>`, before a download.
- **F5** accept_defaults, accept_explicit_values, accept_threads_maximum, accept_retry_delays, accept_retry_delays_empty — the defaults, another model, a mirror address, `de`, `yue`, 8 and 1024 threads, the delays `0 5 86400` and no delays pass, and the start stops at the missing model.
- **F3** accept_defaults — with `WHISPER_MODEL_DOWNLOAD=no` and no network, the start stops with `is not in /models`.
- **F2** reject_file_that_is_no_model — a file of the model's name that is no ggml model stops the start with `is no ggml model of whisper.cpp` and stays in the volume.

## Compose contract (`tests/compose-contract.sh`)

- **F10** port_default_local_8657, port_from_bind_address_and_port, models_volume_on_models, user_somebody, restart_unless_stopped, renders_without_warning — `docker compose config` renders the port on `127.0.0.1:8657`, on the address and port of `BIND_ADDRESS` and `PORT` where they are set, the volume `models` on `/models`, the user `somebody`, the restart policy `unless-stopped`, and no warning.

## Image contract (`tests/image-contract.sh`)

- **F7** no_bash, no_busybox, no_perl, no_apk, no_curl, no_wget, sh_runs, sh_has_no_tools — the image has none of these programs, and `/bin/sh` runs but finds no `ls`.
- **F7** runs_as_uid_100, user_somebody — the image runs as `somebody`, uid 100.
- **F1** ffmpeg_runs — ffmpeg starts with its libraries.
- **F2** no_model_in_image, models_writable_by_user, default_WHISPER_MODEL, default_WHISPER_MODEL_URL, default_WHISPER_MODEL_RETRY_DELAYS, volume_models — `/models` is empty, a fresh volume on it is writable by the user, the defaults name `ggml-small-q5_1.bin` on Hugging Face and the delays `10 60 300`, and the image declares `/models` as volume.
- **F3** default_WHISPER_MODEL_DOWNLOAD — downloads are allowed by default.
- **F4** default_WHISPER_LANGUAGE — the default language is `auto`.
- **F6** cpu_backends_for_several_processors, default_WHISPER_THREADS — the image carries at least two CPU backends, and the thread count is whisper.cpp's default.
- **F1** exposes_8080, tmp_writable_by_user — the image exposes port 8080, and `/tmp`, where ffmpeg writes the converted audio, is writable.
- **F8** healthcheck_in_image — the image's `HEALTHCHECK` runs `/usr/bin/init --healthcheck`.

## Runner contract (`tests/stack-ownership.sh`)

These cases check `tests/stack.sh` with a fake docker command; they touch no Docker resource.

- own_stack_removed_with_every_profile_and_both_images — a stack whose containers carry the owner of this checkout is removed with `--profile '*'` and its volumes, then the image under test and the client image of the stack.
- other_stack_removes_only_its_own_images — the measurement stack removes the images tagged with its own name and touches none of the e2e stack.
- foreign_container_stays, container_without_owner_stays, failed_listing_keeps_the_stack, foreign_volume_stays — a container of another owner or of none, a failed listing and a volume of another owner keep the stack and its images.
- failed_cleanup_turns_green_run_red_and_keeps_images, failed_cleanup_keeps_status_of_red_run, successful_cleanup_keeps_green_run — the exit trap reports a failed cleanup and keeps the status of a red run.
- held_lock_refuses_second_runner — a second runner of the same stack stops while the first holds its lock, without a Docker call.

## Docs contract (`tests/docs-contract.sh`)

- unique_feature_numbers, every_feature_tested, no_dangling_references — every feature of FEATURES.md has an entry here, and every entry names a feature that exists.
- **F1** security_workaround_review_date, security_workaround_registered — the `SECURITY-WORKAROUND` of the Dockerfile names a review date that has not passed, and the README registers it; after the date the suite turns red until the patch is checked again.

## Workflow contract

- **F9** `tests/workflow-contract.sh` of `mwaeckerlin/scratch` — the reusable workflow selects exactly the images a repository publishes; this repository calls it from `.github/workflows/docker.yml` with `branches: [master]`.

## Model measurement (`tests/measure-models.sh`)

`npm run measure` is no test: it starts each candidate model on 4 processors with the samples of `client` and prints file size, peak memory, load time, transcription time per second of audio and word error rate, the figures behind the default of `WHISPER_MODEL` in the README.
