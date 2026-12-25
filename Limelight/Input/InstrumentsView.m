//  InstrumentsView.m

#import "InstrumentsView.h"
#import "SVGIcon.h"
#import "SceneDelegate.h"
#import "ControllerSupport.h"
#import "Controller.h"
#import "Limelight.h"
#import "SillInputHook.h"
#import "InputLayouts.h"
#import "Moonlight-Swift.h"
@import WebKit;


@interface InstrumentsView () <UITextFieldDelegate, WKNavigationDelegate, WKScriptMessageHandler>
@end

@implementation InstrumentsView {
    WKWebView *_web;
    UITextField *_field;
    UIButton *_go;
    UILabel *_hint;
    NSString *_key;
    UILabel *_status;
    UILabel *_diag;
    BOOL _triedFallback;
}

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message {
    if (_onBridge && [message.body isKindOfClass:[NSDictionary class]]) _onBridge(message.body);
}

- (instancetype)initWithHost:(NSString *)host {
    // Star Citizen Game Telemetry: the helper's /sct/ page (readouts + game actions), on the shared helper port.
    // A new key: an address saved for the old SC Telemetry Deck (port 8743) must not override it.
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"InstrumentsURL"];
    return [self initWithHost:host port:8744 key:@"SCTelemetryURL" path:@"sct/"];
}

- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port key:(NSString *)key {
    return [self initWithHost:host port:port key:key path:@""];
}

- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port key:(NSString *)key path:(NSString *)path {
    self = [super initWithFrame:CGRectZero];
    _key = key;
    // The stream host can come with its own port ("10.11.1.104:47989"): keep the address only
    if (host.length && [host componentsSeparatedByString:@":"].count == 2) {
        host = [host componentsSeparatedByString:@":"].firstObject;
    }
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    // No double-tap or pinch zoom inside the pages: they are controls, not documents
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    NSString *js = @"var s=document.createElement('style');s.textContent='html,body{touch-action:manipulation}';(document.head||document.documentElement).appendChild(s);"
                   @"var m=document.querySelector('meta[name=viewport]');if(!m){m=document.createElement('meta');m.name='viewport';(document.head||document.documentElement).appendChild(m);}"
                   @"m.content='width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover';";
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:js injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];
    [cfg.userContentController addScriptMessageHandler:self name:@"bridge"];
    if (port == HostHelper.port) {
        // The PC helper's pages: their actions carry the shared key
        NSString *keyJS = [[HostHelper shared] pageScript];
        if (keyJS.length) [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:keyJS injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    }
    _web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    _web.scrollView.pinchGestureRecognizer.enabled = NO;
    _web.navigationDelegate = self;
    _web.opaque = NO;
    _web.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    _web.scrollView.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    [self addSubview:_web];

    _hint = [[UILabel alloc] init];
    _hint.numberOfLines = 0;
    _hint.textColor = [UIColor colorWithWhite:0.7 alpha:1];
    _hint.font = [UIFont systemFontOfSize:14];
    _hint.text = @"Instruments shows a page from the helper on your PC in this half, such as Star Citizen's live telemetry.\n\nThe helper serves it at http://pc-address:8744/sct/. In Star Citizen, turn on Game Telemetry and Game Telemetry Actions (Options > Comms, FOIP, VR & Head Tracking). Tap the box below to change the address, then Open.";
    [self addSubview:_hint];

    _status = [[UILabel alloc] init];
    _status.numberOfLines = 0;
    _status.textColor = [UIColor colorWithRed:1 green:0.55 blue:0.5 alpha:1];
    _status.font = [UIFont systemFontOfSize:13];
    _status.hidden = YES;
    [self addSubview:_status];

    _diag = [[UILabel alloc] init];
    _diag.numberOfLines = 3;
    _diag.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    _diag.textColor = [UIColor colorWithRed:1 green:0.85 blue:0.3 alpha:1];
    _diag.userInteractionEnabled = NO;
    [self addSubview:_diag];

    _field = [[UITextField alloc] init];
    _field.borderStyle = UITextBorderStyleRoundedRect;
    _field.keyboardType = UIKeyboardTypeURL;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.returnKeyType = UIReturnKeyGo;
    _field.clearButtonMode = UITextFieldViewModeWhileEditing;
    _field.delegate = self;
    _field.placeholder = @"http://pc-address:8744/sct/";
    [self addSubview:_field];

    _go = [UIButton buttonWithType:UIButtonTypeSystem];
    [_go setTitle:@"Open" forState:UIControlStateNormal];
    [_go addTarget:self action:@selector(openTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_go];

    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:_key];
    if (saved.length && [NSURL URLWithString:saved].host.length) {
        _field.text = saved;
        _diag.text = [NSString stringWithFormat:@"opening saved %@", saved];
        [self load:saved];
        [self showSetup:NO];   // the explanation and address box stay hidden unless the page fails to open
    } else {
        if (saved.length) [[NSUserDefaults standardUserDefaults] removeObjectForKey:_key];
        // By default, the page on the machine being streamed from. The gear changes the address.
        NSString *def = host.length ? [NSString stringWithFormat:@"http://%@:%ld/%@", host, (long)port, path ?: @""] : @"";
        _field.text = def;
        if (def.length) {
            NSURL *url = [NSURL URLWithString:def];
            _diag.text = [NSString stringWithFormat:@"opening %@", def];
            if (url) [_web loadRequest:[NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6]];
            [self showSetup:NO];
        } else {
            [self showSetup:YES];
        }
    }
    return self;
}

