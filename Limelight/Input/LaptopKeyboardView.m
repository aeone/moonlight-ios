//  LaptopKeyboardView.m

#import "LaptopKeyboardView.h"
#import "Limelight.h"
#import "SillInputHook.h"

// A key: label, Windows virtual-key code, relative width, modifier flag (0 if none)
typedef struct { const char *label; short vk; CGFloat width; char modifier; } KeyDef;

#define K(l, vk) { l, vk, 1.0, 0 }
#define KW(l, vk, w) { l, vk, w, 0 }
#define MOD(l, vk, w, m) { l, vk, w, m }
#define ROW_END { NULL, 0, 0, 0 }

static const KeyDef row0[] = { KW("esc",0x1B,1.4), K("F1",0x70),K("F2",0x71),K("F3",0x72),K("F4",0x73),K("F5",0x74),K("F6",0x75),K("F7",0x76),K("F8",0x77),K("F9",0x78),K("F10",0x79),K("F11",0x7A),K("F12",0x7B),KW("del",0x2E,1.4), ROW_END };
// UK (ISO) layout. VK codes are physical positions; the host's own layout (UK) turns them into characters.
static const KeyDef row1[] = { K("`",0xC0),K("1",0x31),K("2",0x32),K("3",0x33),K("4",0x34),K("5",0x35),K("6",0x36),K("7",0x37),K("8",0x38),K("9",0x39),K("0",0x30),K("-",0xBD),K("=",0xBB),KW("⌫",0x08,1.6), ROW_END };
static const KeyDef row2[] = { KW("tab",0x09,1.6),K("q",0x51),K("w",0x57),K("e",0x45),K("r",0x52),K("t",0x54),K("y",0x59),K("u",0x55),K("i",0x49),K("o",0x4F),K("p",0x50),K("[",0xDB),K("]",0xDD), ROW_END };
static const KeyDef row3[] = { KW("caps",0x14,1.7),K("a",0x41),K("s",0x53),K("d",0x44),K("f",0x46),K("g",0x47),K("h",0x48),K("j",0x4A),K("k",0x4B),K("l",0x4C),K(";",0xBA),K("'",0xDE),K("#",0xDC),KW("enter",0x0D,1.5), ROW_END };
static const KeyDef row4[] = { MOD("shift",0xA0,1.3,0x01),K("\\",0xE2),K("z",0x5A),K("x",0x58),K("c",0x43),K("v",0x56),K("b",0x42),K("n",0x4E),K("m",0x4D),K(",",0xBC),K(".",0xBE),K("/",0xBF),MOD("shift",0xA1,2.6,0x01), ROW_END };
static const KeyDef row5[] = { MOD("ctrl",0xA2,1.3,0x02),MOD("win",0x5B,1.3,0x08),MOD("alt",0xA4,1.3,0x04),KW("space",0x20,5.6),MOD("alt",0xA5,1.3,0x04),K("←",0x25),K("↑",0x26),K("↓",0x28),K("→",0x27), ROW_END };
static const KeyDef *rows[] = { row0, row1, row2, row3, row4, row5 };
#define ROW_COUNT 6

static BOOL gMacLabels;
static NSString *const kMacLabelsChanged = @"LaptopKeyboardMacLabelsChanged";

// What a key types, so the keys show it: the base label, the shifted one, and on a Mac (British)
// the Option layer; on Windows (UK) the AltGr layer. Labels not listed stay as they are.
typedef NS_OPTIONS(NSUInteger, KeyLayer) { KeyLayerShift = 1, KeyLayerOption = 2, KeyLayerAltGr = 4 };

static NSDictionary<NSString *, NSString *> *Table(NSString *pairs) {
    // "a=b c=d", space-separated; "sp" names a space
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (NSString *p in [pairs componentsSeparatedByString:@" "]) {
        NSRange eq = [p rangeOfString:@"=" options:0 range:NSMakeRange(1, p.length - 1)];
        if (eq.location == NSNotFound) continue;
        d[[p substringToIndex:eq.location]] = [p substringFromIndex:eq.location + 1];
    }
    return d;
}

