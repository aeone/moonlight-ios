//  DeckView.m
//  Stream-Deck-style grid of macro buttons for the bottom half of the laptop view.
//  Every button is {label, key spec, symbol, accent colour, hold time}. A key spec is text such as
//  "N", "ctrl+shift+K", "F2", "alt+R", "enter". Edit mode (pencil, top right) lets you retype the
//  label and key of any button; edits are kept in NSUserDefaults (key DeckOverrides).

#import "DeckView.h"
#import "Limelight.h"
#import "SillInputHook.h"

typedef struct { const char *label; const char *spec; const char *symbol; int accent; double hold; } DeckDef;

enum { AccFlight, AccPower, AccSystems, AccNav, AccFoot, AccUtil, AccAlert };

#define D(l, s, sym, a) { l, s, sym, a, 0.06 }
#define DH(l, s, sym, a, h) { l, s, sym, a, h }
#define D_END { NULL, NULL, NULL, 0, 0 }

// Default Star Citizen set, from the usual default keybinds. Defaults differ between patches and
// people rebind: use edit mode to fix any that do not match Options > Keybindings in the game.
static const DeckDef pageFlight[] = {
    D("Gear", "N", "arrow.down.to.line", AccFlight),      D("Lights", "L", "lightbulb.fill", AccFlight),
    D("VTOL", "K", "arrow.up.and.down.circle", AccFlight), D("Cruise", "C", "speedometer", AccFlight),
    D("Power", "U", "bolt.fill", AccPower),               D("Engines", "I", "flame.fill", AccPower),
    D("Weapons", "O", "scope", AccPower),                 D("Shields", "P", "shield.lefthalf.filled", AccPower),
    DH("Flight ready", "alt+R", "power", AccSystems, 0.9), D("Quantum", "B", "sparkles", AccNav),
    D("Gimbal", "G", "dot.circle.viewfinder", AccFlight), D("Decouple", "X", "arrow.triangle.branch", AccFlight),
    D_END };
static const DeckDef pageFoot[] = {
    D("Interact", "F", "hand.point.up.left.fill", AccFoot), D("Jump", "space", "arrow.up", AccFoot),
    D("Crouch", "ctrl", "arrow.down", AccFoot),            D("Prone", "Z", "figure.fall", AccFoot),
    D("Sprint", "shift", "hare.fill", AccFoot),            D("Inventory", "I", "backpack.fill", AccFoot),
    D("Mobiglas", "F1", "iphone", AccUtil),                D("Starmap", "F2", "map.fill", AccNav),
    D("Scan", "tab", "dot.radiowaves.left.and.right", AccNav), D("Chat", "enter", "bubble.left.fill", AccUtil),
    D("Emote", "J", "face.smiling", AccUtil),              D("Esc", "esc", "xmark", AccAlert),
    D_END };
static const DeckDef pageUtility[] = {
    D("Select all", "ctrl+A", "checkmark.circle", AccUtil), D("Copy", "ctrl+C", "doc.on.doc", AccUtil),
    D("Paste", "ctrl+V", "doc.on.clipboard", AccUtil),      D("Alt Tab", "alt+tab", "rectangle.on.rectangle", AccUtil),
    D("Screenshot", "F12", "camera.fill", AccUtil),         D("Console", "`", "terminal.fill", AccUtil),
    D("Enter", "enter", "return", AccUtil),                 D("Backspace", "backspace", "delete.left", AccUtil),
    D("F5", "F5", "5.square", AccUtil),                     D("F6", "F6", "6.square", AccUtil),
    D("F7", "F7", "7.square", AccUtil),                     D("F8", "F8", "8.square", AccUtil),
    D_END };
static const DeckDef *pages[] = { pageFlight, pageFoot, pageUtility };
static NSString *const pageNames[] = { @"Flight", @"On foot", @"Utility" };
static NSString *const pageSymbols[] = { @"airplane", @"figure.walk", @"square.grid.3x3.fill" };
#define PAGE_COUNT 3
#define COLS 4
#define ROWS 3

static UIColor *accentColor(int a) {
    switch (a) {
        case AccFlight:  return [UIColor colorWithRed:0.30 green:0.75 blue:0.98 alpha:1];
        case AccPower:   return [UIColor colorWithRed:1.00 green:0.76 blue:0.25 alpha:1];
        case AccSystems: return [UIColor colorWithRed:0.35 green:0.86 blue:0.52 alpha:1];
        case AccNav:     return [UIColor colorWithRed:0.69 green:0.55 blue:1.00 alpha:1];
        case AccFoot:    return [UIColor colorWithRed:1.00 green:0.58 blue:0.30 alpha:1];
        case AccAlert:   return [UIColor colorWithRed:1.00 green:0.40 blue:0.42 alpha:1];
        default:         return [UIColor colorWithRed:0.60 green:0.68 blue:0.80 alpha:1];
    }
}

