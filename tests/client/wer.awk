# Word error rate in percent of a transcript against its reference text:
# awk -v ref="<reference>" -v hyp="<transcript>" -f wer.awk
# Both texts are compared in lower case, without punctuation.

function normalize(text) {
    text = tolower(text)
    gsub(/ä|Ä/, "ae", text)
    gsub(/ö|Ö/, "oe", text)
    gsub(/ü|Ü/, "ue", text)
    gsub(/ß/, "ss", text)
    gsub(/[^a-z0-9]+/, " ", text)
    return text
}

BEGIN {
    r = split(normalize(ref), R, " ")
    h = split(normalize(hyp), H, " ")
    if (r == 0) {
        print "wer.awk: empty reference" > "/dev/stderr"
        exit 2
    }
    for (i = 0; i <= r; i++) D[i, 0] = i
    for (j = 0; j <= h; j++) D[0, j] = j
    for (i = 1; i <= r; i++) {
        for (j = 1; j <= h; j++) {
            best = D[i - 1, j - 1] + (R[i] == H[j] ? 0 : 1)
            if (D[i - 1, j] + 1 < best) best = D[i - 1, j] + 1
            if (D[i, j - 1] + 1 < best) best = D[i, j - 1] + 1
            D[i, j] = best
        }
    }
    printf "%.1f\n", 100 * D[r, h] / r
}
