//  DeckView.m

#import "DeckView.h"
#import "Limelight.h"

// label, Windows virtual key, modifier flags (shift 1, ctrl 2, alt 4), hold (seconds the key stays down)
typedef struct { const char *label; short vk; char mods; double hold; } DeckKey;
#define DK(l, vk) { l, vk, 0, 0.06 }
#define DKH(l, vk, h) { l, vk, 0, h }
#define DKM(l, vk, m) { l, vk, m, 0.06 }
#define DK_END { NULL, 0, 0, 0 }

// Placeholder Star Citizen set, from memory of the default keybinds: check/edit against your own bindings.
static const DeckKey pageFlight[] = {
    DK("Gear\nN", 0x4E), DK("Lights\nL", 0x4C), DK("Power\nU", 0x55), DK("Engines\nI", 0x49),
    DK("Weapons\nO", 0x4F), DK("Shields\nP", 0x50), DK("Quantum\nB", 0x42), DKH("Flight rdy\nhold R", 0x52, 0.9),
    DK("VTOL\nK", 0x4B), DK("Gimbal\nG", 0x47), DK("Cruise\nC", 0x43), DK("Decouple\nX", 0x58), DK_END };
static const DeckKey pageUtility[] = {
    DK("Mobiglas\nF1", 0x70), DK("Starmap\nF2", 0x71), DK("Scan\nTab", 0x09), DK("Chat\nenter", 0x0D),
    DK("Esc", 0x1B), DK("Interact\nF", 0x46), DK("Crouch\nC", 0x43), DK("Sprint\nshift", 0xA0),
    DKM("Select all\nctrl A", 0x41, 2), DKM("Copy\nctrl C", 0x43, 2), DKM("Paste\nctrl V", 0x56, 2), DKM("Alt Tab", 0x09, 4), DK_END };
static const DeckKey *pages[] = { pageFlight, pageUtility };
static NSString *const pageNames[] = { @"Flight", @"Utility" };
#define PAGE_COUNT 2
#define COLS 4

@implementation DeckView {
    NSMutableArray<UIButton *> *_keyButtons;
    NSMutableArray<UIButton *> *_tabs;
    NSInteger _page;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1.0];
    _keyButtons = [NSMutableArray array];
    _tabs = [NSMutableArray array];
    for (NSInteger i = 0; i < PAGE_COUNT; i++) {
        UIButton *t = [UIButton buttonWithType:UIButtonTypeCustom];
        t.tag = i;
        [t setTitle:pageNames[i] forState:UIControlStateNormal];
        t.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        t.layer.cornerRadius = 8;
        [t addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:t];
        [_tabs addObject:t];
    }
    for (int i = 0; i < 12; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = i;
        b.titleLabel.numberOfLines = 0;
        b.titleLabel.textAlignment = NSTextAlignmentCenter;
        b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        b.titleLabel.adjustsFontSizeToFitWidth = YES;
        b.layer.cornerRadius = 12;
        b.layer.borderWidth = 1.5;
        b.layer.borderColor = [UIColor colorWithRed:0.3 green:0.75 blue:0.95 alpha:0.6].CGColor;
        b.backgroundColor = [UIColor colorWithWhite:0.17 alpha:1];
        [b setTitleColor:[UIColor colorWithWhite:0.92 alpha:1] forState:UIControlStateNormal];
        [b addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchDown];
        [self addSubview:b];
        [_keyButtons addObject:b];
    }
    [self showPage:0];
    return self;
}

- (void)showPage:(NSInteger)page {
    _page = page;
    const DeckKey *keys = pages[page];
    for (int i = 0; i < 12; i++) {
        UIButton *b = _keyButtons[i];
        if (i < 12 && keys[i].label != NULL) {
            [b setTitle:[NSString stringWithUTF8String:keys[i].label] forState:UIControlStateNormal];
            b.hidden = NO;
        } else b.hidden = YES;
    }
    for (UIButton *t in _tabs) {
        BOOL on = t.tag == page;
        t.backgroundColor = on ? [UIColor colorWithRed:0.2 green:0.5 blue:0.7 alpha:1] : [UIColor colorWithWhite:0.2 alpha:1];
        [t setTitleColor:[UIColor colorWithWhite:on ? 1 : 0.7 alpha:1] forState:UIControlStateNormal];
    }
}

- (void)tabTapped:(UIButton *)t { [self showPage:t.tag]; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, gap = 8, pad = 8;
    CGFloat tabH = 30, tabW = 92;
    for (UIButton *t in _tabs) t.frame = CGRectMake(pad + t.tag * (tabW + gap), pad, tabW, tabH);
    CGFloat gy = pad + tabH + gap, gh = h - gy - pad;
    CGFloat cw = (w - 2 * pad - gap * (COLS - 1)) / COLS, ch = (gh - gap * 2) / 3;
    for (int i = 0; i < 12; i++) {
        _keyButtons[i].frame = CGRectMake(pad + (i % COLS) * (cw + gap), gy + (i / COLS) * (ch + gap), cw, ch);
    }
}

- (void)keyTapped:(UIButton *)b {
    const DeckKey k = pages[_page][b.tag];
    b.backgroundColor = [UIColor colorWithRed:0.2 green:0.5 blue:0.7 alpha:1];
    char mods = k.mods;
    LiSendKeyboardEvent(k.vk, KEY_ACTION_DOWN, mods);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(k.hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LiSendKeyboardEvent(k.vk, KEY_ACTION_UP, mods);
        b.backgroundColor = [UIColor colorWithWhite:0.17 alpha:1];
    });
}

- (void)releaseAll {}

@end