// Parse "ctrl+shift+K" into a Windows virtual key and the Moonlight modifier flags (shift 1, ctrl 2, alt 4).
static BOOL parseSpec(NSString *spec, short *vk, char *mods) {
    static NSDictionary<NSString *, NSNumber *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{ @"enter": @0x0D, @"return": @0x0D, @"esc": @0x1B, @"escape": @0x1B, @"tab": @0x09, @"space": @0x20,
                   @"backspace": @0x08, @"delete": @0x2E, @"insert": @0x2D, @"home": @0x24, @"end": @0x23,
                   @"pgup": @0x21, @"pgdn": @0x22, @"up": @0x26, @"down": @0x28, @"left": @0x25, @"right": @0x27,
                   @"shift": @0xA0, @"ctrl": @0xA2, @"alt": @0xA4, @"`": @0xC0, @"-": @0xBD, @"=": @0xBB, @",": @0xBC,
                   @".": @0xBE, @"/": @0xBF, @";": @0xBA, @"'": @0xDE, @"[": @0xDB, @"]": @0xDD, @"\\": @0xDC };
    });
    NSMutableArray<NSString *> *parts = [[[spec lowercaseString] componentsSeparatedByString:@"+"] mutableCopy];
    for (NSInteger i = parts.count - 1; i >= 0; i--) {   // "ctrl++" style leaves empty parts: drop them
        parts[i] = [parts[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (parts[i].length == 0) [parts removeObjectAtIndex:i];
    }
    if (parts.count == 0) return NO;
    NSString *key = parts.lastObject;
    char m = 0;
    for (NSUInteger i = 0; i + 1 < parts.count; i++) {
        NSString *p = parts[i];
        if ([p isEqualToString:@"shift"]) m |= 1;
        else if ([p isEqualToString:@"ctrl"] || [p isEqualToString:@"control"]) m |= 2;
        else if ([p isEqualToString:@"alt"]) m |= 4;
        else return NO;
    }
    short code = 0;
    if (names[key]) code = names[key].shortValue;
    else if (key.length == 1) {
        unichar c = [key characterAtIndex:0];
        if (c >= 'a' && c <= 'z') code = c - 'a' + 0x41;
        else if (c >= '0' && c <= '9') code = c;
    } else if ([key hasPrefix:@"f"] && key.length <= 3) {
        int n = [[key substringFromIndex:1] intValue];
        if (n >= 1 && n <= 12) code = 0x70 + n - 1;
    } else if ([key hasPrefix:@"num"] && key.length == 4) {
        int n = [[key substringFromIndex:3] intValue];
        if (n >= 0 && n <= 9) code = 0x60 + n;
    }
    if (code == 0) return NO;
    *vk = code; *mods = m;
    return YES;
}

// ---------------------------------------------------------------------------------------------

@interface DeckCell : UIControl
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, readonly) UIView *fill;   // grows during a held press
- (void)setTitle:(NSString *)title hint:(NSString *)hint symbol:(NSString *)symbol;
@end

@implementation DeckCell {
    UIImageView *_icon;
    UILabel *_title, *_hint;
    UIView *_fill;
}
- (UIView *)fill { return _fill; }
- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f];
    self.layer.cornerRadius = 14;
    self.layer.borderWidth = 1.5;
    self.clipsToBounds = YES;
    _fill = [[UIView alloc] init];
    _fill.userInteractionEnabled = NO;
    [self addSubview:_fill];
    _icon = [[UIImageView alloc] init];
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    _icon.userInteractionEnabled = NO;
    [self addSubview:_icon];
    _title = [[UILabel alloc] init];
    _title.textAlignment = NSTextAlignmentCenter;
    _title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _title.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = 0.6;
    _title.textColor = [UIColor colorWithWhite:0.95 alpha:1];
    [self addSubview:_title];
    _hint = [[UILabel alloc] init];
    _hint.textAlignment = NSTextAlignmentCenter;
    _hint.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    _hint.adjustsFontSizeToFitWidth = YES;
    _hint.minimumScaleFactor = 0.6;
    [self addSubview:_hint];
    [self setAccent:accentColor(AccUtil)];
    [self setHighlighted:NO];
    return self;
}
- (void)setAccent:(UIColor *)accent {
    _accent = accent;
    self.layer.borderColor = [accent colorWithAlphaComponent:0.55].CGColor;
    _fill.backgroundColor = [accent colorWithAlphaComponent:0.45];
    _icon.tintColor = accent;
    _hint.textColor = [accent colorWithAlphaComponent:0.9];
}
- (void)setTitle:(NSString *)title hint:(NSString *)hint symbol:(NSString *)symbol {
    _title.text = title;
    _hint.text = hint.uppercaseString;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightMedium];
    _icon.image = symbol.length ? [UIImage systemImageNamed:symbol withConfiguration:cfg] : nil;
    [self setNeedsLayout];
}
- (void)setHighlighted:(BOOL)h {
    [super setHighlighted:h];
    self.backgroundColor = h ? [_accent colorWithAlphaComponent:0.55] : [UIColor colorWithWhite:0.15 alpha:1];
    [UIView animateWithDuration:0.08 animations:^{ self.transform = h ? CGAffineTransformMakeScale(0.95, 0.95) : CGAffineTransformIdentity; }];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat iconH = _icon.image ? MIN(34, h * 0.34) : 0;
    CGFloat total = iconH + 4 + 20 + 2 + 14, y = (h - total) / 2;
    _icon.frame = CGRectMake(0, y, w, iconH);
    _title.frame = CGRectMake(6, y + iconH + 4, w - 12, 20);
    _hint.frame = CGRectMake(6, y + iconH + 26, w - 12, 14);
    if (_fill.frame.size.height == 0 || _fill.layer.animationKeys == nil) _fill.frame = CGRectMake(0, h, w, 0);
}
@end

