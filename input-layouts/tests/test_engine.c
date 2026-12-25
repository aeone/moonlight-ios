// Tests for the iOS app's mapping step, Limelight/Input/InputLayout.c. Built and run on lute by
// wow-helper/tests/test_input_layouts.py (so tools/check.sh runs them):
//
//   cc -std=c99 -Wall -Werror -I Limelight/Input input-layouts/tests/test_engine.c Limelight/Input/InputLayout.c
//   ./a.out                  run the tests
//   ./a.out --key NAME...    print each key name's VK code (0: unknown), for the name cross-check
//   ./a.out --button NAME... print each button name's flag
#include "InputLayout.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { A = 0x1000, B = 0x2000, X = 0x4000, Y = 0x8000, UP = 0x1, LB = 0x100, RB = 0x200, BACK = 0x20 };

static char events[1024];
static int failures;

static void key(void *ctx, uint8_t vk, bool down, uint8_t mods) {
    (void)ctx;
    char e[32];
    snprintf(e, sizeof e, "k%02X%s/%d ", vk, down ? "d" : "u", mods);
    strcat(events, e);
}

static void mouse(void *ctx, uint8_t button, bool down) {
    (void)ctx;
    char e[16];
    snprintf(e, sizeof e, "m%d%s ", button, down ? "d" : "u");
    strcat(events, e);
}

static const ILSink sink = { key, mouse, NULL };
static ILLayout L;
static ILState S;
static uint32_t ob;
static uint8_t olt, ort;

static void step(uint32_t buttons, uint8_t lt, uint8_t rt) {
    events[0] = 0;
    il_map(&L, &S, buttons, lt, rt, &ob, &olt, &ort, &sink);
}

#define CHECK(cond) do { if (!(cond)) { printf("FAIL %s:%d: %s\n", __func__, __LINE__, #cond); failures++; } } while (0)
#define EVENTS(s) do { if (strcmp(events, s) != 0) { printf("FAIL %s:%d: events '%s', want '%s'\n", __func__, __LINE__, events, s); failures++; } } while (0)

static void fresh(void) {
    il_layout_init(&L);
    il_state_reset(&S);
}

static ILBinding *bind(int layer, uint32_t bit) {
    int i = 0;
    while (bit > 1) { bit >>= 1; i++; }
    return &L.layer[layer].bind[i];
}

static void empty_layout_passes_everything(void) {
    fresh();
    step(A | UP | 0x200000, 10, 200);
    CHECK(ob == (A | UP | 0x200000) && olt == 10 && ort == 200);
    EVENTS("");
    step(0, 0, 0);
    CHECK(ob == 0 && olt == 0 && ort == 0);
}

static void button_to_button(void) {
    fresh();
    CHECK(il_binding_pad(bind(0, A), "b"));
    CHECK(il_binding_pad(bind(0, B), "a"));
    CHECK(il_binding_pad(bind(0, X), "lb+rb"));
    step(A, 0, 0);       CHECK(ob == B);
    step(A | B, 0, 0);   CHECK(ob == (A | B));
    step(B, 0, 0);       CHECK(ob == A);
    step(X | Y, 0, 0);   CHECK(ob == (LB | RB | Y));
    step(0, 0, 0);       CHECK(ob == 0);
}

static void button_to_key_and_mouse(void) {
    fresh();
    CHECK(il_binding_key(bind(0, BACK), "m"));
    CHECK(il_binding_key(bind(0, Y), "lctrl+f"));
    CHECK(il_binding_mouse(bind(0, RB), "right"));
    il_binding_none(bind(0, X));
    step(BACK, 0, 0);    CHECK(ob == 0); EVENTS("k4Dd/0 ");
    step(BACK, 0, 0);    EVENTS("");
    step(0, 0, 0);       EVENTS("k4Du/0 ");
    step(Y, 0, 0);       EVENTS("kA2d/2 k46d/2 ");
    step(0, 0, 0);       EVENTS("k46u/2 kA2u/2 ");
    step(RB | X, 0, 0);  CHECK(ob == 0); EVENTS("m3d ");
    step(0, 0, 0);       EVENTS("m3u ");
}

static void two_buttons_on_one_key(void) {
    fresh();
    CHECK(il_binding_key(bind(0, A), "space"));
    CHECK(il_binding_key(bind(0, B), "space"));
    step(A, 0, 0);       EVENTS("k20d/0 ");
    step(A | B, 0, 0);   EVENTS("");
    step(B, 0, 0);       EVENTS("");
    step(0, 0, 0);       EVENTS("k20u/0 ");
}

