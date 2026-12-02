# mwaeckerlin/whisper architecture

| Entry | Value |
| --- | --- |
| Subject | Image `mwaeckerlin/whisper`, its start, its model and its build |
| Reader | Administrator, developer |
| Basis | Source, [FEATURES.md](FEATURES.md) and [TESTS.md](TESTS.md) of this repository |
| Date | 2026-12-01 |

## 1. Introduction and Goals

The image turns speech into text for clients on a Docker network. It answers OpenAI's transcription route, so a client written for OpenAI, such as LiteLLM's `whisper-1`, uses it by its address. The model lies in a volume and is downloaded once.

### 1.1 Requirements overview

A client posts audio to `/v1/audio/transcriptions` and gets the text (F1). The first start downloads the model named by `WHISPER_MODEL` into `/models`, and later starts use it without download (F2), also without internet (F3). The language is detected per request (F4). Every setting is validated (F5). The server runs on the CPU (F6), unprivileged in a minimal image (F7), with its own health check (F8); the image is published for amd64 and arm64 (F9), its compose file publishes the port on `127.0.0.1:8657` unless `BIND_ADDRESS` and `PORT` name others (F10), and it stops cleanly (F11).

### 1.2 Quality goals

| Priority | Goal | Meaning here |
| --- | --- | --- |
| 1 | Recognition of German and English | The default model is multilingual and detects the language |
| 2 | Operation without internet | A model in the volume is enough to start |
| 3 | Security | No root, no right of the host, no tool beyond what the server calls |

### 1.3 Stakeholders

| Role | Expectation |
| --- | --- |
| Administrator | Chooses the model, persists `/models`, relies on the health check |
| Client service | Posts audio in OpenAI's form and reads the text |
| Developer | Changes the image and runs `npm test` |

## 2. Architecture Constraints

### 2.1 Technical constraints