// ---------------------------------------------------------------------------------------------

@implementation DeckView {
    NSMutableArray<DeckCell *> *_cells;
    NSMutableArray<UIButton *> *_tabs;
    UIButton *_editButton;
    UILabel *_editHint;
    NSInteger _page;
    BOOL _editing;
    UIImpactFeedbackGenerator *_haptic;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0];
    _haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    _cells = [NSMutableArray array];
    _tabs = [NSMutableArray array];
    for (NSInteger i = 0; i < PAGE_COUNT; i++) {
        UIButton *t = [UIButton buttonWithType:UIButtonTypeCustom];
        t.tag = i;
        [t setTitle:[@"  " stringByAppendingString:pageNames[i]] forState:UIControlStateNormal];
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold];
        [t setImage:[UIImage systemImageNamed:pageSymbols[i] withConfiguration:cfg] forState:UIControlStateNormal];
        t.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        t.layer.cornerRadius = 15;
        t.layer.borderWidth = 1;
        [t addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:t];
        [_tabs addObject:t];
    }
    _editButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [_editButton setImage:[UIImage systemImageNamed:@"pencil" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    _editButton.layer.cornerRadius = 15;
    _editButton.layer.borderWidth = 1;
    [_editButton addTarget:self action:@selector(toggleEdit) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_editButton];
    _editHint = [[UILabel alloc] init];
    _editHint.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _editHint.textColor = [UIColor colorWithRed:1 green:0.76 blue:0.25 alpha:1];
    _editHint.textAlignment = NSTextAlignmentRight;
    _editHint.text = @"Tap a button to change its label and key";
    _editHint.hidden = YES;
    [self addSubview:_editHint];
    for (int i = 0; i < COLS * ROWS; i++) {
        DeckCell *c = [[DeckCell alloc] initWithFrame:CGRectZero];
        c.tag = i;
        [c addTarget:self action:@selector(cellDown:) forControlEvents:UIControlEventTouchDown];
        [self addSubview:c];
        [_cells addObject:c];
    }
    [_haptic prepare];
    [self showPage:0];
    return self;
}

#pragma mark - data

- (NSString *)overrideKey:(NSInteger)page index:(NSInteger)i { return [NSString stringWithFormat:@"%ld.%ld", (long)page, (long)i]; }

- (NSDictionary *)overrideFor:(NSInteger)page index:(NSInteger)i {
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"DeckOverrides"];
    return all[[self overrideKey:page index:i]];
}

// Effective label and spec for a button (default unless edited).
- (void)resolve:(NSInteger)page index:(NSInteger)i label:(NSString **)label spec:(NSString **)spec {
    const DeckDef d = pages[page][i];
    NSDictionary *o = [self overrideFor:page index:i];
    *label = o[@"label"] ?: [NSString stringWithUTF8String:d.label];
    *spec = o[@"spec"] ?: [NSString stringWithUTF8String:d.spec];
}

#pragma mark - UI

- (void)showPage:(NSInteger)page {
    _page = page;
    for (int i = 0; i < COLS * ROWS; i++) {
        DeckCell *c = _cells[i];
        const DeckDef d = pages[page][i];
        if (d.label == NULL) { c.hidden = YES; continue; }
        NSString *label, *spec;
        [self resolve:page index:i label:&label spec:&spec];
        c.hidden = NO;
        c.accent = accentColor(d.accent);
        [c setTitle:label hint:spec symbol:[NSString stringWithUTF8String:d.symbol]];
    }
    for (UIButton *t in _tabs) {
        BOOL on = t.tag == page;
        UIColor *fg = on ? [UIColor colorWithWhite:1 alpha:1] : [UIColor colorWithWhite:0.65 alpha:1];
        t.backgroundColor = on ? [UIColor colorWithRed:0.17 green:0.42 blue:0.62 alpha:1] : [UIColor colorWithWhite:0.14 alpha:1];
        t.layer.borderColor = (on ? [UIColor colorWithRed:0.30 green:0.75 blue:0.98 alpha:0.8] : [UIColor colorWithWhite:0.25 alpha:1]).CGColor;
        [t setTitleColor:fg forState:UIControlStateNormal];
        t.tintColor = fg;
    }
}

