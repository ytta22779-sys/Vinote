/* Translated to Zig at build time with the `TranslateC` build step
 * (Zig 0.17 replaced the old @cImport builtin with this approach).
 *
 * SDL.h and cimgui.h cannot be fed to translate-c in the same translation
 * unit (the translator crashes on that combination), so the bindings are
 * split in three small modules:
 *   Imgui -> Dear ImGui through cimgui's C API
 *   Sdl   -> SDL2 (window, input, OpenGL context) + SQLite3
 *   Sys   -> OpenGL + libc helpers (time, stdio)
 *
 * CIMGUI_DEFINE_ENUMS_AND_STRUCTS makes cimgui.h self-contained C: it emits
 * its own enum typedefs and opaque forward declarations instead of relying
 * on imgui.h having been pre-included.
 */
#define CIMGUI_USE_SDL2 1
#define CIMGUI_USE_OPENGL3 1
#define CIMGUI_DEFINE_ENUMS_AND_STRUCTS 1

#include "cimgui.h"
#include "cimgui_impl.h"
