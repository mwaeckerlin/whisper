// Start program of mwaeckerlin/whisper: validates the WHISPER_* settings,
// downloads the model into /models once, answers the health check and
// replaces itself with whisper-server.

#include <curl/curl.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#include <whisper.h>

#include <atomic>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <vector>

namespace {

const std::string MODELS_DIR = "/models";
const char* const SERVER = "/usr/bin/whisper-server";
const char* const CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
const char* const PORT = "8080";
const char* const HEALTH_URL = "http://127.0.0.1:8080/health";
// the first four bytes of every ggml model file of whisper.cpp, read as little-endian uint32
constexpr std::uint32_t GGML_MAGIC = 0x67676d6c;

std::atomic<int> stop_signal{0};

void report(const std::string& text) {
    std::fprintf(stderr, "whisper: %s\n", text.c_str());
}

[[noreturn]] void fail(const std::string& text) {
    report(text);
    std::exit(1);
}

void exit_on_signal() {
    if (stop_signal.load() != 0) {
        report("stopped by signal " + std::to_string(stop_signal.load()));
        std::exit(128 + stop_signal.load());
    }
}

std::string quoted(const std::string& value) {
    return "\"" + value + "\"";
}

std::string env_or(const char* name, const char* fallback) {
    const char* value = std::getenv(name);
    return value ? std::string(value) : std::string(fallback);
}

bool is_alnum(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

bool is_number(const std::string& text) {
    if (text.empty() || text.size() > 9) return false;
    for (char c : text) {
        if (c < '0' || c > '9') return false;
    }
    return true;
}

bool ends_with(const std::string& text, const std::string& end) {
    return text.size() >= end.size() && text.compare(text.size() - end.size(), end.size(), end) == 0;
}

// a file name in /models: letters, digits, dot, underscore and hyphen, a letter
// or digit first, ending in .bin, no path and no ".."
std::string valid_model(const std::string& model) {
    bool ok = !model.empty() && model.size() <= 200 && is_alnum(model[0]) && ends_with(model, ".bin")
              && model.find("..") == std::string::npos;
    for (char c : model) {
        ok = ok && (is_alnum(c) || c == '.' || c == '_' || c == '-');
    }
    if (!ok) {
        fail("invalid WHISPER_MODEL: " + quoted(model)
             + "; expected the file name of a ggml model such as ggml-small-q5_1.bin (letters, digits, . _ -, ending in .bin)");
    }
    return model;
}

// an https address with a host, without user information, query, fragment and
// trailing slash, in the characters RFC 3986 allows for a path; the address is
// written into the log, and the file name is appended to it
std::string valid_url(const std::string& url) {
    static const std::string allowed = "-._~:/[]!$&'()*+,;=%";
    const std::string scheme = "https://";
    bool ok = url.rfind(scheme, 0) == 0 && url.size() > scheme.size() && url.size() <= 2000 && url.back() != '/';
    for (char c : url) {
        ok = ok && (is_alnum(c) || allowed.find(c) != std::string::npos);
    }
    if (ok) {
        const std::string authority = url.substr(scheme.size(), url.find('/', scheme.size()) - scheme.size());
        ok = !authority.empty() && authority[0] != ':';
    }
    if (!ok) {
        fail("invalid WHISPER_MODEL_URL: " + quoted(url)
             + "; expected an https:// address with a host, without user name, password, query and trailing slash");
    }
    return url;
}

bool valid_switch(const char* name, const std::string& value) {
    if (value == "yes") return true;
    if (value == "no") return false;
    fail(std::string("invalid ") + name + ": " + quoted(value) + "; expected yes or no");
}

// auto, or a language code of whisper.cpp of two or three small letters, such as de or en
std::string valid_language(const std::string& language) {
    if (language == "auto") return language;
    bool ok = language.size() >= 2 && language.size() <= 3;
    for (char c : language) {
        ok = ok && c >= 'a' && c <= 'z';
    }
    if (!ok || whisper_lang_id(language.c_str()) < 0) {
        fail("invalid WHISPER_LANGUAGE: " + quoted(language)
             + "; expected auto or a language code of whisper.cpp such as de or en");
    }
    return language;
}

// empty for the default of whisper-server, else a number from 1 to 1024
std::string valid_threads(const std::string& threads) {
    if (threads.empty()) return threads;
    if (!is_number(threads) || threads[0] == '0' || std::atoi(threads.c_str()) > 1024) {
        fail("invalid WHISPER_THREADS: " + quoted(threads) + "; expected a number from 1 to 1024, or empty");
    }
    return threads;
}

// the seconds to wait before each repeated download, separated by spaces;
// empty for no repetition
std::vector<int> valid_delays(const std::string& delays) {
    std::vector<int> result;
    std::istringstream words(delays);
    std::string word;
    bool ok = delays.find_first_not_of("0123456789 ") == std::string::npos;
    while (ok && words >> word) {
        ok = is_number(word) && std::atoi(word.c_str()) <= 86400;
        if (ok) result.push_back(std::atoi(word.c_str()));
    }
    if (!ok) {
        fail("invalid WHISPER_MODEL_RETRY_DELAYS: " + quoted(delays)
             + "; expected seconds from 0 to 86400 separated by spaces, such as 10 60 300, or empty");
    }
    return result;
}

// reads the first four bytes of a file: 1 a ggml model, 0 another file, -1 unreadable
int is_model_file(const std::string& path) {
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    unsigned char bytes[4] = {0, 0, 0, 0};
    ssize_t got = read(fd, bytes, sizeof bytes);
    close(fd);
    if (got < 0) return -1;
    if (got != 4) return 0;
    std::uint32_t magic = std::uint32_t(bytes[0]) | std::uint32_t(bytes[1]) << 8 | std::uint32_t(bytes[2]) << 16
                          | std::uint32_t(bytes[3]) << 24;
    return magic == GGML_MAGIC ? 1 : 0;
}

std::string readable_hint() {
    return "; make it readable by uid " + std::to_string(getuid()) + ", or remove it";
}

std::string writable_hint() {
    return "; the volume /models must be writable by uid " + std::to_string(getuid());
}

// true when the model file exists and is a ggml model; stops on a file that is none
bool model_present(const std::string& path) {
    struct stat info {};
    if (stat(path.c_str(), &info) != 0) {
        if (errno == ENOENT) return false;
        fail("cannot read " + path + ": " + std::strerror(errno) + readable_hint());
    }
    if (!S_ISREG(info.st_mode)) {
        fail(path + " is no regular file; remove it, and the next start downloads the model");
    }
    switch (is_model_file(path)) {
    case 1:
        report("using the model " + path + " (" + std::to_string(info.st_size) + " bytes), no download");
        return true;
    case 0:
        fail(path + " is no ggml model of whisper.cpp; remove the file, and the next start downloads it again");
    default:
        fail("cannot read " + path + ": " + std::strerror(errno) + readable_hint());
    }
}

struct Download {
    CURL* curl;
    int fd;
    int write_errno;
    int last_step;
};

size_t write_part(char* data, size_t size, size_t count, void* user) {
    auto* download = static_cast<Download*>(user);
    size_t length = size * count;
    size_t done = 0;
    while (done < length) {
        ssize_t written = write(download->fd, data + done, length - done);
        if (written < 0) {
            if (errno == EINTR) continue;
            download->write_errno = errno;
            return 0;
        }
        done += size_t(written);
    }
    return length;
}

int progress(void* user, curl_off_t total, curl_off_t now, curl_off_t, curl_off_t) {
    if (stop_signal.load() != 0) return 1;
    auto* download = static_cast<Download*>(user);
    // the body of a redirect is no part of the model
    long status = 0;
    curl_easy_getinfo(download->curl, CURLINFO_RESPONSE_CODE, &status);
    if (status == 200 && total > 0) {
        int step = int(now * 10 / total);
        if (step > download->last_step) {
            download->last_step = step;
            report("download " + std::to_string(step * 10) + "% of " + std::to_string(total) + " bytes");
        }
    }
    return 0;
}

void on_signal(int number) {
    stop_signal.store(number);
}

// one transfer of url into the part file, from its first byte; true when the
// transfer completed, false when a repetition may succeed; stops the container
// on an error that a repetition cannot cure and on a stop signal
bool download_once(const std::string& url, const std::string& part) {
    int fd = open(part.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) fail("cannot write " + part + ": " + std::strerror(errno) + writable_hint());
    char error[CURL_ERROR_SIZE] = "";
    CURL* curl = curl_easy_init();
    if (!curl) fail("libcurl could not be initialised");
    Download download{curl, fd, 0, -1};
    curl_easy_setopt(curl, CURLOPT_URL, url.c_str());
    curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "https");
    curl_easy_setopt(curl, CURLOPT_REDIR_PROTOCOLS_STR, "https");
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(curl, CURLOPT_MAXREDIRS, 10L);
    curl_easy_setopt(curl, CURLOPT_FAILONERROR, 1L);
    curl_easy_setopt(curl, CURLOPT_CAINFO, CA_BUNDLE);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 30L);
    // a transfer below 1 kB/s for two minutes counts as stalled
    curl_easy_setopt(curl, CURLOPT_LOW_SPEED_LIMIT, 1024L);
    curl_easy_setopt(curl, CURLOPT_LOW_SPEED_TIME, 120L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_USERAGENT, "mwaeckerlin/whisper");
    curl_easy_setopt(curl, CURLOPT_ERRORBUFFER, error);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, write_part);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, &download);
    curl_easy_setopt(curl, CURLOPT_NOPROGRESS, 0L);
    curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, progress);
    curl_easy_setopt(curl, CURLOPT_XFERINFODATA, &download);
    CURLcode result = curl_easy_perform(curl);
    long status = 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
    curl_easy_cleanup(curl);
    bool synced = fsync(fd) == 0;
    int sync_errno = errno;
    close(fd);
    const std::string failed = "download of " + url + " failed: ";
    if (download.write_errno != 0 || !synced) {
        unlink(part.c_str());
        fail(failed + "cannot write " + part + ": " + std::strerror(download.write_errno ? download.write_errno : sync_errno)
             + writable_hint());
    }
    if (result == CURLE_OK) return true;
    unlink(part.c_str());
    exit_on_signal();
    if (result == CURLE_HTTP_RETURNED_ERROR && status != 408 && status != 429 && status < 500) {
        fail(failed + "the server answered HTTP " + std::to_string(status)
             + "; check that WHISPER_MODEL names a file of WHISPER_MODEL_URL");
    }
    report(failed + (error[0] ? error : curl_easy_strerror(result)));
    return false;
}

