#ifndef ZWEI_H
#define ZWEI_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef char *(*zwei_host_fn)(const char *op, const char *args);

int zwei_init(zwei_host_fn host);
char *zwei_call(const char *method, const char *args);
void zwei_free(char *p);
void zwei_pump(void);
void zwei_shutdown(void);
const uint8_t *zwei_draw(const char *target, double w, double h, double dt, size_t *len, bool *more);
char *zwei_lua_syntax(const char *source, size_t len);

#endif
