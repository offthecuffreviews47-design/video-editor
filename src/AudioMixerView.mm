#import "AudioMixerView.h"

static NSColor *MixerColor(CGFloat r, CGFloat g, CGFloat b) {
    return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1.0];
}

@implementation AudioMixerView

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = MixerColor(0.075, 0.078, 0.09).CGColor;
        [self buildMixer];
    }
    return self;
}

- (NSTextField *)label:(NSString *)text size:(CGFloat)size color:(NSColor *)color {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    field.textColor = color;
    field.alignment = NSTextAlignmentCenter;
    return field;
}

- (NSView *)channelStrip:(NSString *)name {
    NSView *strip = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 112, 390)];
    strip.wantsLayer = YES;
    strip.layer.backgroundColor = MixerColor(0.12, 0.125, 0.145).CGColor;
    strip.layer.cornerRadius = 7.0;

    NSTextField *title = [self label:name size:12 color:MixerColor(0.91, 0.91, 0.94)];
    title.frame = NSMakeRect(5, 354, 102, 22);
    [strip addSubview:title];

    NSTextField *route = [self label:@"→ MASTER" size:9 color:MixerColor(0.52, 0.72, 0.82)];
    route.frame = NSMakeRect(5, 332, 102, 16);
    [strip addSubview:route];

    NSSlider *pan = [NSSlider sliderWithValue:0 minValue:-1 maxValue:1 target:nil action:nil];
    pan.frame = NSMakeRect(14, 300, 84, 20);
    pan.controlSize = NSControlSizeMini;
    [strip addSubview:pan];

    NSTextField *panLabel = [self label:@"PAN" size:9 color:MixerColor(0.60, 0.62, 0.67)];
    panLabel.frame = NSMakeRect(5, 281, 102, 14);
    [strip addSubview:panLabel];

    NSLevelIndicator *meter = [[NSLevelIndicator alloc] initWithFrame:NSMakeRect(78, 82, 13, 184)];
    meter.levelIndicatorStyle = NSLevelIndicatorStyleContinuousCapacity;
    meter.minValue = 0; meter.maxValue = 1;
    meter.warningValue = 0.78; meter.criticalValue = 0.94;
    meter.enabled = NO;
    [strip addSubview:meter];

    NSSlider *fader = [NSSlider sliderWithValue:0.82 minValue:0 maxValue:1 target:nil action:nil];
    fader.frame = NSMakeRect(20, 80, 28, 184);
    fader.vertical = YES;
    fader.controlSize = NSControlSizeSmall;
    [strip addSubview:fader];

    NSTextField *db = [self label:@"0.0 dB" size:10 color:MixerColor(0.85, 0.87, 0.90)];
    db.frame = NSMakeRect(5, 55, 102, 18);
    [strip addSubview:db];

    NSButton *mute = [NSButton checkboxWithTitle:@"M" target:nil action:nil];
    mute.frame = NSMakeRect(10, 22, 34, 20);
    [strip addSubview:mute];
    NSButton *solo = [NSButton checkboxWithTitle:@"S" target:nil action:nil];
    solo.frame = NSMakeRect(58, 22, 34, 20);
    [strip addSubview:solo];
    return strip;
}

- (void)buildMixer {
    NSTextField *heading = [self label:@"AUDIO MIXER" size:13 color:MixerColor(0.88, 0.89, 0.93)];
    heading.alignment = NSTextAlignmentLeft;
    heading.frame = NSMakeRect(22, self.bounds.size.height - 42, 220, 22);
    heading.autoresizingMask = NSViewMinYMargin;
    [self addSubview:heading];

    NSScrollView *mixerScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(18, 26, MAX(300, self.bounds.size.width - 36), 398)];
    mixerScroll.hasHorizontalScroller = YES;
    mixerScroll.hasVerticalScroller = NO;
    mixerScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    NSStackView *channels = [[NSStackView alloc] initWithFrame:NSMakeRect(0, 0, 12 * 122, 390)];
    channels.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    channels.alignment = NSLayoutAttributeBottom;
    channels.distribution = NSStackViewDistributionFill;
    channels.spacing = 10;
    channels.autoresizingMask = NSViewMaxYMargin;
    channels.frame = NSMakeRect(0, 0, 12 * 122, 390);
    for (NSString *name in @[@"Dialogue 1", @"Dialogue 2", @"Dialogue 3", @"Music 1", @"Music 2", @"SFX 1", @"SFX 2", @"Ambience", @"Foley", @"VO Bus", @"Music Bus", @"MASTER"]) {
        [channels addArrangedSubview:[self channelStrip:name]];
    }
    mixerScroll.documentView = channels;
    [self addSubview:mixerScroll];

    NSTextField *note = [self label:@"12-channel mixer layout — signal routing and live metering are being built next." size:10 color:MixerColor(0.48, 0.51, 0.58)];
    note.alignment = NSTextAlignmentLeft;
    note.frame = NSMakeRect(22, 8, 700, 14);
    [self addSubview:note];
}
@end