- (void)toggleEdit {
    _editing = !_editing;
    _editHint.hidden = !_editing;
    _editButton.backgroundColor = _editing ? [UIColor colorWithRed:1 green:0.76 blue:0.25 alpha:1] : [UIColor colorWithWhite:0.14 alpha:1];
    _editButton.tintColor = _editing ? [UIColor blackColor] : [UIColor colorWithWhite:0.65 alpha:1];
    _editButton.layer.borderColor = (_editing ? [UIColor colorWithRed:1 green:0.76 blue:0.25 alpha:1] : [UIColor colorWithWhite:0.25 alpha:1]).CGColor;
    for (DeckCell *c in _cells) c.alpha = _editing ? 0.85 : 1;
}

- (void)tabTapped:(UIButton *)t { [self showPage:t.tag]; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, gap = 10, pad = 10;
    CGFloat tabH = 32, tabW = 112;
    for (UIButton *t in _tabs) t.frame = CGRectMake(pad + t.tag * (tabW + 8), pad, tabW, tabH);
    _editButton.frame = CGRectMake(w - pad - 44, pad, 44, tabH);
    _editHint.frame = CGRectMake(pad + PAGE_COUNT * (tabW + 8), pad, w - 2 * pad - 44 - 8 - PAGE_COUNT * (tabW + 8), tabH);
    CGFloat gy = pad + tabH + gap, gh = h - gy - pad;
    CGFloat cw = (w - 2 * pad - gap * (COLS - 1)) / COLS, ch = (gh - gap * (ROWS - 1)) / ROWS;
    for (int i = 0; i < COLS * ROWS; i++) {
        _cells[i].frame = CGRectMake(pad + (i % COLS) * (cw + gap), gy + (i / COLS) * (ch + gap), cw, ch);
    }
}

#pragma mark - action

- (void)cellDown:(DeckCell *)c {
    NSString *label, *spec;
    [self resolve:_page index:c.tag label:&label spec:&spec];
    if (_editing) { [self editCell:c label:label spec:spec]; return; }
    short vk; char mods;
    if (!parseSpec(spec, &vk, &mods)) {
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        return;
    }
    [_haptic impactOccurred];
    double hold = pages[_page][c.tag].hold;
    LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, mods);
    // A held key (flight ready) shows a rising fill so it is clear when it will release.
    if (hold > 0.2) {
        CGFloat w = c.bounds.size.width, h = c.bounds.size.height;
        c.fill.frame = CGRectMake(0, h, w, 0);
        [UIView animateWithDuration:hold delay:0 options:UIViewAnimationOptionCurveLinear animations:^{
            c.fill.frame = CGRectMake(0, 0, w, h);
        } completion:^(BOOL f) { c.fill.frame = CGRectMake(0, h, w, 0); }];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LiSendKeyboardEvent(vk, KEY_ACTION_UP, mods);
    });
}

- (void)editCell:(DeckCell *)c label:(NSString *)label spec:(NSString *)spec {
    NSInteger page = _page, i = c.tag;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Edit button"
        message:@"Key examples: N, F2, ctrl+shift+K, alt+R, space, enter, tab. Clear the key to restore the default."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) { t.text = label; t.placeholder = @"Label"; }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.text = spec; t.placeholder = @"Key"; t.autocapitalizationType = UITextAutocapitalizationTypeNone; t.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *newLabel = [a.textFields[0].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *newSpec = [a.textFields[1].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSMutableDictionary *all = [([ud dictionaryForKey:@"DeckOverrides"] ?: @{}) mutableCopy];
        NSString *k = [self overrideKey:page index:i];
        short vk; char m;
        if (newSpec.length == 0) [all removeObjectForKey:k];
        else if (!parseSpec(newSpec, &vk, &m)) {
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
            return;   // unknown key: leave the button as it was
        } else all[k] = @{ @"label": newLabel.length ? newLabel : label, @"spec": newSpec };
        [ud setObject:all forKey:@"DeckOverrides"];
        [self showPage:self->_page];
    }]];
    UIViewController *vc = self.window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    [vc presentViewController:a animated:YES completion:nil];
}

- (void)releaseAll {}

@end
