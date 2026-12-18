//  InstrumentsView.m

#import "InstrumentsView.h"
#import "SVGIcon.h"
@import WebKit;


@interface InstrumentsView () <UITextFieldDelegate, WKNavigationDelegate>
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

- (instancetype)initWithHost:(NSString *)host {
    return [self initWithHost:host port:8743 key:@"InstrumentsURL"];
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
    _hint.text = @"Instruments shows a web page from your PC in this half, such as the Star Citizen telemetry deck.\n\nOn the PC, open SC Telemetry Deck > Options > Tablet / phone, allow local network access, then tap the box below and enter the address shown there (it includes a token), and tap Open.";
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
    _field.placeholder = @"http://pc-address:8743/…";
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
    return @[ @{@"title": @"Star Citizen telemetry deck page", @"key": @"InstrumentsURL", @"port": @8743},
              @{@"title": @"WoW companion page", @"key": @"WowCompanionURL", @"port": @8744} ];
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
            UIButton *sc = [self button:@"  Open the Star Citizen telemetry deck" action:@selector(openTelemetry) tag:0];
            [sc setImage:[SVGIcon imageNamed:@"ship" pointSize:22] forState:UIControlStateNormal];
            sc.tintColor = [UIColor colorWithRed:0.4 green:0.75 blue:1 alpha:1];
            [_rows addObject:sc];
        }
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:p[@"key"]];
        NSString *def = _host.length ? [NSString stringWithFormat:@"http://%@:%@/", _host, p[@"port"]] : @"(no stream host)";
        [_rows addObject:[self label:p[@"title"] size:15 color:fg bold:YES]];
        [_rows addObject:[self label:saved.length ? saved : [def stringByAppendingString:@"  (default: the stream host)"] size:13 color:dim bold:NO]];
        [_rows addObject:[self button:@"Change address" action:@selector(change:) tag:i]];
        if (saved.length) [_rows addObject:[self button:@"Use the default" action:@selector(useDefault:) tag:i]];
        i++;
    }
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
        f.text = saved.length ? saved : (self->_host.length ? [NSString stringWithFormat:@"http://%@:%@/", self->_host, p[@"port"]] : @"");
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
