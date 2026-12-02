- 2026-12-02 **0.1.1**
    - First image on Docker Hub: the test of a stop during the start no longer depends on the speed of the model download, which stopped the publication of 0.1.0

- 2026-12-02 **0.1.0**
    - Speech to text on the OpenAI route `/v1/audio/transcriptions`, with whisper.cpp of its latest release, on the CPU of amd64 and arm64
    - The multilingual model `ggml-small-q5_1.bin` is downloaded once into the volume `/models` at the first start; another model is chosen by setting, and a model in the volume starts without internet
    - Audio in every format ffmpeg reads, the spoken language detected per request
    - No route to load another model, no header that lets a web page read the answers, and no upload left behind in `/tmp`
