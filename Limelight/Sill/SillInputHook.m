// See SillInputHook.h. Here the names are the real moonlight-common-c functions.
#define SILL_INPUT_HOOK_IMPL 1
#import "SillInputHook.h"
#import "Moonlight-Swift.h"
#import <os/lock.h>

// Set on the main queue, read from any thread (the decks' timers and controller code send input too)
static SillSession* gSession;
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;

void SillInputSetSession(SillSession* session) {
    os_unfair_lock_lock(&gLock);
    gSession = session;
    os_unfair_lock_unlock(&gLock);
}

static SillSession* Current(void) {
    os_unfair_lock_lock(&gLock);
    SillSession* s = gSession;
    os_unfair_lock_unlock(&gLock);
    return s;
}

int SillLiSendMouseMoveEvent(short deltaX, short deltaY) {
    SillSession* s = Current();
    if (s == nil) return LiSendMouseMoveEvent(deltaX, deltaY);
    [s inputMoveByX:deltaX y:deltaY];
    return 0;
}

int SillLiSendMousePositionEvent(short x, short y, short referenceWidth, short referenceHeight) {
    SillSession* s = Current();
    if (s == nil) return LiSendMousePositionEvent(x, y, referenceWidth, referenceHeight);
    if (referenceWidth > 0 && referenceHeight > 0) {
        [s inputPositionX:(double)x / referenceWidth y:(double)y / referenceHeight];
    }
    return 0;
}

int SillLiSendMouseButtonEvent(char action, int button) {
    SillSession* s = Current();
    if (s == nil) return LiSendMouseButtonEvent(action, button);
    [s inputButton:button down:action == BUTTON_ACTION_PRESS];
    return 0;
}

int SillLiSendKeyboardEvent(short keyCode, char keyAction, char modifiers) {
    SillSession* s = Current();
    if (s == nil) return LiSendKeyboardEvent(keyCode, keyAction, modifiers);
    [s inputKey:keyCode & 0xFF down:keyAction == KEY_ACTION_DOWN modifiers:(unsigned char)modifiers];
    return 0;
}

int SillLiSendKeyboardEvent2(short keyCode, char keyAction, char modifiers, char flags) {
    SillSession* s = Current();
    if (s == nil) return LiSendKeyboardEvent2(keyCode, keyAction, modifiers, flags);
    [s inputKey:keyCode & 0xFF down:keyAction == KEY_ACTION_DOWN modifiers:(unsigned char)modifiers];
    return 0;
}

int SillLiSendUtf8TextEvent(const char* text, unsigned int length) {
    SillSession* s = Current();
    if (s == nil) return LiSendUtf8TextEvent(text, length);
    NSString* str = [[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding];
    if (str.length > 0) [s inputText:str];
    return 0;
}

int SillLiSendScrollEvent(signed char scrollClicks) {
    SillSession* s = Current();
    if (s == nil) return LiSendScrollEvent(scrollClicks);
    [s inputScrollX:0 y:scrollClicks * 120];
    return 0;
}

int SillLiSendHighResScrollEvent(short scrollAmount) {
    SillSession* s = Current();
    if (s == nil) return LiSendHighResScrollEvent(scrollAmount);
    [s inputScrollX:0 y:scrollAmount];
    return 0;
}

int SillLiSendHScrollEvent(signed char scrollClicks) {
    SillSession* s = Current();
    if (s == nil) return LiSendHScrollEvent(scrollClicks);
    [s inputScrollX:scrollClicks * 120 y:0];
    return 0;
}

int SillLiSendHighResHScrollEvent(short scrollAmount) {
    SillSession* s = Current();
    if (s == nil) return LiSendHighResHScrollEvent(scrollAmount);
    [s inputScrollX:scrollAmount y:0];
    return 0;
}

int SillSendGesture(const char* name, int fingers) {
    SillSession* s = Current();
    if (s == nil) return 0;
    return [s inputGesture:[NSString stringWithUTF8String:name] fingers:fingers] ? 1 : 0;
}

int SillInputIsSill(void) { return Current() != nil; }