- (void)showSetup:(BOOL)on {
    _field.hidden = _go.hidden = _hint.hidden = !on;
    _web.hidden = on;
    _diag.hidden = on;
    // The keyboard comes up only when the address box is tapped, so the explanation stays readable
    if (!on) [_field resignFirstResponder];
}

- (void)load:(NSString *)text {
    NSString *t = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![t hasPrefix:@"http://"] && ![t hasPrefix:@"https://"]) t = [@"http://" stringByAppendingString:t];
    NSURL *url = [NSURL URLWithString:t];
    if (url == nil || url.host.length == 0) {
        _status.text = [NSString stringWithFormat:@"%@ is not a usable address.", t];
        _status.hidden = NO;
        [self showSetup:YES];
        _status.hidden = NO;
        return;
    }
    [[NSUserDefaults standardUserDefaults] setObject:t forKey:_key];
    [_web loadRequest:[NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6]];
}

- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)n {
    _diag.text = [NSString stringWithFormat:@"loading %@", w.URL.absoluteString ?: _field.text];
}
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n {
    NSString *u = w.URL.absoluteString ?: @"";
    _diag.text = [NSString stringWithFormat:@"loaded %@", u];
    [w evaluateJavaScript:@"document.body ? document.body.innerText.length + ' chars: ' + document.body.innerText.slice(0,60).replace(/\\n/g,' ') : 'no body'" completionHandler:^(id res, NSError *err) {
        BOOL ok = !err && [res isKindOfClass:NSString.class] && ![(NSString *)res hasPrefix:@"0 chars"] && ![(NSString *)res isEqualToString:@"no body"];
        self->_diag.text = [NSString stringWithFormat:@"loaded %@\n%@", u, err ? err.localizedDescription : res];
        self->_diag.hidden = ok;   // only keep the line when the page came up empty
    }];
}
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)error {
    [self navFailed:error url:w.URL ?: nil];
}
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)error {
    [self navFailed:error url:w.URL ?: nil];
}
- (void)navFailed:(NSError *)error url:(NSURL *)url {
    if (error.code == NSURLErrorCancelled) return;
    if (self.fallbackURL.length && !_triedFallback) {
        _triedFallback = YES;
        _field.text = self.fallbackURL;
        [self load:self.fallbackURL];
        return;
    }
    _status.text = [NSString stringWithFormat:@"Couldn't open %@\n%@\nTap the box to change the address, then Open.", _field.text, error.localizedDescription];
    _status.hidden = NO;
    [self showSetup:YES];
    _status.hidden = NO;
}

- (void)openTapped {
    _status.hidden = YES;
    _triedFallback = YES;
    if (_field.text.length == 0) return;
    [self load:_field.text];
    [self showSetup:NO];
}