The delivered image starts from the [runtime base](#runtime-base), and its build stages from `mwaeckerlin/very-base` on musl, so the image builds the [speech recognition software](#speech-recognition) from source. whisper-server converts audio by running `ffmpeg` through `system()`, which starts `/bin/sh`, so the image carries dash as `/bin/sh` and ffmpeg.

### 2.2 Organisational constraints

The rules of the image family apply: `master` is the only branch, no version number stands in the Dockerfile, a setting of the operator is an environment variable with a default, and the image is built and published by the reusable workflow `docker-image.yml` of `mwaeckerlin/scratch`.

## 3. Context and Scope

### 3.1 Business context

![Business context](whisper-context.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml whisper-context
left to right direction
actor "Administrator" as admin
package "mwaeckerlin" {
  component "mwaeckerlin/whisper" as whisper
  database "volume /models" as models
  node "LiteLLM, Open WebUI" as client
}
package "Hugging Face, Inc." {
  artifact "[[#model-hosting ggml models of whisper.cpp]]" as hub
}
admin --> whisper : WHISPER_* variables
client --> whisper : POST /v1/audio/transcriptions
whisper --> models : model file
hub --> whisper : first start, HTTPS
@enduml
```

</details>

### 3.2 Technical context

| Interface | Protocol or form | Direction | Features |
| --- | --- | --- | --- |
| Port 8080 | HTTP, multipart form of OpenAI's transcription API | in | F1, F4 |
| Environment at start | `WHISPER_*` variables | in | F2 to F6 |
| Volume `/models` | ggml model file | in and out | F2, F3 |
| [Model hosting](#model-hosting) | HTTPS download of one file | out, first start | F2 |
| Health check | `/usr/bin/init --healthcheck`, HTTP `/health` | out | F8 |

## 4. Solution Strategy

- `init` validates the settings, provides the model and replaces itself with whisper-server through `execv`, so the server is process 1 and receives the stop signal.
- The model is no layer of the image: a model change is a setting, and the image stays small for every model.
- whisper.cpp is built with one CPU backend per vector extension, and the server loads the best one at start, so one image runs fast on old and new processors.

## 5. Building Block View

### 5.1 Whitebox of the image

![Building blocks](whisper-building-blocks.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml whisper-building-blocks
package "mwaeckerlin" {
  package "Delivered image" {
    component "/usr/bin/init" as init
    component "whisper-server" as server
    component "CPU backends\n/usr/lib/ggml" as backends
    component "/bin/sh (dash)" as sh
    component "ffmpeg" as ffmpeg
    database "/models" as models
  }
}
package "Hugging Face, Inc." {
  artifact "[[#model-hosting model file]]" as hub
}
hub --> init : download
init --> models : model file
init --> server : execv
server --> backends : loads the best
server --> sh : system()
sh --> ffmpeg : conversion to WAV
@enduml
```

</details>

| Block | Responsibility | Source |
| --- | --- | --- |
| `init` | Validates the settings, downloads the model under a lock, starts the server, answers the health check | `init.cpp` |
| `whisper-server` | Loads the model, converts the audio with ffmpeg, transcribes | [speech recognition software](#speech-recognition), latest release |
| CPU backends | Compute kernels for one vector extension each | the same release |
| `ffmpeg`, dash | Convert the uploaded audio into 16kHz WAV | [package distribution](#package-distribution) |

## 6. Runtime View

### 6.1 Start

![Start](whisper-start.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml whisper-start
start
:validate WHISPER_* variables;
if (model file in /models?) then (yes)
  :check the ggml header;
else (no)
  if (WHISPER_MODEL_DOWNLOAD=yes?) then (yes)
    :lock, download into a part file,\nrepeat after WHISPER_MODEL_RETRY_DELAYS,\ncheck the header, rename;
  else (no)
    :stop: model not in /models;
    end
  endif
endif
:execv whisper-server;
:load the model and the best CPU backend;
:answer /health and /v1/audio/transcriptions;
stop
@enduml
```

</details>

A malformed variable, a download that failed after its repetitions or a file that is no model stops the container with a message that names the cause; the restart policy, `unless-stopped` in the compose file of this repository, starts it again, and the download begins anew. A stop signal during the download ends the container at once and removes the part file.

### 6.2 Transcription

whisper-server writes the upload into `/tmp`, converts it with `ffmpeg` to 16kHz WAV, transcribes it with the language of the request or the detected one, and answers in the requested format. One request is transcribed at a time; further requests wait.

## 7. Deployment View

### 7.1 Build and publication

A push to `master`, a manual start and the hourly check start `.github/workflows/docker.yml`, which calls the reusable workflow `docker-image.yml` of `mwaeckerlin/scratch`. It builds the image natively on one runner per architecture, amd64 and arm64, runs `npm test` there, and publishes the tested images under the tags `latest`, `YYYYMMDD`, `<version>` and `<version>-YYYYMMDD` on the [container registry](#container-registry). The hourly check builds when a parent image changed, when the latest release of the [speech recognition software](#speech-recognition) changed, or when the image is a week old.

### 7.2 Operation

| Element | Value |
| --- | --- |
| Port | 8080 in the container; the compose file of this repository publishes it on `127.0.0.1:8657` |
| Volume | `/models`, writable by uid 100 for the download; read-only works when the model is in it |
| User | `somebody`, uid 100 |
| Network | the network of the client services; internet only for the first download |
| Memory | the measured figures per model stand in the README |

## 8. Cross-cutting Concepts

### 8.1 Security

Every variable is checked before use, and the server's arguments are passed as an argument list, never through a shell (F5). The file names ffmpeg receives are generated by the server. The build removes the route `/load` and the cross-origin header of whisper-server (9.4). The image carries no shell but dash, no tool, no package manager and no model (F7). The download takes https only, also after redirects, and checks the certificate against the CA bundle of the image.

### 8.2 Tests

`npm test` runs the docs contract, the compose contract, the runner contract, the image contract, the configuration validation and the e2e suite of `tests/run.sh`; [TESTS.md](TESTS.md) lists every test with its feature.

## 9. Architecture Decisions

### 9.1 Default model

The default is `ggml-small-q5_1.bin`: multilingual for German, quantized to 5 bits. The README carries the measured size, peak memory, load time, transcription time and word error rate of the candidates base, small, medium and large-v3-turbo on 4 processors.

### 9.2 dash as /bin/sh

whisper-server starts ffmpeg through `system()`. Decoding with ffmpeg's libraries inside the server would need a rewrite of its upload path, so the image carries dash, a shell without further programs.

### 9.3 Download in the start program

whisper-server loads only a local file, so `init` downloads it with libcurl, which the image carries for this alone. `init` links libwhisper as well and checks `WHISPER_LANGUAGE` against its language list, so the list has one source.

### 9.4 Security workaround in the build

whisper-server answers `POST /load`, sends `Access-Control-Allow-Origin: *` and keeps an upload in `/tmp` when ffmpeg cannot convert it, without a switch for any of the three. The build changes these three lines of `server.cpp` with `sed`, and a `grep` after each change fails the build when a release no longer has the line. The README registers the workaround, and `tests/docs-contract.sh` fails after its review date, 2027-01-01.

## 10. Quality Requirements

### 10.1 Quality scenarios

| Scenario | Expected result | Test |
| --- | --- | --- |
| First start on an empty volume | the model is downloaded, the server turns healthy | `tests/run.sh` › downloads_default_model_into_empty_volume |
| Second start | no download | `tests/run.sh` › second_start_without_download |
| Start without internet on a filled volume | the server transcribes | `tests/run.sh` › offline_transcribes_german_wav |
| Start without internet on an empty volume | the container stops with the cause | `tests/run.sh` › missing_model_without_internet_stops_with_error |
| German speech recorded in a browser | the text holds the spoken words | `tests/run.sh` › transcribes_german_webm_opus |

## 11. Risks and Technical Debt

### 11.1 Download at the first start

The first start needs the [model hosting](#model-hosting) and takes as long as the download; the health check gives it 15 minutes. An installation without internet puts the file into the volume beforehand.

### 11.2 No authentication

The server has no authentication. The compose file of this repository publishes the port on `127.0.0.1` alone; a deployment keeps it on the network of its clients.

## 12. Glossary

### 12.1 Terms

| Term | Meaning |
| --- | --- |
| <a id="runtime-base"></a>Runtime base | `mwaeckerlin/scratch`, the empty image with the users of the family that every delivered image of the family starts from |
| ggml model | A model file in the format of whisper.cpp, such as `ggml-small-q5_1.bin` |
| Quantized | A model whose weights are stored with fewer bits, here 5 (`q5_1`) or 8 (`q8_0`), smaller and faster at a small loss of accuracy |

### 12.2 Logical designations

| Logical designation | Description | Company |
| --- | --- | --- |
| <a id="source-hosting"></a>Source hosting and CI | Holds the git repository and the releases of whisper.cpp, and runs the workflow on its runners for amd64 and arm64 | GitHub, Inc. |
| <a id="container-registry"></a>Container registry | Serves the published images and the parent images a build pulls | Docker, Inc. |
| <a id="model-hosting"></a>Model hosting | Serves the ggml model files of whisper.cpp | Hugging Face, Inc. |
| <a id="speech-recognition"></a>Speech recognition software | whisper.cpp with `whisper-server` | ggml-org, open source project |
| <a id="package-distribution"></a>Package distribution | Delivers ffmpeg, dash, libcurl and the build tools that `$PKG_INSTALL` installs | Alpine Linux project, no company |
