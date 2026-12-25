//  InputLayout.c
//  See InputLayout.h and input-layouts/SCHEMA.md ("How a layout acts").

#include "InputLayout.h"

#include <string.h>

typedef struct { const char *name; uint32_t bit; } NamedBit;
typedef struct { const char *name; uint8_t code; } NamedCode;

// Moonlight's button flags (Limelight.h), by SCHEMA.md's names
static const NamedBit Buttons[] = {
    {"a", 0x1000}, {"b", 0x2000}, {"x", 0x4000}, {"y", 0x8000},
    {"up", 0x0001}, {"down", 0x0002}, {"left", 0x0004}, {"right", 0x0008},
    {"start", 0x0010}, {"back", 0x0020}, {"ls", 0x0040}, {"rs", 0x0080},
    {"lb", 0x0100}, {"rb", 0x0200}, {"guide", 0x0400},
    {"paddle1", 0x010000}, {"paddle2", 0x020000}, {"paddle3", 0x040000}, {"paddle4", 0x080000},
    {"touchpad", 0x100000}, {"misc", 0x200000},
    {"lt", IL_LT}, {"rt", IL_RT},
};

// The Star Citizen bridge's key names (SCInputSender), Windows VK codes
static const NamedCode Keys[] = {
    {"np_add", 0x6B}, {"np_subtract", 0x6D}, {"np_multiply", 0x6A}, {"np_divide", 0x6F}, {"np_period", 0x6E},
    {"space", 0x20}, {"tab", 0x09}, {"enter", 0x0D}, {"escape", 0x1B}, {"backspace", 0x08},
    {"up", 0x26}, {"down", 0x28}, {"left", 0x25}, {"right", 0x27},
    {"home", 0x24}, {"end", 0x23}, {"pgup", 0x21}, {"pgdn", 0x22}, {"insert", 0x2D}, {"delete", 0x2E},
    {"comma", 0xBC}, {"period", 0xBE}, {"slash", 0xBF}, {"semicolon", 0xBA}, {"apostrophe", 0xDE},
    {"lbracket", 0xDB}, {"rbracket", 0xDD}, {"backslash", 0xDC}, {"minus", 0xBD}, {"equals", 0xBB}, {"grave", 0xC0},
    {"capslock", 0x14}, {"pause", 0x13}, {"print", 0x2C}, {"scrolllock", 0x91},
    {"lshift", 0xA0}, {"rshift", 0xA1}, {"lctrl", 0xA2}, {"rctrl", 0xA3}, {"lalt", 0xA4}, {"ralt", 0xA5},
    {"lwin", 0x5B}, {"rwin", 0x5C},
};

static const NamedCode Mice[] = { {"left", 1}, {"middle", 2}, {"right", 3}, {"x1", 4}, {"x2", 5} };

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

uint32_t il_button_named(const char *name) {
    for (unsigned i = 0; i < COUNT(Buttons); i++) if (strcmp(name, Buttons[i].name) == 0) return Buttons[i].bit;
    return 0;
}

uint8_t il_key_named(const char *name) {
    size_t n = strlen(name);
    if (n == 1 && name[0] >= 'a' && name[0] <= 'z') return (uint8_t)(0x41 + name[0] - 'a');
    if (n == 1 && name[0] >= '0' && name[0] <= '9') return (uint8_t)(0x30 + name[0] - '0');
    if ((n == 2 || n == 3) && name[0] == 'f' && name[1] >= '1' && name[1] <= '9') {
        int f = name[1] - '0';
        if (n == 3) { if (name[2] < '0' || name[2] > '9') return 0; f = f * 10 + name[2] - '0'; }
        return (f >= 1 && f <= 12) ? (uint8_t)(0x6F + f) : 0;
    }
    if (n == 4 && strncmp(name, "np_", 3) == 0 && name[3] >= '0' && name[3] <= '9') return (uint8_t)(0x60 + name[3] - '0');
    for (unsigned i = 0; i < COUNT(Keys); i++) if (strcmp(name, Keys[i].name) == 0) return Keys[i].code;
    return 0;
}