static void hold_layer(void) {
    fresh();
    CHECK(il_binding_pad(bind(0, X), "y"));
    int k = il_layout_add_layer(&L, LB);
    CHECK(k == 1);
    CHECK(il_binding_key(bind(k, A), "1"));
    step(A, 0, 0);            CHECK(ob == A); EVENTS("");
    step(0, 0, 0);
    step(LB, 0, 0);           CHECK(ob == 0);                 // the hold itself sends nothing
    step(LB | A, 0, 0);       CHECK(ob == 0); EVENTS("k31d/0 ");
    step(LB | A | X, 0, 0);   CHECK(ob == Y);                 // not in the layer: the base's binding
    step(A | X, 0, 0);        CHECK(ob == Y); EVENTS("");     // A keeps what it pressed until let go
    step(X, 0, 0);            EVENTS("k31u/0 ");
    step(A | X, 0, 0);        CHECK(ob == (A | Y)); EVENTS("");
    step(LB | A, 0, 0);       CHECK(ob == A);                 // a hold after the button: the button is already down
    step(0, 0, 0);            CHECK(ob == 0);
    step(LB | A, 0, 0);       EVENTS("k31d/0 ");              // together: the layer wins
    step(0, 0, 0);            EVENTS("k31u/0 ");
}

static void latest_layer_wins(void) {
    fresh();
    int k1 = il_layout_add_layer(&L, LB), k2 = il_layout_add_layer(&L, RB);
    CHECK(il_binding_key(bind(k1, A), "1"));
    CHECK(il_binding_key(bind(k2, A), "2"));
    step(LB, 0, 0); step(LB | RB, 0, 0);
    step(LB | RB | A, 0, 0);  EVENTS("k32d/0 ");
    step(LB | RB, 0, 0);      EVENTS("k32u/0 ");
    step(LB, 0, 0);                                           // RB let go: back to LB's layer
    step(LB | A, 0, 0);       EVENTS("k31d/0 ");
    step(0, 0, 0);            EVENTS("k31u/0 ");
    CHECK(il_layout_add_layer(&L, 0) == -1);
}

static void triggers(void) {
    fresh();
    CHECK(il_binding_mouse(bind(0, IL_RT), "left"));
    CHECK(il_binding_pad(bind(0, A), "lt"));
    step(0, 30, 30);          CHECK(olt == 30 && ort == 0); EVENTS("");   // lt not mentioned: analog
    step(0, 30, IL_TRIGGER_ON); CHECK(ort == 0); EVENTS("m1d ");
    step(A, 30, 0);           CHECK(olt == 0xFF && ort == 0 && ob == 0); EVENTS("m1u ");
    step(0, 0, 0);
}

static void trigger_bound_only_in_a_layer(void) {
    fresh();
    int k = il_layout_add_layer(&L, LB);
    CHECK(il_binding_mouse(bind(k, IL_RT), "left"));
    step(0, 0, 200);          CHECK(ort == 200); EVENTS("");    // the base leaves it alone: analog
    step(0, 0, 0);
    step(LB, 0, 30);          CHECK(ort == 0);                  // the layer binds it: no analog
    step(LB, 0, 200);         CHECK(ort == 0); EVENTS("m1d ");
    step(0, 0, 200);          CHECK(ort == 0); EVENTS("");      // still the mouse until let go
    step(0, 0, 0);            EVENTS("m1u ");
    fresh();
    il_layout_add_layer(&L, IL_LT);
    step(0, 30, 0);           CHECK(olt == 0);                  // a hold sends nothing, even part-pulled
}

static void release_all(void) {
    fresh();
    CHECK(il_binding_key(bind(0, A), "lshift+w"));
    CHECK(il_binding_mouse(bind(0, B), "x1"));
    step(A | B, 0, 0);
    events[0] = 0;
    il_release_all(&S, &sink);
    EVENTS("k57u/0 kA0u/0 m4u ");
    step(A | B, 0, 0);        EVENTS("kA0d/1 k57d/1 m4d ");   // state forgotten: down again
}

static void names(void) {
    ILBinding b;
    CHECK(!il_binding_pad(&b, "nope"));
    CHECK(!il_binding_pad(&b, "a+"));
    CHECK(!il_binding_key(&b, ""));
    CHECK(!il_binding_key(&b, "a+b+c+d+e"));
    CHECK(il_binding_key(&b, "lctrl+lalt+lshift+lwin") && b.mods == 0x0F);
    CHECK(!il_binding_mouse(&b, "mouse1"));
    CHECK(il_key_named("f12") == 0x7B && il_key_named("f13") == 0 && il_key_named("f0") == 0);
    CHECK(il_key_named("np_7") == 0x67 && il_key_named("z") == 0x5A);
    CHECK(il_button_named("lt") == IL_LT && il_button_named("guide") == 0x400);
}

int main(int argc, char **argv) {
    if (argc > 2 && (strcmp(argv[1], "--key") == 0 || strcmp(argv[1], "--button") == 0)) {
        for (int i = 2; i < argc; i++) {
            printf("%s %u\n", argv[i], argv[1][2] == 'k' ? (unsigned)il_key_named(argv[i]) : (unsigned)il_button_named(argv[i]));
        }
        return 0;
    }
    empty_layout_passes_everything();
    button_to_button();
    button_to_key_and_mouse();
    two_buttons_on_one_key();
    hold_layer();
    latest_layer_wins();
    triggers();
    trigger_bound_only_in_a_layer();
    release_all();
    names();
    if (failures) { printf("%d failure(s)\n", failures); return 1; }
    printf("input layout engine: ok\n");
    return 0;
}