- (BOOL)textFieldShouldReturn:(UITextField *)f { [self openTapped]; return NO; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, pad = 12;
    _web.frame = self.bounds;
    _diag.frame = CGRectMake(8, 4, w - 16, 44);
    CGFloat hintH = ceil([_hint sizeThatFits:CGSizeMake(w - 2 * pad, CGFLOAT_MAX)].height);
    _hint.frame = CGRectMake(pad, pad, w - 2 * pad, MIN(hintH, MAX(40, h - 34 - 2 * pad - 8)));
    CGFloat y = CGRectGetMaxY(_hint.frame) + 8;
    _status.frame = CGRectMake(pad, y + 42, w - 2 * pad, 90);
    _go.frame = CGRectMake(w - pad - 56, y, 56, 34);
    _field.frame = CGRectMake(pad, y, w - 2 * pad - 62, 34);
}

@end


// ---------------------------------------------------------------------------------------------
// The one settings pane for the whole bottom half (its own tab): where the pages come from, and resets.
@implementation InstrumentsSettingsView {
    UIScrollView *_scroll;
    NSMutableArray<UIView *> *_rows;
}

static NSArray<NSDictionary *> *SettingsPages(void) {
    return @[ @{@"title": @"Star Citizen telemetry page", @"key": @"SCTelemetryURL", @"port": @8744, @"path": @"sct/"},
              @{@"title": @"WoW companion page", @"key": @"WowCompanionURL", @"port": @8744, @"path": @""} ];
}

- (instancetype)initWithHost:(NSString *)host {
    self = [super initWithFrame:CGRectZero];
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    _host = [host copy];
    _scroll = [[UIScrollView alloc] init];
    [self addSubview:_scroll];
    [self rebuild];
    return self;
}

- (UIViewController *)owner {
    for (UIResponder *r = self; r; r = r.nextResponder) if ([r isKindOfClass:UIViewController.class]) return (UIViewController *)r;
    return nil;
}

- (UILabel *)label:(NSString *)t size:(CGFloat)s color:(UIColor *)c bold:(BOOL)bold {
    UILabel *l = [UILabel new];
    l.text = t; l.textColor = c; l.numberOfLines = 0;
    l.font = [UIFont systemFontOfSize:s weight:bold ? UIFontWeightSemibold : UIFontWeightRegular];
    return l;
}