uint8_t il_mouse_named(const char *name) {
    for (unsigned i = 0; i < COUNT(Mice); i++) if (strcmp(name, Mice[i].name) == 0) return Mice[i].code;
    return 0;
}

static uint8_t ModBit(uint8_t vk) {
    switch (vk) {
        case 0xA0: case 0xA1: return 0x01;
        case 0xA2: case 0xA3: return 0x02;
        case 0xA4: case 0xA5: return 0x04;
        case 0x5B: case 0x5C: return 0x08;
        default: return 0;
    }
}

// Calls each(part) for every "+"-separated part of s; false as soon as one returns false
static bool EachPart(const char *s, bool (*each)(const char *part, void *ctx), void *ctx) {
    char part[32];
    if (!*s) return false;
    for (;;) {
        const char *plus = strchr(s, '+');
        size_t n = plus ? (size_t)(plus - s) : strlen(s);
        if (n == 0 || n >= sizeof(part)) return false;
        memcpy(part, s, n); part[n] = 0;
        if (!each(part, ctx)) return false;
        if (!plus) return true;
        s = plus + 1;
    }
}

static bool AddPad(const char *part, void *ctx) {
    uint32_t bit = il_button_named(part);
    ((ILBinding *)ctx)->pad |= bit;
    return bit != 0;
}

static bool AddKey(const char *part, void *ctx) {
    ILBinding *b = ctx;
    uint8_t vk = il_key_named(part);
    if (!vk || b->nkeys >= IL_MAX_KEYS) return false;
    b->keys[b->nkeys++] = vk;
    b->mods |= ModBit(vk);
    return true;
}

bool il_binding_pad(ILBinding *b, const char *names) {
    memset(b, 0, sizeof(*b));
    b->kind = IL_PAD;
    return EachPart(names, AddPad, b);
}

bool il_binding_key(ILBinding *b, const char *combo) {
    memset(b, 0, sizeof(*b));
    b->kind = IL_KEY;
    return EachPart(combo, AddKey, b);
}

bool il_binding_mouse(ILBinding *b, const char *name) {
    memset(b, 0, sizeof(*b));
    b->kind = IL_MOUSE;
    b->mouse = il_mouse_named(name);
    return b->mouse != 0;
}

void il_binding_none(ILBinding *b) {
    memset(b, 0, sizeof(*b));
    b->kind = IL_NONE;
}

void il_layout_init(ILLayout *l) {
    memset(l, 0, sizeof(*l));
}

int il_layout_add_layer(ILLayout *l, uint32_t hold) {
    if (l->nlayers >= IL_MAX_LAYERS || hold == 0) return -1;
    l->nlayers++;
    memset(&l->layer[l->nlayers], 0, sizeof(ILLayer));
    l->layer[l->nlayers].hold = hold;
    return l->nlayers;
}

void il_state_reset(ILState *s) {
    memset(s, 0, sizeof(*s));
}

static int LayerHeldBy(const ILLayout *l, uint32_t bit) {
    for (int k = 1; k <= l->nlayers; k++) if (l->layer[k].hold == bit) return k;
    return 0;
}

// What source i does in layer top: the layer's binding, else the base's (IL_PASS: itself)
static ILBinding Resolve(const ILLayout *l, int top, int i) {
    ILBinding b = l->layer[top].bind[i];
    return b.kind == IL_PASS ? l->layer[0].bind[i] : b;
}

static void Press(ILState *s, const ILBinding *b, const ILSink *sink, bool down) {
    if (b->kind == IL_KEY) {
        for (int j = 0; j < b->nkeys; j++) {
            int i = down ? j : b->nkeys - 1 - j;    // down in order, up in reverse
            uint8_t vk = b->keys[i];
            if (down ? s->keyCount[vk]++ == 0 : (s->keyCount[vk] > 0 && --s->keyCount[vk] == 0)) {
                if (sink && sink->key) sink->key(sink->ctx, vk, down, b->mods);
            }
        }
    } else if (b->kind == IL_MOUSE) {
        uint8_t m = b->mouse & 7;
        if (down ? s->mouseCount[m]++ == 0 : (s->mouseCount[m] > 0 && --s->mouseCount[m] == 0)) {
            if (sink && sink->mouse) sink->mouse(sink->ctx, m, down);
        }
    }
}

