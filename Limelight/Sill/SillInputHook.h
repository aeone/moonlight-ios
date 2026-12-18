// Moonlight Fork: while a Sill Mac is being streamed, Moonlight's own input calls (pointer, buttons,
// wheel, keys, text) go to the Mac's Sill session instead of moonlight-common-c, so every input
// surface (the stream itself, the trackpad and keyboard tabs, the decks) works for both kinds of host.
// Import this last, after Limelight.h, in a file that sends input. Pen and controller calls are left alone.

#pragma once
#include <TargetConditionals.h>
#include "Limelight.h"

#if !TARGET_OS_TV
#ifdef __OBJC__
@class SillSession;
// The session that takes input now; nil sends to moonlight-common-c as usual. Main queue.
void SillInputSetSession(SillSession* session);
#endif

int SillLiSendMouseMoveEvent(short deltaX, short deltaY);
int SillLiSendMousePositionEvent(short x, short y, short referenceWidth, short referenceHeight);
int SillLiSendMouseButtonEvent(char action, int button);
int SillLiSendKeyboardEvent(short keyCode, char keyAction, char modifiers);
int SillLiSendKeyboardEvent2(short keyCode, char keyAction, char modifiers, char flags);
int SillLiSendUtf8TextEvent(const char* text, unsigned int length);
int SillLiSendScrollEvent(signed char scrollClicks);
int SillLiSendHighResScrollEvent(short scrollAmount);
int SillLiSendHScrollEvent(signed char scrollClicks);
int SillLiSendHighResHScrollEvent(short scrollAmount);
// A trackpad gesture by Sill's name (swipeUp, swipeDown, swipeLeft, swipeRight, pinch, spread). Returns
// 1 when a Sill Mac that takes gestures got it, 0 when the caller should send a shortcut of its own.
int SillSendGesture(const char* name, int fingers);
// 1 while input goes to a Sill Mac.
int SillInputIsSill(void);

#ifndef SILL_INPUT_HOOK_IMPL
#define LiSendMouseMoveEvent SillLiSendMouseMoveEvent
#define LiSendMousePositionEvent SillLiSendMousePositionEvent
#define LiSendMouseButtonEvent SillLiSendMouseButtonEvent
#define LiSendKeyboardEvent SillLiSendKeyboardEvent
#define LiSendKeyboardEvent2 SillLiSendKeyboardEvent2
#define LiSendUtf8TextEvent SillLiSendUtf8TextEvent
#define LiSendScrollEvent SillLiSendScrollEvent
#define LiSendHighResScrollEvent SillLiSendHighResScrollEvent
#define LiSendHScrollEvent SillLiSendHScrollEvent
#define LiSendHighResHScrollEvent SillLiSendHighResHScrollEvent
#endif
#endif
