//  InstrumentsView.m

#import "InstrumentsView.h"
@import WebKit;

static NSString *const kURLKey = @"InstrumentsURL";

@interface InstrumentsView () <UITextFieldDelegate>
@end

@implementation InstrumentsView {
    WKWebView *_web;
    UITextField *_field;
    UIButton *_go;
    UIButton *_gear;
    UILabel *_hint;
}

- (instancetype)initWithHost:(NSString *)host {
    self = [super initWithFrame:CGRectZero];
    self.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    _web = [[WKWebView alloc] initWithFrame:CGRectZero];
    _web.opaque = NO;
    _web.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    _web.scrollView.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    [self addSubview:_web];

    _hint = [[UILabel alloc] init];
    _hint.numberOfLines = 0;
    _hint.textColor = [UIColor colorWithWhite:0.7 alpha:1];
    _hint.font = [UIFont systemFontOfSize:13];
    _hint.text = @"Address of the instruments page. On the PC, open SC Telemetry Deck > Options > Tablet / phone, allow local network access, and paste the address shown there (it includes a token).";
    [self addSubview:_hint];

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

    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kURLKey];
    if (saved.length) {
        _field.text = saved;
        [self load:saved];
    } else {
        _field.text = host.length ? [NSString stringWithFormat:@"http://%@:8743/", host] : @"";
        [self showSetup:YES];
    }
    return self;
}

- (void)showSetup:(BOOL)on {
    _field.hidden = _go.hidden = _hint.hidden = !on;
    _web.hidden = on;
    _gear.hidden = on;
    if (on) [_field becomeFirstResponder]; else [_field resignFirstResponder];
}

- (void)load:(NSString *)text {
    NSString *t = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![t hasPrefix:@"http://"] && ![t hasPrefix:@"https://"]) t = [@"http://" stringByAppendingString:t];
    NSURL *url = [NSURL URLWithString:t];
    if (url == nil) return;
    [[NSUserDefaults standardUserDefaults] setObject:t forKey:kURLKey];
    [_web loadRequest:[NSURLRequest requestWithURL:url]];
}

- (void)openTapped {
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
    _hint.frame = CGRectMake(pad, pad, w - 2 * pad, MIN(70, h * 0.3));
    CGFloat y = CGRectGetMaxY(_hint.frame) + 8;
    _go.frame = CGRectMake(w - pad - 56, y, 56, 34);
    _field.frame = CGRectMake(pad, y, w - 2 * pad - 62, 34);
}

@end