// waits the seconds, or until a signal arrives
void pause_for(int seconds) {
    unsigned left = unsigned(seconds);
    while (left > 0 && stop_signal.load() == 0) {
        left = sleep(left);
    }
    exit_on_signal();
}

// downloads url into path through a part file in the same directory, renamed
// only after the transfer and the check of the model header succeeded; a
// failed transfer is repeated from its first byte after each delay
void download_model(const std::string& url, const std::string& path, const std::string& part,
                    const std::vector<int>& delays) {
    report("downloading " + url + " into " + path);
    for (size_t attempt = 0; !download_once(url, part); ++attempt) {
        if (attempt >= delays.size()) {
            fail("download of " + url + " failed after " + std::to_string(attempt + 1)
                 + " attempts; without network access, put the file into the volume /models");
        }
        report("repeating the download in " + std::to_string(delays[attempt]) + " seconds, attempt "
               + std::to_string(attempt + 2) + " of " + std::to_string(delays.size() + 1));
        pause_for(delays[attempt]);
    }
    if (is_model_file(part) != 1) {
        unlink(part.c_str());
        fail("download of " + url + " failed: the file is no ggml model of whisper.cpp"
             + "; check that WHISPER_MODEL_URL serves the model files of whisper.cpp");
    }
    if (rename(part.c_str(), path.c_str()) != 0) {
        int rename_errno = errno;
        unlink(part.c_str());
        fail("cannot rename " + part + " to " + path + ": " + std::strerror(rename_errno) + writable_hint());
    }
    report("downloaded " + path);
}

