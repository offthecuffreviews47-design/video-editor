#import <AppKit/AppKit.h>

@interface AudioMixerView : NSView
@property(nonatomic, copy) NSArray<NSDictionary *> *audioTracks;
@property(nonatomic, copy) void (^onTrackVolumeChanged)(NSInteger trackIndex, CGFloat volume);
@property(nonatomic, copy) void (^onTrackPanChanged)(NSInteger trackIndex, CGFloat pan);
- (instancetype)initWithFrame:(NSRect)frame;
- (void)setAudioTracks:(NSArray<NSDictionary *> *)audioTracks;
@end