void il_map(const ILLayout *l, ILState *s, uint32_t buttons, uint8_t lt, uint8_t rt,
            uint32_t *outButtons, uint8_t *outLt, uint8_t *outRt, const ILSink *sink) {
    uint32_t now = buttons & ~(IL_LT | IL_RT);
    if (lt >= IL_TRIGGER_ON) now |= IL_LT;
    if (rt >= IL_TRIGGER_ON) now |= IL_RT;

    // Releases first: each source lets go of what it pressed, whatever layer is on now
    uint32_t released = s->prev & ~now;
    for (int i = 0; i < IL_SOURCES; i++) {
        uint32_t bit = 1u << i;
        if (!(released & bit)) continue;
        int k = LayerHeldBy(l, bit);
        if (k) {
            int d = 0;
            for (int j = 0; j < s->depth; j++) if (s->stack[j] != k) s->stack[d++] = s->stack[j];
            s->depth = d;
        } else {
            Press(s, &s->latched[i], sink, false);
        }
        memset(&s->latched[i], 0, sizeof(ILBinding));
    }

    // Then presses: layer holds before other buttons, so a hold and a button pressed together
    // reach the layer
    uint32_t pressed = now & ~s->prev;
    for (int i = 0; i < IL_SOURCES; i++) {
        uint32_t bit = 1u << i;
        if (!(pressed & bit)) continue;
        int k = LayerHeldBy(l, bit);
        if (k && s->depth < IL_MAX_LAYERS) s->stack[s->depth++] = (int8_t)k;
        if (k) il_binding_none(&s->latched[i]);
    }
    int top = s->depth ? s->stack[s->depth - 1] : 0;
    for (int i = 0; i < IL_SOURCES; i++) {
        uint32_t bit = 1u << i;
        if (!(pressed & bit) || LayerHeldBy(l, bit)) continue;
        s->latched[i] = Resolve(l, top, i);
        Press(s, &s->latched[i], sink, true);
    }
    s->prev = now;

    // A source latched as IL_PASS sends itself; a trigger that does keeps its analog value, and
    // so does one below IL_TRIGGER_ON that the layer on now leaves unbound (IL_LT is source 22, IL_RT 23)
    uint32_t out = 0;
    bool ltRaw = !(now & IL_LT) && !LayerHeldBy(l, IL_LT) && Resolve(l, top, 22).kind == IL_PASS;
    bool rtRaw = !(now & IL_RT) && !LayerHeldBy(l, IL_RT) && Resolve(l, top, 23).kind == IL_PASS;
    for (int i = 0; i < IL_SOURCES; i++) {
        uint32_t bit = 1u << i;
        if (!(now & bit)) continue;
        const ILBinding *b = &s->latched[i];
        if (b->kind == IL_PAD) out |= b->pad;
        else if (b->kind == IL_PASS && bit == IL_LT) ltRaw = true;
        else if (b->kind == IL_PASS && bit == IL_RT) rtRaw = true;
        else if (b->kind == IL_PASS) out |= bit;
    }
    *outLt = (out & IL_LT) ? 0xFF : ltRaw ? lt : 0;
    *outRt = (out & IL_RT) ? 0xFF : rtRaw ? rt : 0;
    *outButtons = out & ~(IL_LT | IL_RT);
}

void il_release_all(ILState *s, const ILSink *sink) {
    for (int vk = 0; vk < 256; vk++) {
        if (s->keyCount[vk] && sink && sink->key) sink->key(sink->ctx, (uint8_t)vk, false, 0);
    }
    for (int m = 0; m < 8; m++) {
        if (s->mouseCount[m] && sink && sink->mouse) sink->mouse(sink->ctx, (uint8_t)m, false);
    }
    il_state_reset(s);
}
