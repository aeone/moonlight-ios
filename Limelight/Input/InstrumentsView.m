//  InstrumentsView.m

#import "InstrumentsView.h"
@import WebKit;


@interface InstrumentsView () <UITextFieldDelegate, WKNavigationDelegate>
@end

@implementation InstrumentsView {
    WKWebView *_web;
    UITextField *_field;
    UIButton *_go;
    UIButton *_gear;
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
    self = [super initWithFrame:CGRectZero];
    _key = key;
    // The stream host can come with its own port ("10.11.1.104:47989"): keep the address only
    if (host.length && [host componentsSeparatedByString:@":"].count == 2) {
        host = [host componentsSeparatedByString:@":"].firstObject;
    }
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    _web = [[WKWebView alloc] initWithFrame:CGRectZero];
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

    _gear = [UIButton buttonWithType:UIButtonTypeSystem];
    [_gear setTitle:@"⚙︎" forState:UIControlStateNormal];
    _gear.titleLabel.font = [UIFont systemFontOfSize:18];
    _gear.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    _gear.tintColor = [UIColor whiteColor];
    _gear.layer.cornerRadius = 14;
    [_gear addTarget:self action:@selector(gearTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_gear];

    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:_key];
    if (saved.length && [NSURL URLWithString:saved].host.length) {
        _field.text = saved;
        _diag.text = [NSString stringWithFormat:@"opening saved %@", saved];
        [self load:saved];
    } else {
        if (saved.length) [[NSUserDefaults standardUserDefaults] removeObjectForKey:_key];
        // By default, the page on the machine being streamed from. The gear changes the address.
        NSString *def = host.length ? [NSString stringWithFormat:@"http://%@:%ld/", host, (long)port] : @"";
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
    _gear.hidden = on;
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
- (void)gearTapped { [self showSetup:YES]; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, pad = 12;
    _web.frame = self.bounds;
    _gear.frame = CGRectMake(w - 28 - 8, 8, 28, 28);
    _diag.frame = CGRectMake(8, 4, w - 56, 44);
    CGFloat hintH = ceil([_hint sizeThatFits:CGSizeMake(w - 2 * pad, CGFLOAT_MAX)].height);
    _hint.frame = CGRectMake(pad, pad, w - 2 * pad, MIN(hintH, MAX(40, h - 34 - 2 * pad - 8)));
    CGFloat y = CGRectGetMaxY(_hint.frame) + 8;
    _status.frame = CGRectMake(pad, y + 42, w - 2 * pad, 90);
    _go.frame = CGRectMake(w - pad - 56, y, 56, 34);
    _field.frame = CGRectMake(pad, y, w - 2 * pad - 62, 34);
}

@end
