#import "AudioMixerView.h"
#import <math.h>

static NSColor *MixerColor(CGFloat r, CGFloat g, CGFloat b) {
    return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1.0];
}

@interface AudioMixerView ()
@property(nonatomic, strong) NSStackView *channels;
@end

@implementation AudioMixerView

- (instancetype)initWithFrame:(NSRect)frame {
    self=[super initWithFrame:frame];
    if(self) {
        self.wantsLayer=YES;
        self.layer.backgroundColor=MixerColor(0.075,0.078,0.09).CGColor;
        _audioTracks=@[];
        [self buildMixer];
    }
    return self;
}
- (NSTextField *)label:(NSString *)text size:(CGFloat)size color:(NSColor *)color {
    NSTextField *field=[NSTextField labelWithString:text];
    field.font=[NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    field.textColor=color;
    field.alignment=NSTextAlignmentCenter;
    return field;
}
- (void)buildMixer {
    NSTextField *heading=[self label:@"AUDIO MIXER" size:13 color:MixerColor(0.88,0.89,0.93)];
    heading.alignment=NSTextAlignmentLeft;
    heading.frame=NSMakeRect(22,self.bounds.size.height-42,220,22);
    heading.autoresizingMask=NSViewMinYMargin;
    [self addSubview:heading];

    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(18,30,MAX(300,self.bounds.size.width-36),self.bounds.size.height-88)];
    scroll.hasHorizontalScroller=YES;
    scroll.hasVerticalScroller=NO;
    scroll.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    self.channels=[[NSStackView alloc] initWithFrame:NSMakeRect(0,0,0,390)];
    self.channels.orientation=NSUserInterfaceLayoutOrientationHorizontal;
    self.channels.alignment=NSLayoutAttributeBottom;
    self.channels.distribution=NSStackViewDistributionFill;
    self.channels.spacing=10;
    scroll.documentView=self.channels;
    [self addSubview:scroll];

    NSTextField *note=[self label:@"Track faders affect sequence playback and export. Pan and mute/solo controls are not connected yet." size:10 color:MixerColor(0.56,0.58,0.64)];
    note.alignment=NSTextAlignmentLeft;
    note.frame=NSMakeRect(22,8,800,14);
    note.autoresizingMask=NSViewMaxXMargin|NSViewMaxYMargin;
    [self addSubview:note];
    [self rebuildChannels];
}
- (NSView *)channelStrip:(NSDictionary *)descriptor {
    NSInteger track=[descriptor[@"trackIndex"] integerValue];
    NSString *name=descriptor[@"name"] ?: [NSString stringWithFormat:@"Audio %ld",(long)track];
    CGFloat volume=[descriptor[@"volume"] doubleValue];
    CGFloat panValue=[descriptor[@"pan"] doubleValue];
    NSView *strip=[[NSView alloc] initWithFrame:NSMakeRect(0,0,112,390)];
    strip.wantsLayer=YES;
    strip.layer.backgroundColor=MixerColor(0.12,0.125,0.145).CGColor;
    strip.layer.cornerRadius=7.0;

    NSTextField *title=[self label:name size:12 color:MixerColor(0.91,0.91,0.94)];
    title.frame=NSMakeRect(5,354,102,22);
    [strip addSubview:title];
    NSTextField *route=[self label:@"→ MASTER" size:9 color:MixerColor(0.52,0.72,0.82)];
    route.frame=NSMakeRect(5,332,102,16);
    [strip addSubview:route];

    NSSlider *pan=[NSSlider sliderWithValue:panValue minValue:-1 maxValue:1 target:self action:@selector(panChanged:)];
    pan.tag=(NSInteger)track;
    pan.frame=NSMakeRect(14,300,84,20);
    pan.controlSize=NSControlSizeMini;
    [strip addSubview:pan];
    NSTextField *panLabel=[self label:@"PAN" size:9 color:MixerColor(0.60,0.62,0.67)];
    panLabel.frame=NSMakeRect(5,281,102,14);
    [strip addSubview:panLabel];

    NSLevelIndicator *meter=[[NSLevelIndicator alloc] initWithFrame:NSMakeRect(78,82,13,184)];
    meter.levelIndicatorStyle=NSLevelIndicatorStyleContinuousCapacity;
    meter.minValue=0; meter.maxValue=1;
    meter.warningValue=0.78; meter.criticalValue=0.94;
    meter.enabled=NO;
    [strip addSubview:meter];

    NSSlider *fader=[NSSlider sliderWithValue:volume minValue:0 maxValue:1 target:self action:@selector(volumeChanged:)];
    fader.tag=(NSInteger)track;
    fader.frame=NSMakeRect(20,80,28,184);
    fader.vertical=YES;
    fader.controlSize=NSControlSizeSmall;
    [strip addSubview:fader];

    NSTextField *db=[self label:[self decibelsForVolume:volume] size:10 color:MixerColor(0.85,0.87,0.90)];
    db.tag=10000+(NSInteger)track;
    db.frame=NSMakeRect(5,55,102,18);
    [strip addSubview:db];
    return strip;
}
- (NSString *)decibelsForVolume:(CGFloat)volume {
    if(volume<=0.0001) return @"−∞ dB";
    return [NSString stringWithFormat:@"%.1f dB",20.0*log10(volume)];
}
- (void)rebuildChannels {
    for(NSView *view in self.channels.arrangedSubviews) [self.channels removeArrangedSubview:view], [view removeFromSuperview];
    for(NSDictionary *descriptor in self.audioTracks) [self.channels addArrangedSubview:[self channelStrip:descriptor]];
    CGFloat width=MAX(112.0,self.audioTracks.count*122.0);
    self.channels.frame=NSMakeRect(0,0,width,390);
}
- (void)setAudioTracks:(NSArray<NSDictionary *> *)audioTracks {
    _audioTracks=[audioTracks copy] ?: @[];
    if(self.channels) [self rebuildChannels];
}
- (void)volumeChanged:(NSSlider *)sender {
    NSTextField *db=(NSTextField *)[sender.superview viewWithTag:10000+sender.tag];
    db.stringValue=[self decibelsForVolume:sender.doubleValue];
    if(self.onTrackVolumeChanged) self.onTrackVolumeChanged(sender.tag,sender.doubleValue);
}
- (void)panChanged:(NSSlider *)sender {
    if(self.onTrackPanChanged) self.onTrackPanChanged(sender.tag,sender.doubleValue);
}
@end