static NSString *KeyTitle(const KeyDef *k, KeyLayer layer) {
    static NSDictionary *macBase, *macShift, *macOption, *winShift, *winAltGr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Labels are the Windows UK keyboard's; a British Mac puts § on the ` key, ` on the ISO \ key and \ on the # key
        macBase = Table(@"`=§ \\=` #=\\");
        macShift = Table(@"`=± 1=! 2=@ 3=£ 4=$ 5=% 6=^ 7=& 8=* 9=( 0=) -=_ ==+ [={ ]=} ;=: '=\" #=| \\=~ ,=< .=> /=?");
        macOption = Table(@"a=å b=∫ c=ç d=∂ e=´ f=ƒ g=© h=˙ i=ˆ j=∆ k=˚ l=¬ m=µ n=˜ o=ø p=π q=œ r=® s=ß t=† u=¨ v=√ w=∑ x=≈ y=¥ z=Ω "
                          "1=¡ 2=€ 3=# 4=¢ 5=∞ 6=§ 7=¶ 8=• 9=ª 0=º -=– ==≠ [=“ ]=‘ ;=… '=æ #=« ,=≤ .=≥ /=÷");
        winShift = Table(@"`=¬ 1=! 2=\" 3=£ 4=$ 5=% 6=^ 7=& 8=* 9=( 0=) -=_ ==+ [={ ]=} ;=: '=@ #=~ \\=| ,=< .=> /=?");
        winAltGr = Table(@"a=á e=é i=í o=ó u=ú 4=€ `=¦");
    });
    NSString *l = [NSString stringWithUTF8String:k->label];
    if (gMacLabels) {
        if ([l isEqualToString:@"ctrl"]) return @"⌃ control";
        if ([l isEqualToString:@"win"]) return @"⌘ cmd";
        if ([l isEqualToString:@"alt"]) return @"⌥ option";
    }
    BOOL letter = l.length == 1 && [[NSCharacterSet lowercaseLetterCharacterSet] characterIsMember:[l characterAtIndex:0]];
    if (gMacLabels && (layer & KeyLayerOption)) {
        NSString *o = macOption[l];
        if (o) return (layer & KeyLayerShift) && letter ? o.uppercaseString : o;
    }
    if (!gMacLabels && (layer & KeyLayerAltGr)) {
        NSString *o = winAltGr[l];
        if (o) return (layer & KeyLayerShift) ? o.uppercaseString : o;
    }
    if (layer & KeyLayerShift) {
        if (letter) return l.uppercaseString;
        NSString *sh = (gMacLabels ? macShift : winShift)[l];
        if (sh) return sh;
    }
    return (gMacLabels ? macBase[l] : nil) ?: l;
}

@implementation LaptopKeyboardView {
    NSMutableArray<UIButton *> *_buttons;
    NSMutableDictionary<NSNumber *, NSValue *> *_defs;   // tag -> KeyDef*
    NSMutableSet<NSNumber *> *_heldModifierTags;         // latched modifiers
    NSMutableSet<NSNumber *> *_downTags;                 // normal keys currently down
    NSMutableSet<NSNumber *> *_lockedTags;               // latched modifiers that stay until tapped again (shift)
    NSUInteger _shownLayer;                              // the KeyLayer the titles show
    BOOL _titlesShown;
    NSMutableDictionary<NSNumber *, NSNumber *> *_pressStart;   // modifier tag -> touch-down time, while the finger is on it
    NSMutableSet<NSNumber *> *_heldTags;                 // modifiers held down by a finger (long press), released on lift
}

+ (void)setMacLabels:(BOOL)mac {
    if (gMacLabels == mac) return;
    gMacLabels = mac;
    // every keyboard redraws, even with no modifier change
    [[NSNotificationCenter defaultCenter] postNotificationName:kMacLabelsChanged object:nil];
}

