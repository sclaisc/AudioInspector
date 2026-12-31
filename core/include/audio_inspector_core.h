#ifndef AUDIO_INSPECTOR_CORE_H
#define AUDIO_INSPECTOR_CORE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/** Analyze an audio file and return a UTF-8 JSON result. Caller must free with ai_free_string. */
char *ai_analyze_json(const char *path);

/** Read normalized tags + mojibake repair candidates as UTF-8 JSON. Caller must free with ai_free_string. */
char *ai_read_tags_json(const char *path);

/** Write updated tags (JSON object mapping rawKey -> newString) for FLAC or MP3.
 *  If `overwrite` is false, saves a `<stem> (fixed).<ext>` copy beside the original.
 *  Returns UTF-8 JSON `{ "ok": true, "path": "..." }` or `{ "ok": false, "error": "..." }`.
 *  Caller must free with ai_free_string. */
char *ai_write_tags_json(const char *path, const char *updates_json, bool overwrite);

/** Free a string returned by any ai_* function. */
void ai_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif
