#pragma once
#include <curl/curl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Bounded in-memory response. Both the URL and POST bytes are borrowed only
// during the synchronous call, which runs on a background task.
typedef struct {
    char *bytes;
    size_t length;
    long status;
    long retry_after;
    int (*cancelled)(void);
} MTResponse;

static inline size_t mt_receive(char *data, size_t size, size_t count, void *context) {
    MTResponse *response = context;
    if (!size || count > (1024 * 1024 - response->length) / size) return 0;
    size_t length = size * count;
    char *bytes = realloc(response->bytes, response->length + length);
    if (!bytes) return 0;
    memcpy(bytes + response->length, data, length);
    response->bytes = bytes;
    response->length += length;
    return length;
}

static inline int mt_stop(void *context, curl_off_t a, curl_off_t b, curl_off_t c, curl_off_t d) {
    return ((MTResponse *)context)->cancelled();
}

static inline int mt_translate(const char *url, const char *socket, const void *body, long length, MTResponse *response) {
    CURL *handle = curl_easy_init();
    if (!handle) return 0;
    CURLcode result = CURLE_FAILED_INIT;
    curl_off_t retry = 0;
    struct curl_slist *headers = NULL;
#define MT_OPTION(name, value) if (curl_easy_setopt(handle, name, value) != CURLE_OK) goto cleanup
    MT_OPTION(CURLOPT_URL, url);
    if (socket && *socket) {
        // Local inference must never use a network proxy or TCP fallback.
        MT_OPTION(CURLOPT_PROXY, "");
        MT_OPTION(CURLOPT_UNIX_SOCKET_PATH, socket);
        headers = curl_slist_append(NULL, "Content-Type: application/json");
        if (!headers) goto cleanup;
        MT_OPTION(CURLOPT_HTTPHEADER, headers);
    }
    MT_OPTION(CURLOPT_POSTFIELDSIZE, length);
    MT_OPTION(CURLOPT_POSTFIELDS, body);
    MT_OPTION(CURLOPT_TIMEOUT, (socket && *socket) ? 45L : 15L);
    MT_OPTION(CURLOPT_NOSIGNAL, 1L);
    MT_OPTION(CURLOPT_FOLLOWLOCATION, 0L);
    MT_OPTION(CURLOPT_USERAGENT, "MeetingTrans/0.3 (macOS)");
    MT_OPTION(CURLOPT_WRITEFUNCTION, mt_receive);
    MT_OPTION(CURLOPT_WRITEDATA, response);
    MT_OPTION(CURLOPT_XFERINFOFUNCTION, mt_stop);
    MT_OPTION(CURLOPT_XFERINFODATA, response);
    MT_OPTION(CURLOPT_NOPROGRESS, 0L);
#undef MT_OPTION
    result = curl_easy_perform(handle);
    curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &response->status);
    if (curl_easy_getinfo(handle, CURLINFO_RETRY_AFTER, &retry) == CURLE_OK)
        response->retry_after = (long)retry;
cleanup:
    curl_easy_cleanup(handle);
    curl_slist_free_all(headers);
    return result == CURLE_OK;
}
