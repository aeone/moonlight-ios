//  InputLayout.h
//  The input layer: maps a pad's buttons through a layout (input-layouts/SCHEMA.md) just before the
//  pad state goes to the stream. Plain C with no Apple headers, so lute can build and test it
//  (wow-helper/tests/test_input_layouts.py compiles input-layouts/tests/test_engine.c with it).
//  The Android twin is com.limelight.binding.input.layout.InputLayout; keep the two in step.

#ifndef InputLayout_h
#define InputLayout_h

#include <stdbool.h>
#include <stdint.h>

// Sources are Moonlight's button flags (A_FLAG 0x1000 ... MISC_FLAG 0x200000), plus the two
// triggers as buttons on bits of their own. IL_LT/IL_RT as a pad target means "pulled all the way".
#define IL_LT          (1u << 22)
#define IL_RT          (1u << 23)
#define IL_SOURCES     24
#define IL_MAX_LAYERS  8     // hold layers, besides the base
#define IL_MAX_KEYS    4     // keys in one combo ("lctrl+lshift+f")
#define IL_TRIGGER_ON  64    // a trigger counts as pressed from this far (0-255)

typedef enum {
    IL_PASS = 0,   // not bound: the button sends itself (in a layer: whatever the base says)
    IL_NONE,       // bound to nothing: the button is swallowed
    IL_PAD,        // other pad buttons (pad: a mask of flags, IL_LT/IL_RT included)
    IL_KEY,        // keyboard keys (Windows VK codes), held together
    IL_MOUSE,      // a mouse button (Moonlight's BUTTON_LEFT 1 ... BUTTON_X2 5)
} ILKind;

typedef struct {
    uint8_t kind;               // ILKind
    uint8_t nkeys;
    uint8_t mods;               // MODIFIER_SHIFT 1 | CTRL 2 | ALT 4 | META 8, from the combo's modifier keys
    uint8_t mouse;
    uint32_t pad;
    uint8_t keys[IL_MAX_KEYS];
} ILBinding;

typedef struct {
    uint32_t hold;              // the source that holds this layer on (0 for the base)
    ILBinding bind[IL_SOURCES];
} ILLayer;

typedef struct {
    int nlayers;                // hold layers in use, 0..IL_MAX_LAYERS
    ILLayer layer[IL_MAX_LAYERS + 1];   // [0] is the base
} ILLayout;

// One controller's state while a layout is in use. Zero it to start (il_state_reset).
typedef struct {
    uint32_t prev;                      // sources pressed last time
    int depth;
    int8_t stack[IL_MAX_LAYERS];        // held layers, most recent last
    ILBinding latched[IL_SOURCES];      // what each pressed source turned into when it went down
    uint8_t keyCount[256];
    uint8_t mouseCount[8];
} ILState;

// Where key and mouse output goes (the stream on iOS; a recorder in the tests)
typedef struct {
    void (*key)(void *ctx, uint8_t vk, bool down, uint8_t mods);
    void (*mouse)(void *ctx, uint8_t button, bool down);
    void *ctx;
} ILSink;

// Building a layout (the app's JSON loader calls these). Names are SCHEMA.md's.
void il_layout_init(ILLayout *l);
int il_layout_add_layer(ILLayout *l, uint32_t hold);          // the new layer's index, or -1
uint32_t il_button_named(const char *name);                    // a source bit, or 0 if unknown
uint8_t il_key_named(const char *name);                        // a VK code, or 0 if unknown
uint8_t il_mouse_named(const char *name);                      // BUTTON_*, or 0 if unknown
// "b" or "lb+rb" -> IL_PAD; false if a name is unknown
bool il_binding_pad(ILBinding *b, const char *names);
// "f", "lctrl+f" -> IL_KEY; false if a name is unknown or there are too many keys
bool il_binding_key(ILBinding *b, const char *combo);
bool il_binding_mouse(ILBinding *b, const char *name);
void il_binding_none(ILBinding *b);

void il_state_reset(ILState *s);

// One pad update through the layout: buttons and triggers in, buttons and triggers out, key and
// mouse changes to the sink. Sticks are not touched (they go to the stream as they are).
void il_map(const ILLayout *l, ILState *s, uint32_t buttons, uint8_t lt, uint8_t rt,
            uint32_t *outButtons, uint8_t *outLt, uint8_t *outRt, const ILSink *sink);

// Lets go of every key and mouse button the layout holds down, and forgets the state.
void il_release_all(ILState *s, const ILSink *sink);

#endif