- (void)macLabelsChanged { _titlesShown = NO; [self retitleKeys]; }

- (void)retitleKeys {
    KeyLayer layer = 0;
    NSMutableSet *on = [_heldModifierTags mutableCopy];
    [on unionSet:_heldTags];
    for (NSNumber *t in on) {
        const KeyDef *m = [self defForButton:(UIButton *)[self viewWithTag:t.integerValue]];
        if (m == NULL) continue;
        if (m->modifier == 0x01) layer |= KeyLayerShift;
        if (m->modifier == 0x04) layer |= KeyLayerOption;
        if (m->vk == (short)0xA5) layer |= KeyLayerAltGr;   // right alt
    }
    if (layer == _shownLayer && _titlesShown) return;
    _shownLayer = layer;
    _titlesShown = YES;
    [UIView performWithoutAnimation:^{
        for (UIButton *b in self->_buttons) {
            const KeyDef *k = [self defForButton:b];
            if (k != NULL) { [b setTitle:KeyTitle(k, layer) forState:UIControlStateNormal]; [b layoutIfNeeded]; }
        }
    }];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    _buttons = [NSMutableArray array];
    _defs = [NSMutableDictionary dictionary];
    _heldModifierTags = [NSMutableSet set];
    _downTags = [NSMutableSet set];
    _lockedTags = [NSMutableSet set];
    _pressStart = [NSMutableDictionary dictionary];
    _heldTags = [NSMutableSet set];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    NSInteger tag = 1;
    for (int r = 0; r < ROW_COUNT; r++) {
        for (const KeyDef *k = rows[r]; k->label != NULL; k++, tag++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.tag = tag;
            [b setTitle:KeyTitle(k, 0) forState:UIControlStateNormal];
            b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
            b.titleLabel.adjustsFontSizeToFitWidth = YES;
            b.backgroundColor = k->modifier ? [UIColor colorWithWhite:0.28 alpha:1] : [UIColor colorWithWhite:0.22 alpha:1];
            b.layer.cornerRadius = 5;
            [b addTarget:self action:@selector(keyDown:) forControlEvents:UIControlEventTouchDown];
            [b addTarget:self action:@selector(keyUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
            [self addSubview:b];
            [_buttons addObject:b];
            _defs[@(tag)] = [NSValue valueWithPointer:k];
        }
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(macLabelsChanged) name:kMacLabelsChanged object:nil];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGFloat gap = 3;
    CGFloat rowH = (self.bounds.size.height - gap * (ROW_COUNT + 1)) / ROW_COUNT;
    NSInteger tag = 1;
    for (int r = 0; r < ROW_COUNT; r++) {
        CGFloat total = 0; int n = 0;
        for (const KeyDef *k = rows[r]; k->label != NULL; k++) { total += k->width; n++; }
        CGFloat unit = (self.bounds.size.width - gap * (n + 1)) / total;
        CGFloat x = gap;
        for (const KeyDef *k = rows[r]; k->label != NULL; k++, tag++) {
            CGFloat w = unit * k->width;
            [self viewWithTag:tag].frame = CGRectMake(x, gap + r * (rowH + gap), w, rowH);
            x += w + gap;
        }
    }
}

- (const KeyDef *)defForButton:(UIButton *)b { return [_defs[@(b.tag)] pointerValue]; }

- (char)activeModifierFlags {
    char flags = 0;
    for (NSNumber *t in _heldModifierTags) flags |= [self defForButton:(UIButton *)[self viewWithTag:t.integerValue]]->modifier;
    for (NSNumber *t in _heldTags) flags |= [self defForButton:(UIButton *)[self viewWithTag:t.integerValue]]->modifier;
    return flags;
}

- (void)keyDown:(UIButton *)b {
    [self keyDownInner:b];
    [self retitleKeys];
}

- (void)keyDownInner:(UIButton *)b {
    const KeyDef *k = [self defForButton:b];
    if (k->modifier) {
        // Touch down on a modifier: if it was latched, this tap unlatches it. Otherwise it goes down at once; a quick tap
        // then latches it (shift stays until tapped again, the others last for one key), and a long press is a hold that
        // ends when the finger lifts.
        NSNumber *t = @(b.tag);
        if ([_heldModifierTags containsObject:t]) {
            [_heldModifierTags removeObject:t];
            [_lockedTags removeObject:t];
            LiSendKeyboardEvent(k->vk, KEY_ACTION_UP, [self activeModifierFlags]);
            b.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1];
            return;
        }
        _pressStart[t] = @(CACurrentMediaTime());
        [_heldTags addObject:t];
        LiSendKeyboardEvent(k->vk, KEY_ACTION_DOWN, [self activeModifierFlags]);
        b.backgroundColor = [UIColor systemTealColor];
        return;
    }
    [_downTags addObject:@(b.tag)];
    b.backgroundColor = [UIColor colorWithWhite:0.45 alpha:1];
    LiSendKeyboardEvent(k->vk, KEY_ACTION_DOWN, [self activeModifierFlags]);
}

- (void)keyUp:(UIButton *)b {
    [self keyUpInner:b];
    [self retitleKeys];
}

- (void)keyUpInner:(UIButton *)b {
    const KeyDef *k = [self defForButton:b];
    if (k->modifier) {
        NSNumber *t = @(b.tag);
        if (![_heldTags containsObject:t]) return;
        [_heldTags removeObject:t];
        NSNumber *start = _pressStart[t];
        [_pressStart removeObjectForKey:t];
        if (CACurrentMediaTime() - start.doubleValue > 0.35) {
            // a hold: down while the finger was on it, up now
            LiSendKeyboardEvent(k->vk, KEY_ACTION_UP, [self activeModifierFlags]);
            b.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1];
        } else {
            // a quick tap: latch it (the key is already down)
            [_heldModifierTags addObject:t];
            if (k->modifier == 0x01) [_lockedTags addObject:t];     // shift toggles
            b.backgroundColor = [UIColor systemBlueColor];
        }
        return;
    }
    if (![_downTags containsObject:@(b.tag)]) return;
    [_downTags removeObject:@(b.tag)];
    b.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
    LiSendKeyboardEvent(k->vk, KEY_ACTION_UP, [self activeModifierFlags]);
    // Latched modifiers apply to one key, like sticky keys, then release (shift stays until it is tapped again)
    for (NSNumber *t in [_heldModifierTags copy]) {
        if ([_lockedTags containsObject:t]) continue;
        UIButton *mb = (UIButton *)[self viewWithTag:t.integerValue];
        const KeyDef *mk = [self defForButton:mb];
        [_heldModifierTags removeObject:t];
        LiSendKeyboardEvent(mk->vk, KEY_ACTION_UP, [self activeModifierFlags]);
        mb.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1];
    }
}

- (void)releaseAllKeys {
    for (NSNumber *t in [_downTags copy]) {
        LiSendKeyboardEvent([self defForButton:(UIButton *)[self viewWithTag:t.integerValue]]->vk, KEY_ACTION_UP, 0);
    }
    [_downTags removeAllObjects];
    for (NSNumber *t in [_heldModifierTags copy]) {
        UIButton *mb = (UIButton *)[self viewWithTag:t.integerValue];
        LiSendKeyboardEvent([self defForButton:mb]->vk, KEY_ACTION_UP, 0);
        mb.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1];
    }
    [_heldModifierTags removeAllObjects];
    for (NSNumber *t in [_heldTags copy]) {
        UIButton *mb = (UIButton *)[self viewWithTag:t.integerValue];
        LiSendKeyboardEvent([self defForButton:mb]->vk, KEY_ACTION_UP, 0);
        mb.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1];
    }
    [_heldTags removeAllObjects];
    [_lockedTags removeAllObjects];
    [_pressStart removeAllObjects];
    [self retitleKeys];
}

@end
