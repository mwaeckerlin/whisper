# Test client: speaks the sentences of en.txt and de.txt with espeak-ng into
# WAV files at build time, converts the German one into WebM with Opus, the
# format a browser records, and posts them with curl; wer.awk computes the
# word error rate of a transcript.
FROM alpine
RUN apk add --no-cache espeak-ng ffmpeg curl jq
COPY en.txt de.txt wer.awk /samples/
RUN espeak-ng -v en-us -s 140 -f /samples/en.txt -w /samples/en.wav
RUN espeak-ng -v de -s 140 -f /samples/de.txt -w /samples/de.wav
RUN ffmpeg -hide_banner -loglevel error -i /samples/de.wav -c:a libopus -b:a 32k /samples/de.webm
USER 65534:65534
ENTRYPOINT ["sleep", "infinity"]
