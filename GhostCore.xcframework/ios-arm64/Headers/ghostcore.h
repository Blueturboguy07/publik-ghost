#ifndef GHOSTCORE_H
#define GHOSTCORE_H
#include <stdbool.h>
#include <stdint.h>

// Each call returns NULL on success, or a "code|message" string.
// Free the string with ghost_free_string.
// Codes: unreachable, pairing, devmode, image, lost, invalid.

char *ghost_connect(const char *pairing_path, const char *host, uint16_t port,
                    const char *image_dir);
char *ghost_set(double latitude, double longitude);
char *ghost_clear(void);
void ghost_disconnect(void);
bool ghost_is_connected(void);
void ghost_free_string(char *s);

// Pairing on iOS 27: the iPhone connects to the app.
// ghost_pair_open returns "ok|port\nname\nkey=value..." or "code|message".
// ghost_pair_wait blocks until the iPhone pairs; NULL on success.
char *ghost_pair_open(const char *name);
char *ghost_pair_wait(const char *pairing_path);
char *ghost_pair_pin(void);
char *ghost_pair_note(void);
void ghost_pair_cancel(void);

// The tunnel through the WireGuard app, for an install that cannot start its own.
// `keys` is the file that holds this install's keys; the call makes it.
// ghost_loopback_config returns "ok|text" or "code|message".
char *ghost_loopback_config(const char *keys);
char *ghost_loopback_start(const char *keys);

#endif