// the model in /models, downloaded under a lock when it is missing, so that
// two containers on the same volume download it once; the lock file stays
void provide_model(const std::string& model, const std::string& url, bool download, const std::vector<int>& delays) {
    const std::string path = MODELS_DIR + "/" + model;
    if (model_present(path)) return;
    if (!download) {
        fail("the model " + model + " is not in " + MODELS_DIR
             + " and WHISPER_MODEL_DOWNLOAD=no forbids its download; put the file into the volume or set WHISPER_MODEL_DOWNLOAD=yes");
    }
    const std::string lock = MODELS_DIR + "/." + model + ".lock";
    int lock_fd = open(lock.c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0644);
    if (lock_fd < 0) fail("cannot write " + lock + ": " + std::strerror(errno) + writable_hint());
    report("waiting for the lock " + lock);
    while (flock(lock_fd, LOCK_EX) != 0) {
        if (errno != EINTR) fail("cannot lock " + lock + ": " + std::strerror(errno));
        exit_on_signal();
    }
    if (!model_present(path)) {
        download_model(url + "/" + model, path, MODELS_DIR + "/." + model + ".part", delays);
    }
    close(lock_fd);
}

int healthcheck() {
    CURL* curl = curl_easy_init();
    if (!curl) return 1;
    curl_easy_setopt(curl, CURLOPT_URL, HEALTH_URL);
    curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "http");
    curl_easy_setopt(curl, CURLOPT_NOPROXY, "*");
    curl_easy_setopt(curl, CURLOPT_FAILONERROR, 1L);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, 4L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, +[](char*, size_t size, size_t count, void*) { return size * count; });
    CURLcode result = curl_easy_perform(curl);
    long status = 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
    curl_easy_cleanup(curl);
    return result == CURLE_OK && status == 200 ? 0 : 1;
}

}  // namespace

