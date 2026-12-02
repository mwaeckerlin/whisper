# Whisper

**Speech to text on your own CPU, with OpenAI's transcription API.**

`mwaeckerlin/whisper` runs `whisper-server` of [whisper.cpp](https://github.com/ggml-org/whisper.cpp) on port 8080 and answers `POST /v1/audio/transcriptions` as OpenAI does. Services written for OpenAI's `whisper-1`, such as LiteLLM and Open WebUI, use it by its address. It runs on amd64 and arm64 without GPU, transcribes German, English and the other languages of Whisper, and downloads its model once into a volume.

The image is built from the latest release of whisper.cpp; the model is chosen by setting.

## Operators

### Start

```yaml
services:
  whisper:
    image: mwaeckerlin/whisper
    restart: unless-stopped
    volumes:
      - models:/models

volumes:
  models:
```

The first start downloads the default model, `ggml-small-q5_1.bin` with 190MB, from Hugging Face into the volume and turns healthy once it is loaded. Every later start finds the file and loads it without network access.

A client posts the audio as multipart field `file`:

```bash
curl -F file=@speech.wav -F model=whisper-1 http://whisper:8080/v1/audio/transcriptions
```

The answer is `{"text": "…"}`. The field `response_format` selects `json`, `text`, `srt`, `vtt` or `verbose_json`, and `language` fixes the language of one request. The field `model` is accepted with any value; the server answers with the model of `WHISPER_MODEL`. Every audio format that ffmpeg reads is accepted, among them WAV, MP3, OGG and the WebM with Opus that browsers record. The server transcribes one request at a time; further requests wait.

With LiteLLM, the model `whisper-1` points to the service:

```yaml
model_list:
  - model_name: whisper-1
    litellm_params:
      model: openai/whisper-1
      api_base: http://whisper:8080/v1
      api_key: none
    model_info:
      mode: audio_transcription
```

### Configuration

| Variable | Default | Effect |
| --- | --- | --- |
| `WHISPER_MODEL` | `ggml-small-q5_1.bin` | The ggml model file in `/models`, downloaded from `WHISPER_MODEL_URL` when it is missing. Every file of [ggerganov/whisper.cpp on Hugging Face](https://huggingface.co/ggerganov/whisper.cpp/tree/main) works, and every ggml model file you put into the volume yourself. File names with `.en` are English only. |
| `WHISPER_MODEL_URL` | `https://huggingface.co/ggerganov/whisper.cpp/resolve/main` | The https address the model file is downloaded from, the file name appended. Set it to a mirror of your own; the address takes no user name and password, because it appears in the log. |
| `WHISPER_MODEL_DOWNLOAD` | `yes` | `no` forbids every download; a missing model then stops the start. |
| `WHISPER_MODEL_RETRY_DELAYS` | `10 60 300` | Seconds to wait before each repetition of a failed download, which starts again at the first byte. Empty repeats nothing. After the last repetition the container stops, and its restart policy starts it again. |
| `WHISPER_LANGUAGE` | `auto` | `auto` detects the language of every request; a code such as `de` or `en` fixes it. |
| `WHISPER_THREADS` | empty | Threads per transcription; empty takes whisper.cpp's default, the number of processors up to 4. |

Every value is checked at the start; a malformed one stops the container with `invalid <VARIABLE>` and what the variable takes.

### Model

The default `ggml-small-q5_1.bin` is multilingual and quantized to 5 bits. English-only models, whose file names carry `.en`, such as `tiny.en`, do not recognise German.

| Model | File | Peak memory | Load | Time per second of audio, German / English | Word error rate, German / English |
| --- | --- | --- | --- | --- | --- |
| `ggml-base-q5_1.bin` | 60MB | 163MB | not measured | 0.25s / 0.23s | 38.5% / 26.7% |
| `ggml-base-q8_0.bin` | 82MB | 184MB | 0.6s | 0.19s / 0.18s | 38.5% / 26.7% |
| `ggml-small-q5_1.bin`, the default | 190MB | 364MB | 0.6s | 0.92s / 0.87s | 0.0% / 6.7% |
| `ggml-small-q8_0.bin` | 264MB | 435MB | 0.7s | 0.66s / 0.67s | 15.4% / 13.3% |
| `ggml-medium-q5_0.bin` | 539MB | 853MB | 1.0s | 2.88s / 2.77s | 15.4% / 0.0% |
| `ggml-large-v3-turbo-q5_0.bin` | 574MB | 760MB | 0.9s | 4.65s / 4.76s | 0.0% / 6.7% |

`npm run measure` measured these figures on 2 December 2026 on 4 of the 16 processors of an AMD Ryzen 7 PRO 7840U, with `WHISPER_THREADS` empty. The samples are the sentences of `tests/client`, spoken by espeak-ng: German 6.1s with 13 words, English 6.4s with 15 words. The file size is the one Hugging Face lists, the peak memory is that of the server after both transcriptions, and the load time runs from the start of a container whose model is in the volume until `/health` answers. The machine queue paused the run while `ggml-base-q5_1.bin` loaded, so its load time is missing. Limitation: one synthetic sample per language shows which models mistake these sentences; it measures no general accuracy.

On these samples `ggml-small-q5_1.bin` makes the fewest mistakes in German and transcribes a second of audio in less than a second on 4 processors. A ten-second recording takes about 9s with it, about 47s with `ggml-large-v3-turbo-q5_0.bin` and about 28s with `ggml-medium-q5_0.bin`, which recognise these samples no better. The base models are about 4 times faster than small, with a word error rate of 38.5% in German.

### Without internet

A model in the volume needs no network: the start uses it, and `WHISPER_MODEL_DOWNLOAD=no` makes sure nothing is downloaded. To fill the volume of an installation without internet, download the file elsewhere, such as `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin`, and copy it into the volume:

```bash
docker compose cp ggml-small-q5_1.bin whisper:/models/ggml-small-q5_1.bin
```

A missing model stops the start with an error that names the model and the way out. A file of the model's name that is no ggml model stops it too and stays in the volume; delete it, and the next start downloads the model again.

### GPU

No GPU is needed or used. The image carries one compute backend per generation of vector extensions of amd64 and arm64, as whisper.cpp defines them, and whisper-server loads the best one the processor supports.

### Ports

whisper-server listens on port 8080 inside the container. The compose file of this repository publishes it on `127.0.0.1:8657`; `BIND_ADDRESS` names another address of the host and `PORT` another port. The server has no authentication: keep it on the Docker network of its clients, or on a local address.

### Persistent data

Persist `/models`: it holds the model files, a hidden lock file per downloaded model and, while a download runs, its hidden part file. The server runs as user `somebody`, uid 100; a fresh named volume belongs to it already, and a host directory or another volume must be writable by uid 100 for the download. A volume that holds the model already may be mounted read-only.

### Health check

The image carries a `HEALTHCHECK`: `/usr/bin/init --healthcheck` asks the server's `/health`, which answers once the model is loaded. Its start period of 15 minutes covers the first download, so a compose file needs no healthcheck of its own, and `depends_on: condition: service_healthy` waits for the loaded model.

### Security

The container runs as uid 100 and needs no capability, no privileged mode and no device; `cap_drop: [ALL]`, `security_opt: [no-new-privileges:true]` and `read_only: true` with a tmpfs on `/tmp`, where the uploads are converted, work. It carries whisper-server, ffmpeg, the start program and dash as `/bin/sh`, which whisper-server needs to start ffmpeg; no other tool, no package manager, no download program. The download accepts https only, also after redirects, and checks the server certificate.

whisper-server itself has no authentication and no limit on the size of an upload, the length of the audio or the effort of a request (`best_of`, `beam_size`): every client that reaches port 8080 can occupy the processors and the memory of the host. Keep the port on the Docker network of the clients, and set a memory limit for the container where other services share the host.

`SECURITY-WORKAROUND`: the build changes three things in whisper-server, because the release offers no switch for them, and the build fails when a changed release no longer has the lines it changes:

- the route `POST /load` is gone; it let any client load another file as model or stop the server;
- the header `Access-Control-Allow-Origin: *` is gone; it let any web page in a browser read the answers of a server on the local machine;
- an upload that ffmpeg cannot convert is deleted from `/tmp`; the release kept it there.

The patch is removed when whisper-server offers these switches and cleans up itself, and it is checked again by 2027-01-01; after that date `npm test` fails until the date is renewed.

## Development

```bash
npm test
```

The suite includes:

1. **Docs contract** (`tests/docs-contract.sh`): every feature of [FEATURES.md](FEATURES.md) has a test in [TESTS.md](TESTS.md), and the review date of the security workaround has not passed.
2. **Compose contract** (`tests/compose-contract.sh`): the port of `docker-compose.yml` lies on `127.0.0.1:8657` unless `BIND_ADDRESS` and `PORT` name others, the models on the volume `/models`, the service runs as `somebody` and restarts.
3. **Runner contract** (`tests/stack-ownership.sh`): the test runner removes only the stack of its checkout, with a fake docker command.
4. **Image contract** (`tests/image-contract.sh`): programs, user, volume, port, health check and defaults of the image.
5. **Config validation** (`tests/config-validation.sh`): every malformed value is refused, every valid one accepted.
6. **E2E** (`tests/run.sh`, via `tests/docker-compose.yml`): download into an empty volume, English and German speech as WAV and WebM, the response formats, language detection and fixed languages, refused requests, the absent `/load` route and cross-origin header, the second start without download, a read-only start without internet and capabilities, one download for two containers, the errors of a missing, unknown or unwritable model, a stop while the download waits for its repetition, the server process and its stop. The spoken samples come from espeak-ng in the build of `tests/client`.

`npm run measure` prints file size, peak memory, load time, transcription time per second of audio and word error rate of the candidate models on 4 processors of this machine.

## Internals

The image is built in two stages on `mwaeckerlin/very-base` and delivered on `mwaeckerlin/scratch`:

1. **`build`**: downloads the source of the latest release of whisper.cpp, applies the security workaround, builds `whisper-server` with shared libraries and one CPU backend per generation of vector extensions, and compiles `init.cpp`, the start program, against libcurl and libwhisper, whose language list it checks `WHISPER_LANGUAGE` against.
2. **`collect`**: installs ffmpeg, dash and libcurl and copies the programs with every library `ldd` names, the CA bundle, `/models` for uid 100 and `/tmp` into one tree, which the delivered image takes.

The build, the start and the decisions are described in [ARCHITECTURE.md](ARCHITECTURE.md).