- (UIButton *)button:(NSString *)t action:(SEL)sel tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    b.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
    b.layer.cornerRadius = 8; b.tag = tag;
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)rebuild {
    for (UIView *v in _rows) [v removeFromSuperview];
    _rows = [NSMutableArray array];
    UIColor *dim = [UIColor colorWithWhite:0.6 alpha:1], *fg = [UIColor colorWithWhite:0.92 alpha:1];
    [_rows addObject:[self label:@"Settings" size:20 color:fg bold:YES]];
    NSInteger i = 0;
    for (NSDictionary *p in SettingsPages()) {
        if (i == 1) {
            [_rows addObject:[self label:@"Other" size:20 color:fg bold:YES]];
            UIButton *sc = [self button:@"  Open Star Citizen telemetry" action:@selector(openTelemetry) tag:0];
            [sc setImage:[SVGIcon imageNamed:@"ship" pointSize:22] forState:UIControlStateNormal];
            sc.tintColor = [UIColor colorWithRed:0.4 green:0.75 blue:1 alpha:1];
            [_rows addObject:sc];
        }
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:p[@"key"]];
        NSString *def = _host.length ? [NSString stringWithFormat:@"http://%@:%@/%@", _host, p[@"port"], p[@"path"]] : @"(no stream host)";
        [_rows addObject:[self label:p[@"title"] size:15 color:fg bold:YES]];
        [_rows addObject:[self label:saved.length ? saved : [def stringByAppendingString:@"  (default: the stream host)"] size:13 color:dim bold:NO]];
        [_rows addObject:[self button:@"Change address" action:@selector(change:) tag:i]];
        if (saved.length) [_rows addObject:[self button:@"Use the default" action:@selector(useDefault:) tag:i]];
        i++;
    }
    [_rows addObject:[self label:@"Input layout" size:15 color:fg bold:YES]];
    [_rows addObject:[self label:@"Remaps the pad's buttons (to other buttons, keys or the mouse, with hold layers) before they go to the stream. Applies at once." size:13 color:dim bold:NO]];
    [_rows addObject:[self button:[@"Input layout: " stringByAppendingString:[self activeLayoutTitle]] action:@selector(chooseInputLayout:) tag:0]];
    [_rows addObject:[self label:@"Stream" size:15 color:fg bold:YES]];
    [_rows addObject:[self label:@"The eye button at the top right hides the stream and gives the companion the whole screen; it stays connected, so keys and pages still work. Tap it again to show the stream." size:13 color:dim bold:NO]];
    BOOL hiddenAtStart = [[NSUserDefaults standardUserDefaults] boolForKey:@"CompanionOnlyAtStart"];
    [_rows addObject:[self button:hiddenAtStart ? @"Start with the stream hidden: On" : @"Start with the stream hidden: Off" action:@selector(toggleCompanionOnlyAtStart) tag:0]];
    [_rows addObject:[self label:@"External screen" size:15 color:fg bold:YES]];
    BOOL phoneToo = [[NSUserDefaults standardUserDefaults] boolForKey:ExternalDisplayPhoneShowsStreamKey];
    [_rows addObject:[self label:phoneToo
        ? @"The phone shows the stream too (with its touch controls), and the external screen shows a copy."
        : @"The stream moves to the external screen and the phone is the companion: panes where the stream was (the eye button gives one pane the whole phone)."
                            size:13 color:dim bold:NO]];
    [_rows addObject:[self button:phoneToo ? @"Make the phone the companion" : @"Show the stream on the phone too" action:@selector(toggleExternalDisplayMode) tag:0]];
    [_rows addObject:[self label:@"While a screen is connected, the button next to the eye switches between the two." size:12 color:dim bold:NO]];
    [_rows addObject:[self label:@"Deck" size:15 color:fg bold:YES]];
    BOOL edited = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"DeckOverrides"].count > 0;
    [_rows addObject:[self label:edited ? @"Some buttons have been renamed or rebound (pencil on the Deck tab)." : @"Buttons are at their defaults." size:13 color:dim bold:NO]];
    if (edited) [_rows addObject:[self button:@"Reset all deck buttons" action:@selector(resetDeck) tag:0]];
    [_rows addObject:[self label:@"Changes to an address apply the next time that tab is opened." size:12 color:dim bold:NO]];
    for (UIView *v in _rows) [_scroll addSubview:v];
    [self setNeedsLayout];
}

- (void)change:(UIButton *)b {
    NSDictionary *p = SettingsPages()[b.tag];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:p[@"title"] message:@"Address of the page, e.g. http://100.117.150.48:8744/" preferredStyle:UIAlertControllerStyleAlert];
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:p[@"key"]];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) {
        f.text = saved.length ? saved : (self->_host.length ? [NSString stringWithFormat:@"http://%@:%@/%@", self->_host, p[@"port"], p[@"path"]] : @"");
        f.keyboardType = UIKeyboardTypeURL; f.autocapitalizationType = UITextAutocapitalizationTypeNone; f.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *t = [a.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (t.length == 0) return;
        if (![t hasPrefix:@"http://"] && ![t hasPrefix:@"https://"]) t = [@"http://" stringByAppendingString:t];
        if ([NSURL URLWithString:t].host.length == 0) return;
        [[NSUserDefaults standardUserDefaults] setObject:t forKey:p[@"key"]];
        [self rebuild];
    }]];
    [[self owner] presentViewController:a animated:YES completion:nil];
}

- (void)openTelemetry {
    if (self.onOpenTelemetry) self.onOpenTelemetry();
}

- (void)useDefault:(UIButton *)b {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:SettingsPages()[b.tag][@"key"]];
    [self rebuild];
}

- (NSString *)activeLayoutTitle {
    NSString *active = [InputLayouts activeId];
    for (NSDictionary *l in [InputLayouts available]) if ([l[@"id"] isEqualToString:active]) return l[@"title"];
    return @"Off";
}

