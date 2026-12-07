#include "zwei.h"
#include <string.h>

typedef struct lua_State lua_State;
extern lua_State *luaL_newstate(void);
extern int luaL_loadbufferx(lua_State *, const char *, size_t, const char *, const char *);
extern const char *lua_tolstring(lua_State *, int, size_t *);
extern void lua_close(lua_State *);

char *zwei_lua_syntax(const char *source, size_t len) {
    lua_State *lua = luaL_newstate();
    if (!lua) return NULL;
    const char *message = luaL_loadbufferx(lua, source, len, "=buffer", "t")
        ? lua_tolstring(lua, -1, NULL) : NULL;
    char *copy = message ? strdup(message) : NULL;
    lua_close(lua);
    return copy;
}
