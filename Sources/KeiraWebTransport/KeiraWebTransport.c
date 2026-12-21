#include "KeiraWebTransport.h"
#include <arpa/inet.h>
#include <curl/curl.h>
#include <pthread.h>
#include <string.h>

// Accept global unicast only. Reject special-use, transition, mapped and local
// ranges conservatively, including special allocations within global unicast.
static bool publicIP(int family, const uint8_t *p) {
    if (family == AF_INET) {
        switch (p[0]) {
            case 0: case 10: case 127: return false;
            case 100: return p[1] < 64 || p[1] >= 128;
            case 169: return p[1] != 254;
            case 172: return p[1] < 16 || p[1] >= 32;
            case 192: return p[1] != 168 && p[1] != 0 && p[1] != 88;
            case 198: return p[1] != 18 && p[1] != 19 && p[1] != 51;
            case 203: return p[1] != 0;
            default: return p[0] < 224;
        }
    }
    if (family != AF_INET6 || (p[0] & 0xe0) != 0x20) return false;
    if (p[0] == 0x20 && p[1] == 0x01 &&
        (p[2] < 2 || (p[2] == 0x0d && p[3] == 0xb8))) return false;
    if (p[0] == 0x20 && p[1] == 0x02) return false;
    return !(p[0] == 0x3f && p[1] == 0xff);
}

bool KeiraIsPublicAddress(const char *address) {
    uint8_t bytes[16];
    if (inet_pton(AF_INET, address, bytes) == 1) return publicIP(AF_INET, bytes);
    return inet_pton(AF_INET6, address, bytes) == 1 && publicIP(AF_INET6, bytes);
}

// Check each resolved destination at socket creation, including retries.
static curl_socket_t openPublic(void *unused, curlsocktype type, struct curl_sockaddr *peer) {
    if (type != CURLSOCKTYPE_IPCXN || peer->socktype != SOCK_STREAM) return CURL_SOCKET_BAD;
    if (peer->family == AF_INET && peer->addrlen >= sizeof(struct sockaddr_in)) {
        const struct sockaddr_in *v4 = (const void *)&peer->addr;
        if (ntohs(v4->sin_port) != 443 || !publicIP(AF_INET, (const void *)&v4->sin_addr))
            return CURL_SOCKET_BAD;
    } else if (peer->family == AF_INET6 && peer->addrlen >= sizeof(struct sockaddr_in6)) {
        const struct sockaddr_in6 *v6 = (const void *)&peer->addr;
        if (ntohs(v6->sin6_port) != 443 || v6->sin6_scope_id ||
            !publicIP(AF_INET6, v6->sin6_addr.s6_addr)) return CURL_SOCKET_BAD;
    } else return CURL_SOCKET_BAD;
    return socket(peer->family, peer->socktype, peer->protocol);
}

typedef struct {
    uint8_t *bytes;
    size_t capacity, count;
    void *token;
    bool (*cancelled)(void *);
} Transfer;

static size_t receiveBytes(char *data, size_t size, size_t count, void *context) {
    Transfer *t = context;
    if (!size || count > (t->capacity - t->count) / size || t->cancelled(t->token)) return 0;
    size_t length = size * count;
    memcpy(t->bytes + t->count, data, length);
    t->count += length;
    return length;
}

static int progress(void *context, curl_off_t a, curl_off_t b, curl_off_t c, curl_off_t d) {
    return ((Transfer *)context)->cancelled(((Transfer *)context)->token);
}

static pthread_once_t once = PTHREAD_ONCE_INIT;
static bool ready;
static void initialize(void) { ready = curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK; }

KeiraWebResponse KeiraWebGet(const char *url, const char *agent, uint8_t *buffer,
                             size_t capacity, void *token, bool (*cancelled)(void *)) {
    KeiraWebResponse response = {0};
    pthread_once(&once, initialize);
    if (!ready || cancelled(token) || strncmp(url, "https://", 8)) return response;
    CURL *handle = curl_easy_init();
    if (!handle) return response;
    Transfer t = {buffer, capacity, 0, token, cancelled};
    curl_off_t delay = 0;
    char *mime = NULL;
#define SET(option, value) if (curl_easy_setopt(handle, option, value) != CURLE_OK) goto done
    SET(CURLOPT_URL, url);
    SET(CURLOPT_USERAGENT, agent);
    SET(CURLOPT_PROXY, "");
    SET(CURLOPT_FOLLOWLOCATION, 0L);
    SET(CURLOPT_SSL_VERIFYPEER, 1L);
    SET(CURLOPT_SSL_VERIFYHOST, 2L);
    SET(CURLOPT_NOSIGNAL, 1L);
    SET(CURLOPT_CONNECTTIMEOUT, 4L);
    SET(CURLOPT_TIMEOUT, 10L);
    SET(CURLOPT_OPENSOCKETFUNCTION, openPublic);
    SET(CURLOPT_WRITEFUNCTION, receiveBytes);
    SET(CURLOPT_WRITEDATA, &t);
    SET(CURLOPT_XFERINFOFUNCTION, progress);
    SET(CURLOPT_XFERINFODATA, &t);
    SET(CURLOPT_NOPROGRESS, 0L);
#undef SET
    if (curl_easy_perform(handle) == CURLE_OK && !cancelled(token)) {
        curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &response.status);
        curl_easy_getinfo(handle, CURLINFO_RETRY_AFTER, &delay);
        curl_easy_getinfo(handle, CURLINFO_CONTENT_TYPE, &mime);
        if (mime) strlcpy(response.mimeType, mime, sizeof(response.mimeType));
        response.retryAfter = delay;
        response.length = t.count;
    }
done:
    curl_easy_cleanup(handle);
    return response;
}