- (void)chooseInputLayout:(UIButton *)b {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Input layout" message:@"The layouts bundled with the app (input-layouts/ in the repo)" preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:@"Off: buttons as they are" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [InputLayouts setActiveId:nil];
        [self rebuild];
    }]];
    for (NSDictionary *l in [InputLayouts available]) {
        [a addAction:[UIAlertAction actionWithTitle:l[@"title"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [InputLayouts setActiveId:l[@"id"]];
            [self rebuild];
        }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = b;
    a.popoverPresentationController.sourceRect = b.bounds;
    [[self owner] presentViewController:a animated:YES completion:nil];
}

- (void)toggleCompanionOnlyAtStart {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:![d boolForKey:@"CompanionOnlyAtStart"] forKey:@"CompanionOnlyAtStart"];
    [self rebuild];
}

- (void)toggleExternalDisplayMode {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:![d boolForKey:ExternalDisplayPhoneShowsStreamKey] forKey:ExternalDisplayPhoneShowsStreamKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:ExternalDisplayChangedNotification object:nil];
    [self rebuild];
}

- (void)resetDeck {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"DeckOverrides"];
    [self rebuild];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _scroll.frame = self.bounds;
    CGFloat pad = 16, w = MIN(self.bounds.size.width - 2 * pad, 520), y = pad;
    for (UIView *v in _rows) {
        CGFloat h = [v isKindOfClass:UIButton.class] ? 38 : ceil([v sizeThatFits:CGSizeMake(w, CGFLOAT_MAX)].height);
        CGFloat bw = [v isKindOfClass:UIButton.class] ? MIN(w, 320) : w;
        v.frame = CGRectMake(pad, y, bw, h);
        y += h + ([v isKindOfClass:UIButton.class] ? 8 : 4);
        if ([v isKindOfClass:UILabel.class] && ((UILabel *)v).font.pointSize >= 15) y += 2;
    }
    _scroll.contentSize = CGSizeMake(self.bounds.size.width, y + pad);
}
@end


@implementation SCInputSender {
    ControllerSupport *_support;
    Controller *_ctl;
    NSMutableDictionary<NSString *, NSArray *> *_held;   // "dev:k" -> the parts being held
}

- (instancetype)initWithSupport:(ControllerSupport *)support controller:(Controller *)ctl {
    self = [super init];
    _support = support; _ctl = ctl; _held = [NSMutableDictionary dictionary];
    return self;
}

static NSDictionary<NSString *, NSNumber *> *KeyCodes(void) {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (char c = 'a'; c <= 'z'; c++) m[[NSString stringWithFormat:@"%c", c]] = @(0x41 + (c - 'a'));
        for (char c = '0'; c <= '9'; c++) m[[NSString stringWithFormat:@"%c", c]] = @(0x30 + (c - '0'));
        for (int i = 1; i <= 12; i++) m[[NSString stringWithFormat:@"f%d", i]] = @(0x6F + i);
        for (int i = 0; i <= 9; i++) m[[NSString stringWithFormat:@"np_%d", i]] = @(0x60 + i);
        [m addEntriesFromDictionary:@{
            @"np_add": @0x6B, @"np_subtract": @0x6D, @"np_multiply": @0x6A, @"np_divide": @0x6F, @"np_period": @0x6E,
            @"space": @0x20, @"tab": @0x09, @"enter": @0x0D, @"escape": @0x1B, @"backspace": @0x08,
            @"up": @0x26, @"down": @0x28, @"left": @0x25, @"right": @0x27,
            @"home": @0x24, @"end": @0x23, @"pgup": @0x21, @"pgdn": @0x22, @"insert": @0x2D, @"delete": @0x2E,
            @"comma": @0xBC, @"period": @0xBE, @"slash": @0xBF, @"semicolon": @0xBA, @"apostrophe": @0xDE,
            @"lbracket": @0xDB, @"rbracket": @0xDD, @"backslash": @0xDC, @"minus": @0xBD, @"equals": @0xBB, @"grave": @0xC0,
            @"capslock": @0x14, @"pause": @0x13, @"print": @0x2C, @"scrolllock": @0x91,
            @"lshift": @0xA0, @"rshift": @0xA1, @"lctrl": @0xA2, @"rctrl": @0xA3, @"lalt": @0xA4, @"ralt": @0xA5}];
        d = m;
    });
    return d;
}

static int PadFlag(NSString *t) {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        d = @{@"a": @(A_FLAG), @"b": @(B_FLAG), @"x": @(X_FLAG), @"y": @(Y_FLAG), @"back": @(BACK_FLAG), @"start": @(PLAY_FLAG),
              @"shoulderl": @(LB_FLAG), @"shoulderr": @(RB_FLAG), @"thumbl": @(LS_CLK_FLAG), @"thumbr": @(RS_CLK_FLAG),
              @"dpad_up": @(UP_FLAG), @"dpad_down": @(DOWN_FLAG), @"dpad_left": @(LEFT_FLAG), @"dpad_right": @(RIGHT_FLAG)};
    });
    return [d[t] intValue];
}

