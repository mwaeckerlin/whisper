# whisper-server of the latest release of whisper.cpp, for the CPU: every
# generation of vector extensions of amd64 and arm64 is compiled as its own
# backend, and the server loads the best one the processor supports at start.
FROM mwaeckerlin/very-base AS build
RUN $PKG_INSTALL build-base cmake curl curl-dev
RUN latest="$(curl -fsSI --retry 10 --retry-all-errors --retry-delay 10 https://github.com/ggml-org/whisper.cpp/releases/latest \
        | tr -d '\r' | sed -n 's|^[Ll]ocation:.*/tag/\([^[:space:]]*\).*|\1|p')" \
    && test -n "${latest}" \
    && curl -fL --retry 10 --retry-all-errors --retry-delay 10 -o /tmp/whisper.tar.gz \
         "https://github.com/ggml-org/whisper.cpp/archive/refs/tags/${latest}.tar.gz" \
    && mkdir -p /src \
    && tar -xzf /tmp/whisper.tar.gz --strip-components=1 -C /src
# SECURITY-WORKAROUND: whisper-server answers POST /load, which lets any client
# replace the model or stop the server; it sends Access-Control-Allow-Origin *,
# which lets any web page in a browser read its answers; and it keeps an upload
# in /tmp when ffmpeg cannot convert it. The build disables the route, drops the
# header and removes the files; each grep fails the build when whisper.cpp
# changed the line. Remove when whisper-server offers switches for the route
# and the header and cleans up itself. Review by 2027-01-01.
RUN sed -i 's|svr->Post(sparams.request_path + "/load"|if (false) svr->Post(sparams.request_path + "/load"|' /src/examples/server/server.cpp
RUN grep -q 'if (false) svr->Post(sparams.request_path + "/load"' /src/examples/server/server.cpp
RUN sed -i '/{"Access-Control-Allow-Origin", "\*"},/d' /src/examples/server/server.cpp
RUN ! grep -q 'Access-Control-Allow-Origin' /src/examples/server/server.cpp
RUN sed -i 's|const bool is_converted = convert_to_wav(temp_filename, error_resp, params.diarize);|& if (!is_converted) { std::remove(temp_filename.c_str()); std::remove((temp_filename + "_temp.wav").c_str()); }|' /src/examples/server/server.cpp
RUN grep -q 'std::remove((temp_filename + "_temp.wav").c_str()); }' /src/examples/server/server.cpp
RUN cmake -S /src -B /build -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DBUILD_SHARED_LIBS=ON \
      -DGGML_NATIVE=OFF -DGGML_BACKEND_DL=ON -DGGML_CPU_ALL_VARIANTS=ON -DGGML_BACKEND_DIR=/usr/lib/ggml \
      -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_SDL2=OFF
RUN cmake --build /build --target whisper-server -j "$(nproc)"
# the start program checks language codes with whisper_lang_id of libwhisper
COPY init.cpp /src/init.cpp
RUN g++ -Os -std=c++20 -Wall -Wextra -Werror -I/src/include -I/src/ggml/include \
      -o /build/init /src/init.cpp -L/build/bin -Wl,-rpath-link,/build/bin -lwhisper -lcurl
RUN strip -s /build/init
RUN mkdir -p /out/usr/bin /out/usr/lib/ggml
RUN cp /build/bin/whisper-server /build/init /out/usr/bin/
RUN cp -a /build/bin/libwhisper.so* /build/bin/libggml.so* /build/bin/libggml-base.so* /out/usr/lib/
RUN cp -a /build/bin/libggml-cpu-*.so /out/usr/lib/ggml/

# the runtime files with every shared library they load; /bin/sh is dash,
# because whisper-server runs ffmpeg through system(), which needs a shell
FROM mwaeckerlin/very-base AS collect
RUN $PKG_INSTALL ffmpeg dash libcurl libstdc++ libgomp ca-certificates-bundle
COPY --from=build /out/ /
RUN for f in /usr/bin/whisper-server /usr/bin/init /usr/bin/ffmpeg /usr/lib/ggml/*.so "$(command -v dash)"; do \
        ldd "${f}" || exit 1; \
    done > /tmp/ldd.txt
RUN for file in \
        /usr/bin/whisper-server /usr/bin/init /usr/bin/ffmpeg /usr/lib/ggml \
        /etc/ssl/certs/ca-certificates.crt \
        $(sed -n 's,.* \([^ ]*/lib/[^ ]*\) .*,\1,p' /tmp/ldd.txt | sort -u); \
    do \
        mkdir -p "/root/${file%/*}"; \
        cp -Lr "${file}" "/root/${file}"; \
    done
RUN mkdir -p /root/bin
RUN cp "$(command -v dash)" /root/bin/sh
RUN mkdir -p /root/models /root/tmp
RUN ${ALLOW_USER} /root/models
RUN chmod 1777 /root/tmp

FROM mwaeckerlin/scratch
ENV CONTAINERNAME="whisper" \
    PATH="/usr/bin" \
    WHISPER_MODEL="ggml-small-q5_1.bin" \
    WHISPER_MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main" \
    WHISPER_MODEL_DOWNLOAD="yes" \
    WHISPER_MODEL_RETRY_DELAYS="10 60 300" \
    WHISPER_LANGUAGE="auto" \
    WHISPER_THREADS=""
EXPOSE 8080
USER "${RUN_USER}"
# the first start downloads the model, so the start period covers a slow download
HEALTHCHECK --interval=10s --timeout=5s --start-period=15m --retries=3 \
    CMD ["/usr/bin/init", "--healthcheck"]
ENTRYPOINT ["/usr/bin/init"]
COPY --from=collect /root/ /
VOLUME /models
