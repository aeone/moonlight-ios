//  A companion tab that is just the iOS keyboard (dictation, autocorrect and other languages too).
//  The view itself takes the keyboard's input (UIKeyInput), so no text field holds on to text.

#import "SystemKeyboardView.h"
#include <Limelight.h>
#import "SillInputHook.h"

@implementation SystemKeyboardView {
    UILabel *_echo;          // the last few things typed, so it is clear the keys went somewhere
    UIButton *_toggle;
    NSMutableString *_recent;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
    _recent = [NSMutableString string];
    _echo = [[UILabel alloc] init];
    _echo.textColor = [UIColor colorWithWhite:0.85 alpha:1];
    _echo.font = [UIFont monospacedSystemFontOfSize:17 weight:UIFontWeightRegular];
    _echo.textAlignment = NSTextAlignmentRight;
    _echo.lineBreakMode = NSLineBreakByTruncatingHead;
    _echo.text = @"Typing goes to the host";
    [self addSubview:_echo];
    _toggle = [UIButton buttonWithType:UIButtonTypeSystem];
    [_toggle setTitle:@"Show keyboard" forState:UIControlStateNormal];
    _toggle.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    [_toggle addTarget:self action:@selector(toggleTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_toggle];
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showKeyboard)]];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    _toggle.frame = CGRectMake(12, 8, 160, 36);
    _echo.frame = CGRectMake(180, 8, b.size.width - 192, 36);
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window != nil) {
        // open the keyboard as soon as the tab is chosen
        dispatch_async(dispatch_get_main_queue(), ^{ [self showKeyboard]; });
    }
}

- (void)removeFromSuperview {
    [self resignFirstResponder];
    [super removeFromSuperview];
}

- (void)toggleTapped { self.isFirstResponder ? [self hideKeyboard] : [self showKeyboard]; }
- (void)showKeyboard { if (self.window) [self becomeFirstResponder]; [self updateToggle]; }
- (void)hideKeyboard { [self resignFirstResponder]; [self updateToggle]; }
- (void)updateToggle {
    [_toggle setTitle:self.isFirstResponder ? @"Hide keyboard" : @"Show keyboard" forState:UIControlStateNormal];
}

- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)resignFirstResponder { BOOL r = [super resignFirstResponder]; [self updateToggle]; return r; }

// UITextInputTraits: send what was typed, not what autocorrect guesses afterwards
- (UITextAutocorrectionType)autocorrectionType { return UITextAutocorrectionTypeNo; }
- (UITextAutocapitalizationType)autocapitalizationType { return UITextAutocapitalizationTypeNone; }
- (UITextSpellCheckingType)spellCheckingType { return UITextSpellCheckingTypeNo; }
- (UITextSmartQuotesType)smartQuotesType { return UITextSmartQuotesTypeNo; }
- (UITextSmartDashesType)smartDashesType { return UITextSmartDashesTypeNo; }
- (UIKeyboardAppearance)keyboardAppearance { return UIKeyboardAppearanceDark; }

// one queue, so text and keys reach the host in the order they were typed
static dispatch_queue_t SendQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("SystemKeyboardSend", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return q;
}

static void TapKey(short vk) {
    dispatch_async(SendQueue(), ^{
        LiSendKeyboardEvent(vk, KEY_ACTION_DOWN, 0);
        usleep(30 * 1000);
        LiSendKeyboardEvent(vk, KEY_ACTION_UP, 0);
    });
}

- (void)echo:(NSString *)s {
    [_recent appendString:s];
    if (_recent.length > 80) [_recent deleteCharactersInRange:NSMakeRange(0, _recent.length - 80)];
    _echo.text = _recent;
}

- (BOOL)hasText { return YES; }   // so Backspace always reaches us

- (void)insertText:(NSString *)text {
    // a run of text, split at Return and Tab, which go as keys
    NSMutableString *run = [NSMutableString string];
    void (^flush)(void) = ^{
        if (run.length == 0) return;
        NSString *t = [run copy];
        [run setString:@""];
        dispatch_async(SendQueue(), ^{
            const char *u = t.UTF8String;
            LiSendUtf8TextEvent(u, (unsigned int)strlen(u));
        });
    };
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\n' || c == '\r') { flush(); TapKey(0x0D); }
        else if (c == '\t') { flush(); TapKey(0x09); }
        else [run appendFormat:@"%C", c];
    }
    flush();
    [self echo:[[text stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"] stringByReplacingOccurrencesOfString:@"\t" withString:@"⇥"]];
}

- (void)deleteBackward {
    TapKey(0x08);
    if (_recent.length > 0) [_recent deleteCharactersInRange:NSMakeRange(_recent.length - 1, 1)];
    _echo.text = _recent;
}

@end