int main(int argc, char** argv) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT) != CURLE_OK) fail("libcurl could not be initialised");
    if (argc == 2 && std::string(argv[1]) == "--healthcheck") return healthcheck();
    if (argc != 1) fail("usage: init [--healthcheck]");

    // without SA_RESTART, so that a stop interrupts the wait for the lock and between attempts
    struct sigaction action {};
    action.sa_handler = on_signal;
    sigemptyset(&action.sa_mask);
    sigaction(SIGTERM, &action, nullptr);
    sigaction(SIGINT, &action, nullptr);

    const std::string model = valid_model(env_or("WHISPER_MODEL", ""));
    const std::string url = valid_url(env_or("WHISPER_MODEL_URL", ""));
    const bool download = valid_switch("WHISPER_MODEL_DOWNLOAD", env_or("WHISPER_MODEL_DOWNLOAD", ""));
    const std::vector<int> delays = valid_delays(env_or("WHISPER_MODEL_RETRY_DELAYS", ""));
    const std::string language = valid_language(env_or("WHISPER_LANGUAGE", ""));
    const std::string threads = valid_threads(env_or("WHISPER_THREADS", ""));

    provide_model(model, url, download, delays);
    curl_global_cleanup();

    const std::string path = MODELS_DIR + "/" + model;
    std::vector<std::string> args = {SERVER,
                                     "--model", path,
                                     "--host", "0.0.0.0",
                                     "--port", PORT,
                                     "--inference-path", "/v1/audio/transcriptions",
                                     "--convert",
                                     "--tmp-dir", "/tmp",
                                     "--language", language};
    if (!threads.empty()) {
        args.push_back("--threads");
        args.push_back(threads);
    }
    std::vector<char*> argv_server;
    for (auto& arg : args) argv_server.push_back(arg.data());
    argv_server.push_back(nullptr);
    // whisper-server, as process 1, ignores a stop until it has loaded the model
    exit_on_signal();
    execv(SERVER, argv_server.data());
    fail(std::string("cannot start ") + SERVER + ": " + std::strerror(errno));
}