static char ModBit(NSString *t) {
    if ([t isEqualToString:@"lshift"] || [t isEqualToString:@"rshift"]) return 1;
    if ([t isEqualToString:@"lctrl"] || [t isEqualToString:@"rctrl"]) return 2;
    if ([t isEqualToString:@"lalt"] || [t isEqualToString:@"ralt"]) return 4;
    return 0;
}

// One part of a token: down or up
- (void)part:(NSString *)t dev:(NSString *)dev down:(BOOL)down mods:(char)mods {
    if ([dev isEqualToString:@"gp"]) {
        if ([t isEqualToString:@"triggerl_btn"]) [_support updateLeftTrigger:_ctl left:down ? 0xFF : 0];
        else if ([t isEqualToString:@"triggerr_btn"]) [_support updateRightTrigger:_ctl right:down ? 0xFF : 0];
        else if ([t isEqualToString:@"triggerl_r_btn"]) {
            [_support updateLeftTrigger:_ctl left:down ? 0xFF : 0];
            [_support updateRightTrigger:_ctl right:down ? 0xFF : 0];
        } else {
            int f = PadFlag(t);
            if (!f) return;
            if (down) [_support setButtonFlag:_ctl flags:f]; else [_support clearButtonFlag:_ctl flags:f];
        }
        [_support updateFinished:_ctl];
        return;
    }
    NSString *act = down ? @"d" : @"u";
    (void)act;
    int btn = [t isEqualToString:@"mouse1"] ? BUTTON_LEFT : [t isEqualToString:@"mouse2"] ? BUTTON_RIGHT
            : [t isEqualToString:@"mouse3"] ? BUTTON_MIDDLE : 0;
    if (btn) { LiSendMouseButtonEvent(down ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, btn); return; }
    if ([t hasPrefix:@"mwheel_"]) {
        if (down) LiSendHighResScrollEvent([t hasSuffix:@"up"] ? 120 : -120);
        return;
    }
    NSNumber *vk = KeyCodes()[t];
    if (vk) LiSendKeyboardEvent(0x8000 | vk.shortValue, down ? KEY_ACTION_DOWN : KEY_ACTION_UP, mods);
}

- (void)tokens:(NSArray<NSString *> *)ts dev:(NSString *)dev down:(BOOL)down {
    char mods = 0;
    for (NSString *t in ts) mods |= ModBit(t);
    NSEnumerator *order = down ? ts.objectEnumerator : ts.reverseObjectEnumerator;
    for (NSString *t in order) [self part:t dev:dev down:down mods:mods];
}

- (void)handle:(NSDictionary *)msg {
    NSString *t = msg[@"t"], *dev = msg[@"dev"] ?: @"kb", *k = msg[@"k"];
    if (![k isKindOfClass:[NSString class]] || !k.length) return;
    int taps = MAX(1, [msg[@"taps"] intValue]);
    NSArray *ts = [k componentsSeparatedByString:@"+"];
    NSString *id_ = [NSString stringWithFormat:@"%@:%@", dev, k];
    if ([t isEqualToString:@"down"]) {
        if (_held[id_]) return;
        _held[id_] = ts;
        // an earlier taps-1 are quick complete taps; the last press stays down until release
        for (int i = 1; i < taps; i++) {
            [self tokens:ts dev:dev down:YES];
            [self tokens:ts dev:dev down:NO];
        }
        [self tokens:ts dev:dev down:YES];
    } else if ([t isEqualToString:@"up"]) {
        NSArray *h = _held[id_];
        if (!h) return;
        [_held removeObjectForKey:id_];
        [self tokens:h dev:dev down:NO];
    }
}

- (void)releaseAll {
    for (NSString *id_ in _held.allKeys) {
        NSString *dev = [id_ hasPrefix:@"gp:"] ? @"gp" : @"kb";
        [self tokens:_held[id_] dev:dev down:NO];
    }
    [_held removeAllObjects];
}
@end
