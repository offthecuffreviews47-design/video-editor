#import "EditorAppDelegate.h"
#import "AudioMixerView.h"
#import "TimelineEngine.h"
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <math.h>
#import <CommonCrypto/CommonDigest.h>
#import <string.h>
#import <stdarg.h>
#include <string>
#include <vector>

static NSString *NFXDiagnosticLogPath(void) {
    NSString *library=[NSSearchPathForDirectoriesInDomains(NSLibraryDirectory,NSUserDomainMask,YES) firstObject];
    return [[library stringByAppendingPathComponent:@"Logs/NOCTURNE Video"] stringByAppendingPathComponent:@"diagnostics.log"];
}
static void NFXWriteDiagnostic(NSString *message) {
    static NSLock *lock=nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ lock=[[NSLock alloc] init]; });
    [lock lock];
    @try {
        NSString *path=NFXDiagnosticLogPath();
        NSString *directory=path.stringByDeletingLastPathComponent;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSDictionary *attributes=[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        if([attributes[NSFileSize] unsignedLongLongValue]>(1024*1024)) {
            NSString *previous=[path stringByAppendingString:@".previous"];
            [[NSFileManager defaultManager] removeItemAtPath:previous error:nil];
            [[NSFileManager defaultManager] moveItemAtPath:path toPath:previous error:nil];
        }
        if(![[NSFileManager defaultManager] fileExistsAtPath:path])
            [[NSFileManager defaultManager] createFileAtPath:path contents:[NSData data] attributes:nil];
        NSString *timestamp=[[NSISO8601DateFormatter new] stringFromDate:[NSDate date]];
        NSString *line=[NSString stringWithFormat:@"%@ %@\n",timestamp,message ?: @""];
        NSFileHandle *handle=[NSFileHandle fileHandleForWritingAtPath:path];
        [handle seekToEndOfFile];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    } @catch(NSException *exception) {
        NSLog(@"NOCTURNE diagnostics write failed: %@",exception.reason);
    }
    [lock unlock];
}
static void NFXLog(NSString *format, ...) {
    va_list args;
    va_start(args,format);
    NSString *message=[[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NFXWriteDiagnostic(message);
}
static void NFXUncaughtExceptionHandler(NSException *exception) {
    NFXLog(@"UNCAUGHT_OBJC_EXCEPTION name=%@ reason=%@ stack=%@",exception.name,exception.reason,exception.callStackSymbols);
}
static NSArray<AVMutableVideoCompositionInstruction *> *NFXBuildVideoInstructions(
    NSArray<AVMutableCompositionTrack *> *tracks,
    NSArray<NSNumber *> *laneIndices,
    NSArray<NSNumber *> *startSeconds,
    NSArray<NSNumber *> *endSeconds,
    NSArray<NSValue *> *transforms,
    CMTime totalDuration) {
    NSMutableArray<NSNumber *> *boundaries=[NSMutableArray arrayWithObjects:@0,@(CMTimeGetSeconds(totalDuration)),nil];
    for(NSUInteger i=0;i<startSeconds.count;i++) {
        [boundaries addObject:startSeconds[i]];
        [boundaries addObject:endSeconds[i]];
    }
    [boundaries sortUsingComparator:^NSComparisonResult(NSNumber *a,NSNumber *b) {
        return [a compare:b];
    }];
    NSMutableArray<NSNumber *> *unique=[NSMutableArray array];
    for(NSNumber *value in boundaries) {
        if(unique.count==0 || fabs(value.doubleValue-unique.lastObject.doubleValue)>0.0001) [unique addObject:value];
    }
    NSMutableArray<AVMutableVideoCompositionInstruction *> *instructions=[NSMutableArray array];
    for(NSUInteger boundary=0;boundary+1<unique.count;boundary++) {
        double start=unique[boundary].doubleValue;
        double end=unique[boundary+1].doubleValue;
        if(end-start<0.0001) continue;
        NSMutableArray<NSNumber *> *active=[NSMutableArray array];
        for(NSUInteger i=0;i<tracks.count;i++)
            if(startSeconds[i].doubleValue<end && endSeconds[i].doubleValue>start) [active addObject:@(i)];
        [active sortUsingComparator:^NSComparisonResult(NSNumber *a,NSNumber *b) {
            NSInteger laneA=laneIndices[a.unsignedIntegerValue].integerValue;
            NSInteger laneB=laneIndices[b.unsignedIntegerValue].integerValue;
            if(laneA!=laneB) return laneA>laneB ? NSOrderedAscending : NSOrderedDescending;
            return a.unsignedIntegerValue>b.unsignedIntegerValue ? NSOrderedAscending : NSOrderedDescending;
        }];
        NSMutableArray<AVVideoCompositionLayerInstruction *> *layers=[NSMutableArray arrayWithCapacity:active.count];
        for(NSNumber *item in active) {
            NSUInteger i=item.unsignedIntegerValue;
            AVMutableVideoCompositionLayerInstruction *layer=[AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:tracks[i]];
            CGAffineTransform sourceTransform=CGAffineTransformIdentity;
            [transforms[i] getValue:&sourceTransform];
            [layer setTransform:sourceTransform atTime:CMTimeMakeWithSeconds(start,600)];
            [layers addObject:layer];
        }
        AVMutableVideoCompositionInstruction *instruction=[AVMutableVideoCompositionInstruction videoCompositionInstruction];
        instruction.timeRange=CMTimeRangeMake(CMTimeMakeWithSeconds(start,600),CMTimeMakeWithSeconds(end-start,600));
        instruction.layerInstructions=layers;
        [instructions addObject:instruction];
    }
    return instructions;
}

static nocturne::Rational NFXFrameRate(NSString *value) {
    if([value isEqualToString:@"23.976"]) return {24000,1001};
    if([value isEqualToString:@"29.97"]) return {30000,1001};
    if([value isEqualToString:@"59.94"]) return {60000,1001};
    return {(int64_t)llround(value.doubleValue),1};
}

@interface NFXDropView : NSView
@property(nonatomic,copy) void (^dropHandler)(NSArray<NSURL *> *);
@property(nonatomic,copy) void (^dropLocationHandler)(NSArray<NSURL *> *, NSPoint);
@property(nonatomic,copy) void (^timelineScrubHandler)(CGFloat);
@property(nonatomic,copy) void (^timelineZoomHandler)(CGFloat,NSPoint);
@end
@implementation NFXDropView
- (instancetype)initWithFrame:(NSRect)r { if ((self=[super initWithFrame:r])) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]]; return self; }
- (void)mouseDown:(NSEvent *)event { if(self.timelineScrubHandler) { NSPoint p=[self convertPoint:event.locationInWindow fromView:nil]; self.timelineScrubHandler(p.x); } }
- (void)mouseDragged:(NSEvent *)event { if(self.timelineScrubHandler) { NSPoint p=[self convertPoint:event.locationInWindow fromView:nil]; self.timelineScrubHandler(p.x); } }
- (void)magnifyWithEvent:(NSEvent *)event { if(self.timelineZoomHandler) { NSPoint p=[self convertPoint:event.locationInWindow fromView:nil]; self.timelineZoomHandler(event.magnification,p); } else [super magnifyWithEvent:event]; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)s { NSArray *u=[s.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}]; return u.count ? NSDragOperationCopy : NSDragOperationNone; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)s { return [self draggingEntered:s]; }
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)s { return [self draggingEntered:s] != NSDragOperationNone; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)s {
    NSArray *urls=[s.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if(urls.count) {
        NSPoint point=[self convertPoint:s.draggingLocation fromView:nil];
        NFXLog(@"DROP_ACCEPTED target=%@ count=%lu point=%.1f,%.1f",NSStringFromClass(self.class),(unsigned long)urls.count,point.x,point.y);
        dispatch_async(dispatch_get_main_queue(), ^{
            if(self.dropLocationHandler) self.dropLocationHandler(urls,point);
            else if(self.dropHandler) self.dropHandler(urls);
        });
    } else {
        NFXLog(@"DROP_REJECTED target=%@ reason=no_file_urls",NSStringFromClass(self.class));
    }
    return urls.count>0;
}
@end

@interface NFXPlayheadView : NSView
@property(nonatomic) CGFloat playheadX;
@property(nonatomic,copy) void (^onScrub)(CGFloat);
@end
@implementation NFXPlayheadView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGFloat x=self.playheadX;
    [[NSColor colorWithCalibratedRed:1.0 green:0.25 blue:0.42 alpha:1.0] setStroke];
    NSBezierPath *line=[NSBezierPath bezierPath];
    line.lineWidth=1.5;
    [line moveToPoint:NSMakePoint(x,0)];
    [line lineToPoint:NSMakePoint(x,self.bounds.size.height-10)];
    [line stroke];
    [[NSColor colorWithCalibratedRed:1.0 green:0.25 blue:0.42 alpha:1.0] setFill];
    NSBezierPath *head=[NSBezierPath bezierPath];
    [head moveToPoint:NSMakePoint(x-6,self.bounds.size.height)];
    [head lineToPoint:NSMakePoint(x+6,self.bounds.size.height)];
    [head lineToPoint:NSMakePoint(x,self.bounds.size.height-10)];
    [head closePath];
    [head fill];
}
- (NSView *)hitTest:(NSPoint)p {
    return (fabs(p.x-self.playheadX)<=9.0 && p.y>=self.bounds.size.height-18.0) ? self : nil;
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
    if(self.onScrub) self.onScrub(p.x);
}
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
    if(self.onScrub) self.onScrub(p.x);
}
@end

@interface NFXMediaDragView : NSView <NSDraggingSource>
@property(nonatomic,strong) NSURL *mediaURL;
@property(nonatomic,copy) NSString *displayTitle;
@property(nonatomic,copy) void (^onSelect)(void);
@property(nonatomic) NSPoint mouseDownPoint;
@property(nonatomic) BOOL dragStarted;
@end
@implementation NFXMediaDragView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.wantsLayer=YES;
        self.layer.backgroundColor=[NSColor colorWithCalibratedWhite:0.12 alpha:1].CGColor;
        self.layer.cornerRadius=3;
    }
    return self;
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:10],NSForegroundColorAttributeName:[NSColor colorWithCalibratedWhite:0.9 alpha:1]};
    [self.displayTitle ?: @"" drawInRect:NSMakeRect(7,5, self.bounds.size.width-14, self.bounds.size.height-10) withAttributes:attrs];
}
- (void)mouseDown:(NSEvent *)event {
    self.mouseDownPoint=[self convertPoint:event.locationInWindow fromView:nil];
    self.dragStarted=NO;
    if(self.onSelect) self.onSelect();
}
- (void)mouseDragged:(NSEvent *)event {
    if (self.dragStarted || !self.mediaURL) return;
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    if (hypot(p.x-self.mouseDownPoint.x,p.y-self.mouseDownPoint.y)<4) return;
    self.dragStarted=YES;
    NSDraggingItem *item=[[NSDraggingItem alloc] initWithPasteboardWriter:self.mediaURL];
    [item setDraggingFrame:NSMakeRect(0,0,MAX(160,self.bounds.size.width),self.bounds.size.height) contents:self];
    [self beginDraggingSessionWithItems:@[item] event:event source:self];
}
- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if (!self.dragStarted && self.onSelect) self.onSelect();
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session; (void)context; return NSDragOperationCopy;
}
@end

static NSColor *EditorColor(CGFloat r, CGFloat g, CGFloat b) {
    return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1.0];
}
static BOOL NFXIsAudioTrack(NSInteger trackIndex) { return (trackIndex%2)==1; }
static NSInteger NFXAudioTrackIndex(NSInteger ordinal) { return ordinal*2+1; }
static NSInteger NFXVideoTrackIndex(NSInteger ordinal) { return ordinal*2; }
static NSString *NFXTrackName(NSInteger trackIndex) {
    if(trackIndex==0) return @"Primary Video";
    if(NFXIsAudioTrack(trackIndex)) return [NSString stringWithFormat:@"Audio %ld",(long)((trackIndex+1)/2)];
    return [NSString stringWithFormat:@"Video %ld",(long)(trackIndex/2+1)];
}



@interface NFXTimelineRulerView : NSView
@property(nonatomic) CGFloat pixelsPerSecond;
@property(nonatomic,copy) void (^onScrub)(CGFloat);
@end
@implementation NFXTimelineRulerView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor colorWithCalibratedWhite:0.085 alpha:1] setFill]; NSRectFill(self.bounds);
    CGFloat step=MAX(1.0,self.pixelsPerSecond), major=step*5.0;
    NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:8],NSForegroundColorAttributeName:[NSColor colorWithCalibratedWhite:0.62 alpha:1]};
    for(CGFloat x=0;x<self.bounds.size.width;x+=step) {
        BOOL isMajor=fmod(x,major)<0.5;
        [[NSColor colorWithCalibratedWhite:isMajor?0.48:0.25 alpha:1] setStroke];
        NSBezierPath *tick=[NSBezierPath bezierPath]; tick.lineWidth=1; [tick moveToPoint:NSMakePoint(x,0)]; [tick lineToPoint:NSMakePoint(x,isMajor?12:6)]; [tick stroke];
        if(isMajor) { NSString *t=[NSString stringWithFormat:@"%.0f",x/MAX(1.0,self.pixelsPerSecond)]; [t drawAtPoint:NSMakePoint(x+3,2) withAttributes:attrs]; }
    }
}
- (void)mouseDown:(NSEvent *)e { NSPoint p=[self convertPoint:e.locationInWindow fromView:nil]; if(self.onScrub) self.onScrub(p.x); }
- (void)mouseDragged:(NSEvent *)e { NSPoint p=[self convertPoint:e.locationInWindow fromView:nil]; if(self.onScrub) self.onScrub(p.x); }
@end

@interface NFXClipView : NSView
@property(nonatomic,copy) void (^dropHandler)(NSArray<NSURL *> *);
@property(nonatomic,copy) void (^onSelect)(void);
@property(nonatomic,copy) void (^onScrub)(CGFloat);
@property(nonatomic,copy) void (^onZoom)(CGFloat,NSPoint);
@property(nonatomic,copy) void (^onChange)(CGFloat,CGFloat,CGFloat,NSInteger);
@property(nonatomic,copy) void (^onFinish)(void);
@property(nonatomic,copy) NSString *displayTitle;
@property(nonatomic,strong) NSNumber *clipIdentifier;
@property(nonatomic,strong) NSURL *thumbnailURL;
@property(nonatomic) double thumbnailSourceIn;
@property(nonatomic) double thumbnailDuration;
@property(nonatomic,strong) NSMutableArray *thumbnailImages;
@property(nonatomic,strong) AVAssetImageGenerator *thumbnailGenerator;
@property(nonatomic,copy) NSArray<NSNumber *> *audioWaveform;
@property(nonatomic,copy) NSString *waveformRequestID;
@property(nonatomic,copy) NSString *thumbnailRequestID;
@property(nonatomic) CGFloat downX,initialX,initialWidth;
@property(nonatomic) BOOL trim;
@property(nonatomic) BOOL selected;
@property(nonatomic) BOOL audioOnlyDisplay;
@property(nonatomic) BOOL didMove;
@property(nonatomic) NSInteger trimEdge;
- (void)setThumbnailURL:(NSURL *)url sourceIn:(double)sourceIn duration:(double)duration;
- (void)setAudioWaveformURL:(NSURL *)url sourceIn:(double)sourceIn duration:(double)duration;
@end
@implementation NFXClipView
- (instancetype)initWithFrame:(NSRect)frame {
    // The parent storyline lane is the single drag destination. Keeping
    // individual clips registered as destinations can interrupt AppKit's
    // drag routing when media is dropped over an existing clip.
    return [super initWithFrame:frame];
}
- (void)magnifyWithEvent:(NSEvent *)e {
    if(self.onZoom) { NSPoint p=[self convertPoint:e.locationInWindow toView:self.superview]; self.onZoom(e.magnification,p); }
    else [super magnifyWithEvent:e];
}
- (void)setThumbnailURL:(NSURL *)url sourceIn:(double)sourceIn duration:(double)duration {
    [self.thumbnailGenerator cancelAllCGImageGeneration];
    self.thumbnailGenerator=nil;
    self.thumbnailURL=url;
    self.thumbnailSourceIn=MAX(0,sourceIn);
    self.thumbnailDuration=MAX(0.05,duration);
    self.thumbnailRequestID=NSUUID.UUID.UUIDString;
    NSString *requestID=self.thumbnailRequestID;
    self.thumbnailImages=[NSMutableArray array];
    [self setNeedsDisplay:YES];
    if(!url || !isfinite(duration) || duration<=0) return;

    NSUInteger count=(NSUInteger)ceil(self.thumbnailDuration/5.0);
    count=MIN((NSUInteger)12,MAX((NSUInteger)1,count));
    NSFileManager *fm=[NSFileManager defaultManager];
    NSURL *cacheRoot=[[[fm URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] firstObject]
                      URLByAppendingPathComponent:@"NOCTURNEVideo/TimelineThumbnails" isDirectory:YES];
    [fm createDirectoryAtURL:cacheRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *attributes=[fm attributesOfItemAtPath:url.path error:nil];
    NSString *identity=[NSString stringWithFormat:@"%@|%.4f|%.4f|%lu|%@|%@",
                        url.absoluteString,self.thumbnailSourceIn,self.thumbnailDuration,(unsigned long)count,
                        attributes[NSFileSize] ?: @0,attributes[NSFileModificationDate] ?: @0];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(identity.UTF8String,(CC_LONG)strlen(identity.UTF8String),digest);
    NSMutableString *key=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;i++) [key appendFormat:@"%02x",digest[i]];

    NSMutableArray<NSString *> *cachePaths=[NSMutableArray arrayWithCapacity:count];
    NSMutableArray *cachedImages=[NSMutableArray arrayWithCapacity:count];
    BOOL cacheComplete=YES;
    for(NSUInteger i=0;i<count;i++) {
        NSString *path=[[cacheRoot URLByAppendingPathComponent:[NSString stringWithFormat:@"%@-%lu.png",key,(unsigned long)i]] path];
        [cachePaths addObject:path];
        NSImage *image=[[NSImage alloc] initWithContentsOfFile:path];
        if(image) [cachedImages addObject:image];
        else { cacheComplete=NO; [cachedImages addObject:[NSNull null]]; }
    }
    if(cacheComplete) {
        if([self.thumbnailRequestID isEqualToString:requestID]) {
            self.thumbnailImages=cachedImages;
            [self setNeedsDisplay:YES];
        }
        return;
    }

    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    AVAssetImageGenerator *generator=[[AVAssetImageGenerator alloc] initWithAsset:asset];
    self.thumbnailGenerator=generator;
    generator.appliesPreferredTrackTransform=YES;
    generator.maximumSize=CGSizeMake(320,180);
    generator.requestedTimeToleranceBefore=CMTimeMake(1,30);
    generator.requestedTimeToleranceAfter=CMTimeMake(1,30);
    NSMutableArray<NSValue *> *times=[NSMutableArray arrayWithCapacity:count];
    NSMutableDictionary<NSNumber *,NSNumber *> *indices=[NSMutableDictionary dictionaryWithCapacity:count];
    for(NSUInteger i=0;i<count;i++) {
        double fraction=count==1 ? 0.5 : ((double)i+0.5)/(double)count;
        CMTime time=CMTimeMakeWithSeconds(self.thumbnailSourceIn+self.thumbnailDuration*fraction,6000);
        [times addObject:[NSValue valueWithCMTime:time]];
        indices[@(time.value)]=@(i);
    }
    __weak typeof(self) weakSelf=self;
    __block NSUInteger completedRequests=0;
    [generator generateCGImagesAsynchronouslyForTimes:times completionHandler:
     ^(CMTime requestedTime,CGImageRef image,CMTime actualTime,AVAssetImageGeneratorResult result,NSError *error) {
        (void)actualTime;
        if(result!=AVAssetImageGeneratorSucceeded)
            NFXLog(@"THUMBNAIL_FAILED extension=%@ result=%ld error=%@",url.pathExtension.lowercaseString,(long)result,error.localizedDescription ?: @"none");
        NSNumber *indexNumber=indices[@(requestedTime.value)];
        NSUInteger index=indexNumber ? indexNumber.unsignedIntegerValue : NSNotFound;
        NSImage *thumbnail=nil;
        if(result==AVAssetImageGeneratorSucceeded && image && index!=NSNotFound) {
            thumbnail=[[NSImage alloc] initWithCGImage:image
                                                  size:NSMakeSize(CGImageGetWidth(image),CGImageGetHeight(image))];
            NSData *tiff=[thumbnail TIFFRepresentation];
            NSBitmapImageRep *bitmap=tiff ? [NSBitmapImageRep imageRepWithData:tiff] : nil;
            NSData *png=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if(png) [png writeToFile:cachePaths[index] atomically:YES];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NFXClipView *strongSelf=weakSelf;
            if(!strongSelf || ![strongSelf.thumbnailRequestID isEqualToString:requestID]) return;
            if(thumbnail && index!=NSNotFound) {
                while(strongSelf.thumbnailImages.count<count) [strongSelf.thumbnailImages addObject:[NSNull null]];
                strongSelf.thumbnailImages[index]=thumbnail;
                [strongSelf setNeedsDisplay:YES];
            }
            completedRequests++;
            if(completedRequests>=count) strongSelf.thumbnailGenerator=nil;
        });
     }];
}

- (void)setAudioWaveformURL:(NSURL *)url sourceIn:(double)sourceIn duration:(double)duration {
    NSString *requestID=NSUUID.UUID.UUIDString;
    self.waveformRequestID=requestID;
    self.audioWaveform=@[];
    if(!url.isFileURL || !isfinite(sourceIn) || !isfinite(duration) || duration<=0) return;
    NSDictionary *attributes=[[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
    NSString *cacheKey=[NSString stringWithFormat:@"%@|%.4f|%.4f|%@|%@",
                       url.absoluteString,sourceIn,duration,
                       attributes[NSFileSize] ?: @0,attributes[NSFileModificationDate] ?: @0];
    static NSCache<NSString *,NSArray<NSNumber *> *> *cache=nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken,^{ cache=[NSCache new]; cache.countLimit=256; });
    NSArray<NSNumber *> *cached=[cache objectForKey:cacheKey];
    if(cached) { self.audioWaveform=cached; [self setNeedsDisplay:YES]; return; }
    __weak typeof(self) weakSelf=self;
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    [asset loadValuesAsynchronouslyForKeys:@[@"tracks"] completionHandler:^{
        NSError *loadError=nil;
        if([asset statusOfValueForKey:@"tracks" error:&loadError]!=AVKeyValueStatusLoaded) return;
        AVAssetTrack *audioTrack=[[asset tracksWithMediaType:AVMediaTypeAudio] firstObject];
        if(!audioTrack) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            NSError *readerError=nil;
            AVAssetReader *reader=[[AVAssetReader alloc] initWithAsset:asset error:&readerError];
            if(!reader) return;
            reader.timeRange=CMTimeRangeMake(CMTimeMakeWithSeconds(sourceIn,600),CMTimeMakeWithSeconds(duration,600));
            NSDictionary *settings=@{
                AVFormatIDKey:@(kAudioFormatLinearPCM),
                AVSampleRateKey:@8000,
                AVNumberOfChannelsKey:@1,
                AVLinearPCMBitDepthKey:@16,
                AVLinearPCMIsBigEndianKey:@NO,
                AVLinearPCMIsFloatKey:@NO,
                AVLinearPCMIsNonInterleaved:@NO
            };
            AVAssetReaderTrackOutput *output=nil;
            @try {
                output=[[AVAssetReaderTrackOutput alloc] initWithTrack:audioTrack outputSettings:settings];
            } @catch(NSException *exception) {
                NFXLog(@"WAVEFORM_OUTPUT_FAILED reason=%@",exception.reason ?: @"unknown");
                [reader cancelReading];
                return;
            }
            output.alwaysCopiesSampleData=NO;
            if(![reader canAddOutput:output]) return;
            [reader addOutput:output];
            if(![reader startReading]) return;
            const NSUInteger binCount=512;
            NSMutableData *peaks=[NSMutableData dataWithLength:binCount*sizeof(float)];
            float *peakValues=(float *)peaks.mutableBytes;
            NSUInteger sampleIndex=0;
            NSUInteger expectedSamples=MAX((NSUInteger)1,(NSUInteger)ceil(duration*8000.0));
            while(reader.status==AVAssetReaderStatusReading) {
                CMSampleBufferRef sample=[output copyNextSampleBuffer];
                if(!sample) break;
                CMBlockBufferRef block=CMSampleBufferGetDataBuffer(sample);
                if(block) {
                    size_t byteCount=CMBlockBufferGetDataLength(block);
                    NSMutableData *pcm=[NSMutableData dataWithLength:byteCount];
                    if(CMBlockBufferCopyDataBytes(block,0,byteCount,pcm.mutableBytes)==kCMBlockBufferNoErr) {
                        const int16_t *values=(const int16_t *)pcm.bytes;
                        NSUInteger valueCount=byteCount/sizeof(int16_t);
                        for(NSUInteger n=0;n<valueCount;n++,sampleIndex++) {
                            NSUInteger bin=MIN(binCount-1,(sampleIndex*binCount)/expectedSamples);
                            float amplitude=fabsf((float)values[n]/32768.0f);
                            if(amplitude>peakValues[bin]) peakValues[bin]=amplitude;
                        }
                    }
                }
                CFRelease(sample);
            }
            if(reader.status==AVAssetReaderStatusFailed) return;
            NSMutableArray<NSNumber *> *waveform=[NSMutableArray arrayWithCapacity:binCount];
            for(NSUInteger n=0;n<binCount;n++) [waveform addObject:@(peakValues[n])];
            NSArray<NSNumber *> *result=[waveform copy];
            [cache setObject:result forKey:cacheKey];
            dispatch_async(dispatch_get_main_queue(), ^{
                NFXClipView *strongSelf=weakSelf;
                if(!strongSelf || ![strongSelf.waveformRequestID isEqualToString:requestID]) return;
                strongSelf.audioWaveform=result;
                [strongSelf setNeedsDisplay:YES];
            });
        });
    }];
}

- (void)drawRect:(NSRect)r {
    (void)r;    NSRect bounds=self.bounds;
    [[NSColor colorWithCalibratedWhite:0.075 alpha:1] setFill];
    NSRectFill(bounds);
    NSArray *images=self.thumbnailImages ?: @[];
    if(images.count) {
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRect:bounds] addClip];
        CGFloat tileWidth=bounds.size.width/(CGFloat)images.count;
        for(NSUInteger i=0;i<images.count;i++) {
            id item=images[i];
            if(item==[NSNull null] || ![item isKindOfClass:[NSImage class]]) continue;
            NSImage *image=item;
            NSSize imageSize=image.size;
            CGFloat targetAspect=tileWidth/MAX(1.0,bounds.size.height);
            CGFloat sourceAspect=imageSize.width/MAX(1.0,imageSize.height);
            NSRect source=NSMakeRect(0,0,imageSize.width,imageSize.height);
            if(sourceAspect>targetAspect) {
                CGFloat cropWidth=imageSize.height*targetAspect;
                source.origin.x=(imageSize.width-cropWidth)*0.5;
                source.size.width=cropWidth;
            } else {
                CGFloat cropHeight=imageSize.width/targetAspect;
                source.origin.y=(imageSize.height-cropHeight)*0.5;
                source.size.height=cropHeight;
            }
            [image drawInRect:NSMakeRect(i*tileWidth,0,tileWidth,bounds.size.height)
                     fromRect:source operation:NSCompositingOperationSourceOver fraction:1.0
               respectFlipped:YES hints:nil];
        }
        [NSGraphicsContext restoreGraphicsState];
    } else {
        if(self.audioOnlyDisplay) [[NSColor colorWithCalibratedRed:.08 green:.18 blue:.17 alpha:1] setFill];
        else [[NSColor colorWithCalibratedRed:.22 green:.17 blue:.34 alpha:1] setFill];
        NSRectFill(bounds);
    }
    if(self.audioWaveform.count>1) {
        [[NSColor colorWithCalibratedRed:0.28 green:0.88 blue:0.72 alpha:0.92] setStroke];
        NSBezierPath *wave=[NSBezierPath bezierPath];
        wave.lineWidth=1.0;
        CGFloat center=bounds.size.height*0.52;
        CGFloat amplitude=bounds.size.height*0.38;
        for(NSUInteger i=0;i<self.audioWaveform.count;i++) {
            CGFloat x=((CGFloat)i+0.5)*bounds.size.width/(CGFloat)self.audioWaveform.count;
            CGFloat peak=MIN(1.0,MAX(0.0,self.audioWaveform[i].doubleValue));
            [wave moveToPoint:NSMakePoint(x,center-peak*amplitude)];
            [wave lineToPoint:NSMakePoint(x,center+peak*amplitude)];
        }
        [wave stroke];
    }
    [[NSColor colorWithCalibratedWhite:0 alpha:0.68] setFill];
    NSRectFill(NSMakeRect(0,0,bounds.size.width,15));
    NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:9 weight:NSFontWeightSemibold],
                          NSForegroundColorAttributeName:[NSColor whiteColor]};
    NSString *title=self.displayTitle ?: @"Video";
    [title drawInRect:NSMakeRect(6,2,MAX(0,bounds.size.width-12),12) withAttributes:attrs];
    [[NSColor colorWithCalibratedWhite:1 alpha:0.78] setFill];
    NSRectFill(NSMakeRect(0,0,4,bounds.size.height));
    NSRectFill(NSMakeRect(MAX(0,bounds.size.width-4),0,4,bounds.size.height));
    if(self.selected) {
        [[NSColor colorWithCalibratedRed:1.0 green:0.78 blue:0.18 alpha:1.0] setStroke];
        NSBezierPath *selection=[NSBezierPath bezierPathWithRect:NSInsetRect(bounds,0.75,0.75)]; selection.lineWidth=2.0; [selection stroke];
    }
}
- (NSView *)hitTest:(NSPoint)p {
    // NSView hitTest: receives a point in the superview's coordinate system.
    // Convert to this clip's coordinates before checking its bounds; without
    // this, later clips can claim clicks meant for earlier clips.
    NSPoint localPoint=[self convertPoint:p fromView:self.superview];
    return NSPointInRect(localPoint,self.bounds) ? self : nil;
}
- (void)mouseDown:(NSEvent *)e {
    if(self.onSelect)self.onSelect();
    self.didMove=NO;
    self.downX=e.locationInWindow.x;
    self.initialX=self.frame.origin.x;
    self.initialWidth=self.frame.size.width;
    CGFloat local=[self convertPoint:e.locationInWindow fromView:nil].x;
    self.trimEdge = local < 10 ? -1 : ((self.initialWidth-local) < 10 ? 1 : 0);
    if(self.trimEdge==-1 && (e.modifierFlags & NSEventModifierFlagOption)) self.trimEdge=-2;
    else if(self.trimEdge==0 && (e.modifierFlags & NSEventModifierFlagShift)) self.trimEdge=-3;
    else if(self.trimEdge==0 && (e.modifierFlags & NSEventModifierFlagOption)) self.trimEdge=-4;
    self.trim = self.trimEdge != 0;
}
- (void)mouseDragged:(NSEvent *)e {
    self.didMove=YES;
    CGFloat dx=e.locationInWindow.x-self.downX;
    CGFloat x=self.initialX, w=self.initialWidth;
    if(self.trimEdge==-3) { x=self.initialX; w=self.initialWidth; }
    else if(self.trimEdge==-4) { x=MAX(0,self.initialX+dx); w=self.initialWidth; }
    else if(self.trimEdge < 0) { x=MAX(0,self.initialX+dx); w=MAX(12,self.initialWidth-dx); }
    else if(self.trimEdge > 0) { w=MAX(12,self.initialWidth+dx); }
    else { x=MAX(0,self.initialX+dx); }
    if(self.onChange)self.onChange(x,w,dx,self.trimEdge);
}
- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if(self.onFinish) self.onFinish();
}
@end

@interface EditorAppDelegate () {
    nocturne::TimelineEngine _timelineEngine;
}
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSView *rootView;
@property(nonatomic, strong) NSView *workspace;
@property(nonatomic, strong) NSView *browser;
@property(nonatomic, strong) NSView *timeline;
@property(nonatomic, strong) NSView *timelineTracks;
@property(nonatomic, strong) NSScrollView *timelineScrollView;
@property(nonatomic, strong) AVPlayerView *playerView;
@property(nonatomic, strong) AVPlayer *player;
@property(nonatomic, strong) id sequenceTimeObserver;
@property(nonatomic, weak) AVPlayer *sequenceObserverPlayer;
@property(nonatomic, strong) AVPlayerItem *observedPreviewItem;
@property(nonatomic, strong) NSURL *previewURL;
@property(nonatomic, strong) NSURL *currentProjectURL;
@property(nonatomic, strong) NFXPlayheadView *playheadView;
@property(nonatomic, strong) AudioMixerView *mixerView;
@property(nonatomic, strong) NSButton *mixerButton;
@property(nonatomic, strong) NSPopUpButton *frameRatePopup;
@property(nonatomic, strong) NSTextField *projectStatus;
@property(nonatomic, strong) NSMutableArray<NSURL *> *mediaItems;
@property(nonatomic, strong) NSMutableArray<NSURL *> *timelineItems;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipWidths;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipOffsets;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipSourceIns;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipSourceDurations;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipIdentifiers;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipTrackIndices;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *clipLinkedIdentifiers;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *,NSNumber *> *audioTrackVolumes;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *,NSNumber *> *audioTrackPans;
@property(nonatomic, strong) NSPopUpButton *trackPopup;
@property(nonatomic) NSInteger videoTrackCount;
@property(nonatomic) NSInteger audioTrackCount;
@property(nonatomic) CGFloat timelinePixelsPerSecond;
@property(nonatomic) CGFloat playheadX;
@property(nonatomic, strong) NSView *mediaList;
@property(nonatomic, strong) NSURL *selectedMediaURL;
@property(nonatomic, strong) NSMutableDictionary *selectedClip;
@property(nonatomic, strong) NSNumber *selectedTimelineClipID;
@property(nonatomic, strong) NSView *clipList;
@property(nonatomic) BOOL mixerVisible;
@property(nonatomic) NSInteger projectFrameRate;
- (void)removeSequenceTimeObserver;
- (void)beginSequenceTimeObservation;
- (void)beginPreviewTimeObservationForURL:(NSURL *)url;
- (void)updateTimelinePlayheadAtX:(CGFloat)x;
- (void)addVideoTrack:(id)sender;
- (void)addAudioTrack:(id)sender;
- (void)rebuildTrackPopup;
- (void)routeSelectedClipToTrack:(id)sender;
- (NSDictionary *)serializedAudioTrackVolumes;
- (NSDictionary *)serializedAudioTrackPans;
- (NSMutableDictionary<NSNumber *,NSNumber *> *)audioTrackSettingsFromJSON:(id)value defaultValue:(double)defaultValue;
- (NSArray<NSDictionary *> *)audioMixerTrackDescriptors;
@end

@implementation EditorAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    NSSetUncaughtExceptionHandler(&NFXUncaughtExceptionHandler);
    NFXLog(@"APP_LAUNCH version=%@ os=%@",NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown",NSProcessInfo.processInfo.operatingSystemVersionString);
    self.mediaItems = [NSMutableArray array];
    self.timelineItems = [NSMutableArray array];
    self.clipWidths = [NSMutableArray array]; self.clipOffsets = [NSMutableArray array];
    self.clipSourceIns = [NSMutableArray array]; self.clipSourceDurations = [NSMutableArray array];
    self.clipIdentifiers = [NSMutableArray array];
    self.clipTrackIndices = [NSMutableArray array];
    self.clipLinkedIdentifiers = [NSMutableArray array];
    self.videoTrackCount=1;
    self.audioTrackCount=1;
    self.audioTrackVolumes=[@{@1:@0.82} mutableCopy];
    self.audioTrackPans=[@{@1:@0.0} mutableCopy];
    self.timelinePixelsPerSecond = 48.0;
    self.playheadX = 0;
    self.projectFrameRate = 30;
    NSRect frame = NSMakeRect(0, 0, 1440, 900);
    self.window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"NOCTURNE Video";
    self.window.minSize = NSMakeSize(1050, 680);
    self.window.backgroundColor = EditorColor(0.055, 0.058, 0.068);
    self.rootView = [[NFXDropView alloc] initWithFrame:frame];
    __weak typeof(self) weakSelf = self;
    ((NFXDropView *)self.rootView).dropHandler = ^(NSArray<NSURL *> *urls) {
        [weakSelf addMediaURLs:urls];
        for (NSURL *url in urls) [weakSelf appendURLToTimeline:url];
    };
    self.rootView.wantsLayer = YES;
    self.rootView.layer.backgroundColor = EditorColor(0.055, 0.058, 0.068).CGColor;
    self.rootView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.window.contentView = self.rootView;
    [self buildMenu];
    [self buildInterface];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (NSTextField *)text:(NSString *)value size:(CGFloat)size color:(NSColor *)color {
    NSTextField *field = [NSTextField labelWithString:value];
    field.font = [NSFont systemFontOfSize:size];
    field.textColor = color;
    return field;
}

- (NSView *)panel:(NSRect)frame color:(NSColor *)color {
    NSView *view = [[NSView alloc] initWithFrame:frame];
    view.wantsLayer = YES;
    view.layer.backgroundColor = color.CGColor;
    return view;
}

- (void)buildInterface {
    __weak typeof(self) weakSelf = self;
    CGFloat width = self.rootView.bounds.size.width;
    CGFloat height = self.rootView.bounds.size.height;
    NSView *header = [self panel:NSMakeRect(0, height - 54, width, 54) color:EditorColor(0.09, 0.095, 0.11)];
    header.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [self.rootView addSubview:header];

    NSTextField *brand = [self text:@"NOCTURNE  /  VIDEO" size:14 color:EditorColor(0.90, 0.88, 0.96)];
    brand.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    brand.frame = NSMakeRect(18, 17, 220, 22);
    [header addSubview:brand];

    NSButton *importButton = [NSButton buttonWithTitle:@"IMPORT MEDIA" target:self action:@selector(importMedia:)];
    importButton.frame = NSMakeRect(250, 12, 118, 30);
    [header addSubview:importButton];

    NSTextField *fpsLabel = [self text:@"PROJECT FPS" size:10 color:EditorColor(0.66, 0.68, 0.74)];
    fpsLabel.frame = NSMakeRect(390, 17, 82, 18);
    [header addSubview:fpsLabel];
    self.frameRatePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(474, 12, 100, 28) pullsDown:NO];
    [self.frameRatePopup addItemsWithTitles:@[@"23.976", @"24", @"25", @"29.97", @"30", @"50", @"59.94", @"60"]];
    [self.frameRatePopup selectItemWithTitle:@"30"];
    self.frameRatePopup.target = self;
    self.frameRatePopup.action = @selector(changeFrameRate:);
    [header addSubview:self.frameRatePopup];

    NSButton *editButton = [NSButton buttonWithTitle:@"EDIT" target:self action:@selector(showEditor:)];
    editButton.frame = NSMakeRect(width - 230, 13, 82, 28);
    editButton.autoresizingMask = NSViewMinXMargin;
    [header addSubview:editButton];
    self.mixerButton = [NSButton buttonWithTitle:@"AUDIO MIXER" target:self action:@selector(toggleMixer:)];
    self.mixerButton.frame = NSMakeRect(width - 140, 13, 120, 28);
    self.mixerButton.autoresizingMask = NSViewMinXMargin;
    [header addSubview:self.mixerButton];

    CGFloat timelineHeight = 390;
    CGFloat bodyHeight = height - 54 - timelineHeight;
    self.browser = [[NFXDropView alloc] initWithFrame:NSMakeRect(0, timelineHeight, 240, bodyHeight)];
    self.browser.wantsLayer = YES; self.browser.layer.backgroundColor = EditorColor(0.085, 0.09, 0.105).CGColor;
    ((NFXDropView *)self.browser).dropHandler = ^(NSArray<NSURL *> *urls) { [weakSelf addMediaURLs:urls]; };
    self.browser.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
    [self.rootView addSubview:self.browser];
    NSTextField *browserTitle = [self text:@"MEDIA LIBRARY" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    browserTitle.frame = NSMakeRect(16, bodyHeight - 32, 200, 18);
    browserTitle.autoresizingMask = NSViewMinYMargin;
    [self.browser addSubview:browserTitle];
    NSButton *addButton = [NSButton buttonWithTitle:@"+ Import files" target:self action:@selector(importMedia:)];
    addButton.frame = NSMakeRect(14, bodyHeight - 68, 205, 26);
    addButton.autoresizingMask = NSViewMinYMargin;
    [self.browser addSubview:addButton];
    NSScrollView *mediaScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(8, 8, 224, bodyHeight - 84)];
    mediaScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    mediaScroll.hasVerticalScroller = YES;
    self.mediaList = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 208, 10)];
    mediaScroll.documentView = self.mediaList;
    [self.browser addSubview:mediaScroll];

    NSView *inspector = [self panel:NSMakeRect(width - 250, timelineHeight, 250, bodyHeight) color:EditorColor(0.085, 0.09, 0.105)];
    inspector.autoresizingMask = NSViewHeightSizable | NSViewMinXMargin;
    [self.rootView addSubview:inspector];
    NSTextField *inspectorTitle = [self text:@"INSPECTOR" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    inspectorTitle.frame = NSMakeRect(16, bodyHeight - 34, 180, 18);
    inspectorTitle.autoresizingMask = NSViewMinYMargin;
    [inspector addSubview:inspectorTitle];
    NSTextField *inspectorNote = [self text:@"Select media to preview.\nImported clips appear in the timeline." size:11 color:EditorColor(0.52, 0.55, 0.62)];
    inspectorNote.frame = NSMakeRect(16, bodyHeight - 82, 215, 42);
    inspectorNote.autoresizingMask = NSViewMinYMargin;
    inspectorNote.lineBreakMode = NSLineBreakByWordWrapping;
    [inspector addSubview:inspectorNote];
    self.projectStatus = [self text:@"No media imported" size:10 color:EditorColor(0.48, 0.70, 0.78)];
    self.projectStatus.frame = NSMakeRect(16, bodyHeight - 112, 215, 18);
    self.projectStatus.autoresizingMask = NSViewMinYMargin;
    [inspector addSubview:self.projectStatus];

    self.workspace = [self panel:NSMakeRect(240, timelineHeight, width - 490, bodyHeight) color:EditorColor(0.035, 0.038, 0.047)];
    self.workspace.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.rootView addSubview:self.workspace];
    self.playerView = [[AVPlayerView alloc] initWithFrame:self.workspace.bounds];
    self.playerView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.playerView.controlsStyle = AVPlayerViewControlsStyleFloating;
    self.playerView.videoGravity = AVLayerVideoGravityResizeAspect;
    self.playerView.player = nil;
    [self.workspace addSubview:self.playerView];

    self.timeline = [self panel:NSMakeRect(0, 0, width, timelineHeight) color:EditorColor(0.075, 0.08, 0.095)];
    self.timeline.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [self.rootView addSubview:self.timeline];
    NSTextField *timelineTitle = [self text:@"TIMELINE" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    timelineTitle.frame = NSMakeRect(18, 362, 180, 18);
    [self.timeline addSubview:timelineTitle];
    NSButton *appendButton = [NSButton buttonWithTitle:@"＋ ADD TO TIMELINE" target:self action:@selector(addSelectedToTimeline:)];
    appendButton.frame = NSMakeRect(190, 356, 170, 28);
    [self.timeline addSubview:appendButton];
    NSButton *splitButton = [NSButton buttonWithTitle:@"SPLIT" target:self action:@selector(splitSelectedClip:)];
    splitButton.frame = NSMakeRect(366, 356, 60, 28);
    [self.timeline addSubview:splitButton];
    NSButton *deleteButton = [NSButton buttonWithTitle:@"DELETE" target:self action:@selector(deleteSelectedClip:)];
    deleteButton.frame = NSMakeRect(432, 356, 70, 28);
    [self.timeline addSubview:deleteButton];
    NSButton *playSequenceButton = [NSButton buttonWithTitle:@"PLAY TIMELINE" target:self action:@selector(playSequence:)];
    playSequenceButton.frame = NSMakeRect(512, 356, 130, 28);
    [self.timeline addSubview:playSequenceButton];
    NSButton *zoomOutButton=[NSButton buttonWithTitle:@"−" target:self action:@selector(zoomOutTimeline:)];
    zoomOutButton.frame=NSMakeRect(654,356,30,28); [self.timeline addSubview:zoomOutButton];
    NSButton *zoomInButton=[NSButton buttonWithTitle:@"+" target:self action:@selector(zoomInTimeline:)];
    zoomInButton.frame=NSMakeRect(688,356,30,28); [self.timeline addSubview:zoomInButton];
    NSTextField *zoomReadout=[self text:@"100%" size:10 color:EditorColor(0.65,0.68,0.76)];
    zoomReadout.frame=NSMakeRect(724,362,54,16); zoomReadout.tag=902; [self.timeline addSubview:zoomReadout];
    NSTextField *fpsReadout = [self text:@"Sequence: 30 fps  •  Mixed source frame rates supported" size:10 color:EditorColor(0.53, 0.58, 0.66)];
    fpsReadout.frame = NSMakeRect(18, 334, 520, 16);
    fpsReadout.tag = 901;
    [self.timeline addSubview:fpsReadout];
    NSButton *addVideoTrackButton=[NSButton buttonWithTitle:@"+ VIDEO TRACK" target:self action:@selector(addVideoTrack:)];
    addVideoTrackButton.frame=NSMakeRect(550,330,112,24);
    [self.timeline addSubview:addVideoTrackButton];
    NSButton *addAudioTrackButton=[NSButton buttonWithTitle:@"+ AUDIO TRACK" target:self action:@selector(addAudioTrack:)];
    addAudioTrackButton.frame=NSMakeRect(668,330,112,24);
    [self.timeline addSubview:addAudioTrackButton];
    self.trackPopup=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(790,330,180,24) pullsDown:NO];
    self.trackPopup.target=self;
    self.trackPopup.action=@selector(routeSelectedClipToTrack:);
    [self.timeline addSubview:self.trackPopup];
    [self rebuildTrackPopup];
    self.timelineScrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 8, width - 24, 312)];
    self.timelineScrollView.autoresizingMask = NSViewWidthSizable;
    self.timelineScrollView.hasHorizontalScroller = YES;
    self.timelineScrollView.hasVerticalScroller = YES;
    self.clipList = [[NFXDropView alloc] initWithFrame:NSMakeRect(0, 0, width - 42, 170)];
    ((NFXDropView *)self.clipList).dropLocationHandler = ^(NSArray<NSURL *> *urls, NSPoint point) { [weakSelf insertDroppedURLs:urls atPoint:point]; };
    self.timelineScrollView.documentView = self.clipList;
    [self.timeline addSubview:self.timelineScrollView];
    [self rebuildTimeline];
    [self showEditor:nil];
}


- (void)buildMenu {
    NSMenu *main=[[NSMenu alloc] initWithTitle:@"Main"];
    NSMenuItem *app=[[NSMenuItem alloc] initWithTitle:@"NOCTURNE Video" action:nil keyEquivalent:@""];
    NSMenu *am=[[NSMenu alloc] initWithTitle:@"NOCTURNE Video"];
    [am addItemWithTitle:@"Quit NOCTURNE Video" action:@selector(terminate:) keyEquivalent:@"q"];
    app.submenu=am; [main addItem:app];
    NSMenuItem *file=[[NSMenuItem alloc] initWithTitle:@"File" action:nil keyEquivalent:@""]; NSMenu *fm=[[NSMenu alloc] initWithTitle:@"File"];
    NSMenuItem *openProject=[[NSMenuItem alloc] initWithTitle:@"Open Project…" action:@selector(openProject:) keyEquivalent:@"o"]; openProject.keyEquivalentModifierMask=NSEventModifierFlagCommand; openProject.target=self; [fm addItem:openProject];
    NSMenuItem *saveProject=[[NSMenuItem alloc] initWithTitle:@"Save Project" action:@selector(saveProject:) keyEquivalent:@"s"]; saveProject.keyEquivalentModifierMask=NSEventModifierFlagCommand; saveProject.target=self; [fm addItem:saveProject];
    [fm addItem:[NSMenuItem separatorItem]];
    NSMenuItem *exportItem=[[NSMenuItem alloc] initWithTitle:@"Export…" action:@selector(exportTimeline:) keyEquivalent:@"e"]; exportItem.keyEquivalentModifierMask=NSEventModifierFlagCommand; exportItem.target=self; [fm addItem:exportItem];
    NSMenuItem *imp=[[NSMenuItem alloc] initWithTitle:@"Import Media…" action:@selector(importMedia:) keyEquivalent:@"i"]; imp.keyEquivalentModifierMask=NSEventModifierFlagCommand; imp.target=self; [fm addItem:imp];
    NSMenuItem *relink=[[NSMenuItem alloc] initWithTitle:@"Relink Selected Media…" action:@selector(relinkSelectedMedia:) keyEquivalent:@""]; relink.target=self; [fm addItem:relink];
    NSMenuItem *diagnostics=[[NSMenuItem alloc] initWithTitle:@"Open Diagnostic Log" action:@selector(openDiagnosticLog:) keyEquivalent:@""]; diagnostics.target=self; [fm addItem:diagnostics];
    [fm addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"]; file.submenu=fm; [main addItem:file];
    NSMenuItem *edit=[[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""]; NSMenu *em=[[NSMenu alloc] initWithTitle:@"Edit"];
    NSMenuItem *sp=[[NSMenuItem alloc] initWithTitle:@"Split Selected Clip" action:@selector(splitSelectedClip:) keyEquivalent:@"b"]; sp.keyEquivalentModifierMask=NSEventModifierFlagCommand; sp.target=self; [em addItem:sp];
    NSMenuItem *del=[[NSMenuItem alloc] initWithTitle:@"Delete Selected Clip" action:@selector(deleteSelectedClip:) keyEquivalent:@""]; del.target=self; [em addItem:del];
    NSMenuItem *route=[[NSMenuItem alloc] initWithTitle:@"Detach/Reattach Audio for Selected Video Clip" action:@selector(detachOrReattachAudio:) keyEquivalent:@""]; route.target=self; [em addItem:route];
    NSMenuItem *undo=[[NSMenuItem alloc] initWithTitle:@"Undo Timeline Edit" action:@selector(undoTimelineEdit:) keyEquivalent:@"z"]; undo.keyEquivalentModifierMask=NSEventModifierFlagCommand; undo.target=self; [em addItem:undo];
    NSMenuItem *redo=[[NSMenuItem alloc] initWithTitle:@"Redo Timeline Edit" action:@selector(redoTimelineEdit:) keyEquivalent:@"Z"]; redo.keyEquivalentModifierMask=(NSEventModifierFlagCommand|NSEventModifierFlagShift); redo.target=self; [em addItem:redo];
    NSMenuItem *play=[[NSMenuItem alloc] initWithTitle:@"Play Timeline" action:@selector(playSequence:) keyEquivalent:@" "]; play.keyEquivalentModifierMask=NSEventModifierFlagCommand; play.target=self; [em addItem:play]; edit.submenu=em; [main addItem:edit]; NSApp.mainMenu=main;
}
- (NSURL *)projectURLFromPanel:(BOOL)saving {
    NSSavePanel *save=saving ? [NSSavePanel savePanel] : nil;
    NSOpenPanel *open=saving ? nil : [NSOpenPanel openPanel];
    if(saving) {
        save.title=@"Save NOCTURNE Project";
        save.nameFieldStringValue=@"Untitled.nocturne";
        save.allowedFileTypes=@[@"nocturne"];
        save.canCreateDirectories=YES;
        return [save runModal]==NSModalResponseOK ? save.URL : nil;
    }
    open.title=@"Open NOCTURNE Project";
    open.allowedFileTypes=@[@"nocturne"];
    open.allowsMultipleSelection=NO;
    open.canChooseDirectories=NO;
    open.canChooseFiles=YES;
    return [open runModal]==NSModalResponseOK ? open.URL : nil;
}
- (NSDictionary *)serializedAudioTrackVolumes {
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    for(NSInteger i=0;i<self.audioTrackCount;i++) {
        NSInteger track=NFXAudioTrackIndex(i);
        values[[NSString stringWithFormat:@"%ld",(long)track]]=self.audioTrackVolumes[@(track)] ?: @0.82;
    }
    return values;
}
- (NSDictionary *)serializedAudioTrackPans {
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    for(NSInteger i=0;i<self.audioTrackCount;i++) {
        NSInteger track=NFXAudioTrackIndex(i);
        values[[NSString stringWithFormat:@"%ld",(long)track]]=self.audioTrackPans[@(track)] ?: @0.0;
    }
    return values;
}
- (NSMutableDictionary<NSNumber *,NSNumber *> *)audioTrackSettingsFromJSON:(id)value defaultValue:(double)defaultValue {
    NSMutableDictionary *settings=[NSMutableDictionary dictionary];
    for(NSInteger i=0;i<self.audioTrackCount;i++) {
        NSInteger track=NFXAudioTrackIndex(i);
        NSNumber *number=[value isKindOfClass:[NSDictionary class]] && [value[[NSString stringWithFormat:@"%ld",(long)track]] isKindOfClass:[NSNumber class]]
            ? value[[NSString stringWithFormat:@"%ld",(long)track]] : @(defaultValue);
        double limit=defaultValue==0.0 ? 1.0 : 1.0;
        (void)limit;
        settings[@(track)]=@(defaultValue==0.0 ? MIN(1.0,MAX(-1.0,number.doubleValue)) : MIN(1.0,MAX(0.0,number.doubleValue)));
    }
    return settings;
}
- (NSArray<NSDictionary *> *)audioMixerTrackDescriptors {
    NSMutableArray *tracks=[NSMutableArray arrayWithCapacity:self.audioTrackCount];
    for(NSInteger i=0;i<self.audioTrackCount;i++) {
        NSInteger track=NFXAudioTrackIndex(i);
        [tracks addObject:@{@"trackIndex":@(track),@"name":NFXTrackName(track),
                            @"volume":self.audioTrackVolumes[@(track)] ?: @0.82,
                            @"pan":self.audioTrackPans[@(track)] ?: @0.0}];
    }
    return tracks;
}
- (void)addVideoTrack:(id)sender {
    (void)sender;
    if(self.videoTrackCount>=8) { self.projectStatus.stringValue=@"The timeline supports up to eight video tracks."; return; }
    self.videoTrackCount++;
    [self rebuildTrackPopup];
    [self rebuildTimeline];
    if(self.mixerView) [self.mixerView setAudioTracks:[self audioMixerTrackDescriptors]];
}
- (void)addAudioTrack:(id)sender {
    (void)sender;
    if(self.audioTrackCount>=8) { self.projectStatus.stringValue=@"The timeline supports up to eight audio tracks."; return; }
    NSInteger newTrack=NFXAudioTrackIndex(self.audioTrackCount);
    self.audioTrackCount++;
    self.audioTrackVolumes[@(newTrack)]=@0.82;
    self.audioTrackPans[@(newTrack)]=@0.0;
    [self rebuildTrackPopup];
    [self rebuildTimeline];
    if(self.mixerView) [self.mixerView setAudioTracks:[self audioMixerTrackDescriptors]];
}
- (void)rebuildTrackPopup {
    if(!self.trackPopup) return;
    NSInteger selectedIndex=self.selectedTimelineClipID ? [self.clipIdentifiers indexOfObject:self.selectedTimelineClipID] : NSNotFound;
    NSInteger currentTrack=selectedIndex==NSNotFound ? -1 : self.clipTrackIndices[selectedIndex].integerValue;
    [self.trackPopup removeAllItems];
    if(currentTrack<0) {
        [self.trackPopup addItemWithTitle:@"TRACK"];
        self.trackPopup.lastItem.enabled=NO;
        return;
    }
    NSInteger count=NFXIsAudioTrack(currentTrack) ? self.audioTrackCount : self.videoTrackCount;
    for(NSInteger ordinal=0;ordinal<count;ordinal++) {
        NSInteger track=NFXIsAudioTrack(currentTrack) ? NFXAudioTrackIndex(ordinal) : NFXVideoTrackIndex(ordinal);
        [self.trackPopup addItemWithTitle:NFXTrackName(track)];
        self.trackPopup.lastItem.tag=(NSInteger)track;
    }
    for(NSMenuItem *item in self.trackPopup.itemArray) if(item.tag==currentTrack) { [self.trackPopup selectItem:item]; break; }
}
- (void)routeSelectedClipToTrack:(id)sender {
    NSNumber *identifier=self.selectedTimelineClipID;
    NSUInteger index=identifier ? [self.clipIdentifiers indexOfObject:identifier] : NSNotFound;
    NSInteger targetTrack=[sender isKindOfClass:[NSMenuItem class]] ? ((NSMenuItem *)sender).tag : self.trackPopup.selectedTag;
    if(index==NSNotFound || targetTrack<0 || targetTrack>15 ||
       NFXIsAudioTrack(targetTrack)!=NFXIsAudioTrack(self.clipTrackIndices[index].integerValue)) {
        [self rebuildTrackPopup];
        return;
    }
    if(self.clipTrackIndices[index].integerValue==targetTrack) return;
    self.clipTrackIndices[index]=@(targetTrack);
    if(![self commitTimelineArraysToEngine:NO]) { self.projectStatus.stringValue=@"Could not move the selected clip to that track."; return; }
    [self normalizeMagneticStoryline];
    [self rebuildTrackPopup];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Moved clip to %@",NFXTrackName(targetTrack)];
}

- (void)saveProject:(id)sender {
    (void)sender;
    if(self.timelineItems.count!=self.clipSourceIns.count || self.timelineItems.count!=self.clipSourceDurations.count || self.timelineItems.count!=self.clipTrackIndices.count || self.timelineItems.count!=self.clipLinkedIdentifiers.count || self.timelineItems.count!=self.clipOffsets.count) {
        self.projectStatus.stringValue=@"Cannot save: timeline clip data is inconsistent.";
        return;
    }
    NSMutableArray *media=[NSMutableArray arrayWithCapacity:self.mediaItems.count];
    for(NSURL *url in self.mediaItems) [media addObject:url.absoluteString ?: @""];
    NSMutableArray *clips=[NSMutableArray arrayWithCapacity:self.timelineItems.count];
    for(NSUInteger i=0;i<self.timelineItems.count;i++) {
        [clips addObject:@{
            @"mediaURL":self.timelineItems[i].absoluteString ?: @"",
            @"sourceInSeconds":self.clipSourceIns[i],
            @"durationSeconds":self.clipSourceDurations[i],
            @"trackIndex":(self.clipTrackIndices.count>i ? self.clipTrackIndices[i] : @0),
            @"linkedClipId":(self.clipLinkedIdentifiers.count>i ? self.clipLinkedIdentifiers[i] : @0),
            @"timelineStartSeconds":@(MAX(0.0,(self.clipOffsets[i].doubleValue-4.0)/MAX(1.0,self.timelinePixelsPerSecond)))
        }];
    }
    NSDictionary *document=@{
        @"format":@"com.nocturne.video-project",
        @"schemaVersion":@1,
        @"sequenceFrameRate":self.frameRatePopup.titleOfSelectedItem ?: @"30",
        @"videoTrackCount":@(self.videoTrackCount),
        @"audioTrackCount":@(self.audioTrackCount),
        @"audioTrackVolumes":[self serializedAudioTrackVolumes],
        @"audioTrackPans":[self serializedAudioTrackPans],
        @"media":media,
        @"clips":clips
    };
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:document options:NSJSONWritingPrettyPrinted error:&error];
    if(!data) {
        self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not encode project: %@",error.localizedDescription ?: @"Unknown error"];
        return;
    }
    NSURL *url=self.currentProjectURL ?: [self projectURLFromPanel:YES];
    if(!url) return;
    if(![[url.pathExtension lowercaseString] isEqualToString:@"nocturne"]) url=[url URLByAppendingPathExtension:@"nocturne"];
    if(![data writeToURL:url options:NSDataWritingAtomic error:&error]) {
        self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not save project: %@",error.localizedDescription ?: @"Unknown error"];
        NFXLog(@"PROJECT_SAVE_FAILED error=%@",error.localizedDescription);
        return;
    }
    self.currentProjectURL=url;
    NFXLog(@"PROJECT_SAVED clips=%lu media=%lu",(unsigned long)clips.count,(unsigned long)media.count);
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Project saved: %@",url.lastPathComponent];
}
- (void)openProject:(id)sender {
    (void)sender;
    NSURL *url=[self projectURLFromPanel:NO];
    if(!url) return;
    NSError *error=nil;
    NSData *data=[NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:&error];
    id parsed=data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error] : nil;
    if(![parsed isKindOfClass:[NSDictionary class]] ||
       ![parsed[@"format"] isEqual:@"com.nocturne.video-project"] ||
       [parsed[@"schemaVersion"] integerValue]!=1 ||
       ![parsed[@"media"] isKindOfClass:[NSArray class]] ||
       ![parsed[@"clips"] isKindOfClass:[NSArray class]]) {
        self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not open project: %@",error.localizedDescription ?: @"Unsupported or invalid project file."];
        NFXLog(@"PROJECT_OPEN_FAILED error=%@",error.localizedDescription ?: @"invalid_schema");
        return;
    }
    NSMutableArray<NSURL *> *media=[NSMutableArray array];
    for(id value in parsed[@"media"]) {
        NSURL *mediaURL=[value isKindOfClass:[NSString class]] ? [NSURL URLWithString:value] : nil;
        if(!mediaURL.isFileURL) {
            self.projectStatus.stringValue=@"Could not open project: a media reference is invalid.";
            return;
        }
        if(![media containsObject:mediaURL]) [media addObject:mediaURL];
    }
    NSMutableArray<NSURL *> *timeline=[NSMutableArray array];
    NSMutableArray<NSNumber *> *sourceIns=[NSMutableArray array];
    NSMutableArray<NSNumber *> *durations=[NSMutableArray array];
    NSMutableArray<NSNumber *> *trackIndices=[NSMutableArray array];
    NSMutableArray<NSNumber *> *linkedIdentifiers=[NSMutableArray array];
    NSMutableArray<NSNumber *> *timelineStarts=[NSMutableArray array];
    NSMutableDictionary<NSNumber *,NSNumber *> *trackEnds=[NSMutableDictionary dictionary];
    for(id clip in parsed[@"clips"]) {
        if(![clip isKindOfClass:[NSDictionary class]]) {
            self.projectStatus.stringValue=@"Could not open project: a clip record is invalid.";
            return;
        }
        NSURL *mediaURL=[clip[@"mediaURL"] isKindOfClass:[NSString class]] ? [NSURL URLWithString:clip[@"mediaURL"]] : nil;
        NSNumber *sourceIn=[clip[@"sourceInSeconds"] isKindOfClass:[NSNumber class]] ? clip[@"sourceInSeconds"] : nil;
        NSNumber *duration=[clip[@"durationSeconds"] isKindOfClass:[NSNumber class]] ? clip[@"durationSeconds"] : nil;
        if(!mediaURL.isFileURL || !sourceIn || !duration || !isfinite(sourceIn.doubleValue) || sourceIn.doubleValue<0 ||
           !isfinite(duration.doubleValue) || duration.doubleValue<=0) {
            self.projectStatus.stringValue=@"Could not open project: a clip has invalid timing or media.";
            return;
        }
        if(![media containsObject:mediaURL]) [media addObject:mediaURL];
        [timeline addObject:mediaURL];
        [sourceIns addObject:sourceIn];
        [durations addObject:duration];
        NSNumber *track=[clip[@"trackIndex"] isKindOfClass:[NSNumber class]] ? clip[@"trackIndex"] : @0;
        NSInteger trackIndex=MAX(0,MIN(15,track.integerValue));
        [trackIndices addObject:@(trackIndex)];
        NSNumber *linkedID=[clip[@"linkedClipId"] isKindOfClass:[NSNumber class]] ? clip[@"linkedClipId"] : @0;
        [linkedIdentifiers addObject:linkedID];
        NSNumber *savedStart=[clip[@"timelineStartSeconds"] isKindOfClass:[NSNumber class]] ? clip[@"timelineStartSeconds"] : nil;
        double previousEnd=[trackEnds[@(trackIndex)] doubleValue];
        double timelineStart=savedStart && isfinite(savedStart.doubleValue) && savedStart.doubleValue>=0 ? savedStart.doubleValue : previousEnd;
        [timelineStarts addObject:@(timelineStart)];
        trackEnds[@(trackIndex)]=@(timelineStart+duration.doubleValue);
    }
    self.currentProjectURL=url;
    self.mediaItems=media;
    self.timelineItems=timeline;
    self.clipSourceIns=sourceIns;
    self.clipSourceDurations=durations;
    self.clipTrackIndices=trackIndices;
    self.clipLinkedIdentifiers=linkedIdentifiers;
    self.videoTrackCount=MAX(1,parsed[@"videoTrackCount"] ? [parsed[@"videoTrackCount"] integerValue] : 1);
    self.audioTrackCount=MAX(1,parsed[@"audioTrackCount"] ? [parsed[@"audioTrackCount"] integerValue] : 1);
    for(NSNumber *trackValue in trackIndices) { NSInteger t=trackValue.integerValue; if((t%2)==0) self.videoTrackCount=MAX(self.videoTrackCount,t/2+1); else self.audioTrackCount=MAX(self.audioTrackCount,(t+1)/2); }
    self.audioTrackVolumes=[self audioTrackSettingsFromJSON:parsed[@"audioTrackVolumes"] defaultValue:0.82];
    self.audioTrackPans=[self audioTrackSettingsFromJSON:parsed[@"audioTrackPans"] defaultValue:0.0];
    self.clipWidths=[NSMutableArray arrayWithCapacity:durations.count];
    self.clipOffsets=[NSMutableArray arrayWithCapacity:durations.count];
    self.clipIdentifiers=[NSMutableArray arrayWithCapacity:durations.count];
    for(NSUInteger i=0;i<durations.count;i++) {
        NSNumber *duration=durations[i];
        [self.clipWidths addObject:@(MAX(12.0,duration.doubleValue*self.timelinePixelsPerSecond))];
        [self.clipOffsets addObject:@(4.0+timelineStarts[i].doubleValue*self.timelinePixelsPerSecond)];
        [self.clipIdentifiers addObject:@(i+1)];
    }
    NSString *fps=[parsed[@"sequenceFrameRate"] isKindOfClass:[NSString class]] ? parsed[@"sequenceFrameRate"] : @"30";
    if([self.frameRatePopup itemTitles].count && [[self.frameRatePopup itemTitles] containsObject:fps])
        [self.frameRatePopup selectItemWithTitle:fps];
    [self changeFrameRate:nil];
    if(![self commitTimelineArraysToEngine:YES]) {
        self.projectStatus.stringValue=@"Could not open project: timeline model is invalid.";
        return;
    }
    [self syncTimelineArraysFromEngine];
    self.selectedMediaURL=self.mediaItems.firstObject;
    self.selectedClip=nil;
    self.selectedTimelineClipID=nil;
    [self rebuildMediaLibrary];
    [self normalizeMagneticStoryline];
    NSUInteger missing=0;
    for(NSURL *mediaURL in self.mediaItems) if(![[NSFileManager defaultManager] fileExistsAtPath:mediaURL.path]) missing++;
    self.projectStatus.stringValue=missing
        ? [NSString stringWithFormat:@"Project opened with %lu missing item(s). Select a missing item, then choose File > Relink Selected Media…",(unsigned long)missing]
        : [NSString stringWithFormat:@"Project opened: %@ • %lu clip(s)",url.lastPathComponent,(unsigned long)timeline.count];
    NFXLog(@"PROJECT_OPENED clips=%lu media=%lu missing=%lu",(unsigned long)timeline.count,(unsigned long)media.count,(unsigned long)missing);
}
- (void)addMediaURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) {
        if (![self.mediaItems containsObject:u]) [self.mediaItems addObject:u];
    }
    if (!self.selectedMediaURL && self.mediaItems.count) self.selectedMediaURL = self.mediaItems.firstObject;
    [self rebuildMediaLibrary];
    self.projectStatus.stringValue = [NSString stringWithFormat:@"%lu media item(s) imported • %@ selected", (unsigned long)self.mediaItems.count, self.selectedMediaURL.lastPathComponent ?: @"no media"];
}
- (void)loadDurationForURL:(NSURL *)url completion:(void (^)(double duration, NSError *error))completion {
    if(!url) return;
    NFXLog(@"MEDIA_METADATA_BEGIN extension=%@",url.pathExtension.lowercaseString);
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    [asset loadValuesAsynchronouslyForKeys:@[@"duration"] completionHandler:^{
        NSError *loadError=nil;
        AVKeyValueStatus status=[asset statusOfValueForKey:@"duration" error:&loadError];
        double seconds=status==AVKeyValueStatusLoaded ? CMTimeGetSeconds(asset.duration) : NAN;
        if(status!=AVKeyValueStatusLoaded && !loadError) {
            loadError=[NSError errorWithDomain:@"NOCTURNEVideo.MediaImport" code:1
                                      userInfo:@{NSLocalizedDescriptionKey:@"AVFoundation could not load this media file's duration."}];
        }
        NSString *ext=url.pathExtension.lowercaseString;
        BOOL stillImage=[@[@"jpg",@"jpeg",@"png",@"tif",@"tiff"] containsObject:ext];
        if(status==AVKeyValueStatusLoaded && (!isfinite(seconds) || seconds<=0) && stillImage) seconds=4.0;
        else if(status==AVKeyValueStatusLoaded && (!isfinite(seconds) || seconds<=0)) {
            loadError=[NSError errorWithDomain:@"NOCTURNEVideo.MediaImport" code:2
                                      userInfo:@{NSLocalizedDescriptionKey:@"The media file has no usable duration."}];
        }
        if(loadError) NFXLog(@"MEDIA_METADATA_FAILED extension=%@ status=%ld error=%@",url.pathExtension.lowercaseString,(long)status,loadError.localizedDescription);
        else NFXLog(@"MEDIA_METADATA_READY extension=%@ duration=%.3f",url.pathExtension.lowercaseString,seconds);
        dispatch_async(dispatch_get_main_queue(), ^{
            if(completion) completion(seconds,loadError);
        });
    }];
}
- (void)appendURLToTimeline:(NSURL *)url {
    if(!url) return;
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Reading media: %@",url.lastPathComponent];
    [self loadDurationForURL:url completion:^(double seconds,NSError *error) {
        if(error) {
            self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not add %@: %@",url.lastPathComponent,error.localizedDescription];
            return;
        }
        [self insertURLToTimeline:url duration:seconds atIndex:[self.clipTrackIndices filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSNumber *track,NSDictionary *bindings){ (void)bindings; return track.integerValue==0; }]].count];
    }];
}
- (void)syncTimelineArraysFromEngine {
    double fps=_timelineEngine.frameRate().value();
    if(!isfinite(fps) || fps<=0) fps=30.0;
    self.timelineItems=[NSMutableArray array];
    self.clipWidths=[NSMutableArray array];
    self.clipOffsets=[NSMutableArray array];
    self.clipSourceIns=[NSMutableArray array];
    self.clipSourceDurations=[NSMutableArray array];
    self.clipIdentifiers=[NSMutableArray array];
    self.clipTrackIndices=[NSMutableArray array];
    self.clipLinkedIdentifiers=[NSMutableArray array];
    for(const nocturne::Clip& clip : _timelineEngine.clips()) {
        NSString *source=[[NSString alloc] initWithBytes:clip.source.data() length:clip.source.size() encoding:NSUTF8StringEncoding];
        NSURL *url=source ? [NSURL URLWithString:source] : nil;
        if(!url.isFileURL) continue;
        double sourceIn=(double)clip.sourceIn/fps;
        double sourceDuration=(double)clip.duration()/fps;
        double timelineDuration=sourceDuration/MAX(0.000001,clip.playbackRate);
        [self.timelineItems addObject:url];
        [self.clipIdentifiers addObject:@(clip.id)];
        [self.clipTrackIndices addObject:@(clip.trackIndex)];
        if((clip.trackIndex%2)==0) self.videoTrackCount=MAX(self.videoTrackCount,clip.trackIndex/2+1);
        else self.audioTrackCount=MAX(self.audioTrackCount,(clip.trackIndex+1)/2);
        [self.clipLinkedIdentifiers addObject:@(clip.linkedClipId)];
        [self.clipSourceIns addObject:@(sourceIn)];
        [self.clipSourceDurations addObject:@(sourceDuration)];
        [self.clipWidths addObject:@(MAX(12.0,timelineDuration*self.timelinePixelsPerSecond))];
        [self.clipOffsets addObject:@(4.0+((double)clip.timelineStart/fps)*self.timelinePixelsPerSecond)];
    }
}
- (BOOL)commitTimelineArraysToEngine:(BOOL)resetUndoHistory {
    NSUInteger count=self.timelineItems.count;
    if(count!=self.clipIdentifiers.count || count!=self.clipSourceIns.count || count!=self.clipSourceDurations.count || count!=self.clipTrackIndices.count || count!=self.clipLinkedIdentifiers.count) return NO;
    double fps=_timelineEngine.frameRate().value();
    if(!isfinite(fps) || fps<=0) return NO;
    std::vector<size_t> order;
    order.reserve(count);
    for(size_t i=0;i<count;i++) order.push_back(i);
    std::stable_sort(order.begin(),order.end(),[self](size_t a,size_t b) {
        NSInteger trackA=self.clipTrackIndices[a].integerValue,trackB=self.clipTrackIndices[b].integerValue;
        if(trackA!=trackB) return trackA<trackB;
        return self.clipOffsets[a].doubleValue<self.clipOffsets[b].doubleValue;
    });
    std::vector<nocturne::Clip> clips;
    clips.reserve(count);
    int64_t primaryStart=0;
    for(size_t index : order) {
        NSURL *url=self.timelineItems[index];
        double sourceInSeconds=self.clipSourceIns[index].doubleValue;
        double durationSeconds=self.clipSourceDurations[index].doubleValue;
        if(!url.isFileURL || !isfinite(sourceInSeconds) || sourceInSeconds<0 || !isfinite(durationSeconds) || durationSeconds<=0) return NO;
        int64_t sourceIn=(int64_t)llround(sourceInSeconds*fps);
        int64_t sourceDuration=MAX((int64_t)1,(int64_t)llround(durationSeconds*fps));
        uint64_t identifier=self.clipIdentifiers[index].unsignedLongLongValue;
        if(identifier==0) return NO;
        int32_t track=(int32_t)MAX(0,MIN(15,self.clipTrackIndices[index].intValue));
        int64_t timelineStart=track==0 ? primaryStart : (int64_t)llround(MAX(0.0,(self.clipOffsets[index].doubleValue-4.0)/MAX(1.0,self.timelinePixelsPerSecond))*fps);
        clips.push_back({identifier,std::string(url.absoluteString.UTF8String ?: ""),timelineStart,sourceIn,sourceIn+sourceDuration,1.0,true,track,self.clipLinkedIdentifiers[index].unsignedLongLongValue});
        if(track==0) primaryStart+=sourceDuration;
    }
    return _timelineEngine.replaceAll(std::move(clips),!resetUndoHistory);
}
- (void)insertURLToTimeline:(NSURL *)url duration:(double)seconds atIndex:(NSUInteger)index {
    [self insertURLToTimeline:url duration:seconds atIndex:index trackIndex:0];
}
- (void)insertURLToTimeline:(NSURL *)url duration:(double)seconds atIndex:(NSUInteger)index trackIndex:(NSInteger)trackIndex {
    if(!url.isFileURL || !isfinite(seconds) || seconds<=0 || trackIndex<0 || trackIndex>15) return;
    NSMutableArray<NSNumber *> *laneIndices=[NSMutableArray array];
    for(NSUInteger i=0;i<self.clipTrackIndices.count;i++) if(self.clipTrackIndices[i].integerValue==trackIndex) [laneIndices addObject:@(i)];
    index=MIN(index,laneIndices.count);
    double fps=_timelineEngine.frameRate().value();
    int64_t durationFrames=MAX((int64_t)1,(int64_t)llround(seconds*fps));
    int64_t start=-1;
    if(index<laneIndices.count) {
        NSUInteger arrayIndex=laneIndices[index].unsignedIntegerValue;
        start=(int64_t)llround(MAX(0.0,(self.clipOffsets[arrayIndex].doubleValue-4.0)/MAX(1.0,self.timelinePixelsPerSecond))*fps);
    }
    uint64_t identifier=_timelineEngine.insert(std::string(url.absoluteString.UTF8String ?: ""),durationFrames,start,(int32_t)trackIndex);
    if(identifier==0) {
        self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not add %@ to the timeline.",url.lastPathComponent];
        return;
    }
    self.selectedMediaURL=url;
    [self syncTimelineArraysFromEngine];
    self.selectedTimelineClipID=@(identifier);
    self.selectedClip=[@{@"url":url,@"id":self.selectedTimelineClipID,@"index":@([self.clipIdentifiers indexOfObject:self.selectedTimelineClipID])} mutableCopy];
    [self normalizeMagneticStoryline];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Added %@ to %@",url.lastPathComponent,NFXTrackName(trackIndex)];
}
- (void)insertDroppedURLs:(NSArray<NSURL *> *)urls atPoint:(NSPoint)point {
    [self insertDroppedURLs:urls atPoint:point trackIndex:0];
}
- (void)insertDroppedURLs:(NSArray<NSURL *> *)urls atPoint:(NSPoint)point trackIndex:(NSInteger)trackIndex {
    NFXLog(@"TIMELINE_DROP_BEGIN count=%lu track=%ld point=%.1f,%.1f",(unsigned long)urls.count,(long)trackIndex,point.x,point.y);
    CGFloat x=MAX(0,point.x-124);
    NSMutableArray<NSNumber *> *laneIndices=[NSMutableArray array];
    for(NSUInteger i=0;i<self.clipTrackIndices.count;i++) if(self.clipTrackIndices[i].integerValue==trackIndex) [laneIndices addObject:@(i)];
    NSUInteger index=0;
    while(index<laneIndices.count) {
        NSUInteger arrayIndex=laneIndices[index].unsignedIntegerValue;
        CGFloat midpoint=self.clipOffsets[arrayIndex].doubleValue+self.clipWidths[arrayIndex].doubleValue*0.5;
        if(x<midpoint) break;
        index++;
    }
    [self loadAndInsertDroppedURLs:urls atTrackIndex:trackIndex atIndex:index offset:0];
}
- (void)loadAndInsertDroppedURLs:(NSArray<NSURL *> *)urls atIndex:(NSUInteger)index offset:(NSUInteger)offset {
    [self loadAndInsertDroppedURLs:urls atTrackIndex:0 atIndex:index offset:offset];
}
- (void)loadAndInsertDroppedURLs:(NSArray<NSURL *> *)urls atTrackIndex:(NSInteger)trackIndex atIndex:(NSUInteger)index offset:(NSUInteger)offset {
    if(offset>=urls.count) { NFXLog(@"TIMELINE_DROP_COMPLETE"); return; }
    NSURL *url=urls[offset];
    NFXLog(@"TIMELINE_DROP_MEDIA offset=%lu extension=%@",(unsigned long)offset,url.pathExtension.lowercaseString);
    [self addMediaURLs:@[url]];
    [self loadDurationForURL:url completion:^(double seconds,NSError *error) {
        NSUInteger nextIndex=index;
        if(error) {
            NFXLog(@"TIMELINE_DROP_MEDIA_FAILED offset=%lu error=%@",(unsigned long)offset,error.localizedDescription);
            self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not add %@: %@",url.lastPathComponent,error.localizedDescription];
        } else {
            [self insertURLToTimeline:url duration:seconds atIndex:index trackIndex:trackIndex];
            NFXLog(@"TIMELINE_DROP_MEDIA_INSERTED offset=%lu index=%lu duration=%.3f",(unsigned long)offset,(unsigned long)index,seconds);
            nextIndex=index+1;
        }
        [self loadAndInsertDroppedURLs:urls atTrackIndex:trackIndex atIndex:nextIndex offset:offset+1];
    }];
}
- (void)normalizeMagneticStoryline {
    [self syncTimelineArraysFromEngine];
    if(self.selectedTimelineClipID) {
        NSUInteger index=[self.clipIdentifiers indexOfObject:self.selectedTimelineClipID];
        if(index!=NSNotFound)
            self.selectedClip=[@{@"url":self.timelineItems[index],@"id":self.selectedTimelineClipID,@"index":@(index)} mutableCopy];
        else { self.selectedTimelineClipID=nil; self.selectedClip=nil; }
    }
    [self rebuildTimeline];
}
- (void)detachAudioFromClipID:(NSNumber *)identifier {
    NSUInteger index=[self.clipIdentifiers indexOfObject:identifier];
    if(index==NSNotFound) return;
    uint64_t audioID=_timelineEngine.duplicateToTrack(identifier.unsignedLongLongValue,1);
    if(audioID==0) { self.projectStatus.stringValue=@"Could not detach this clip’s audio."; return; }
    [self syncTimelineArraysFromEngine];
    self.selectedTimelineClipID=@(audioID);
    [self normalizeMagneticStoryline];
    self.projectStatus.stringValue=@"Audio detached to the Audio Track; video remains in the primary storyline";
}
- (void)detachOrReattachAudio:(id)sender {
    (void)sender;
    NSNumber *identifier=self.selectedTimelineClipID;
    NSUInteger index=identifier ? [self.clipIdentifiers indexOfObject:identifier] : NSNotFound;
    if(index==NSNotFound) { self.projectStatus.stringValue=@"Select a video clip before detaching its audio."; NSBeep(); return; }
    if(NFXIsAudioTrack(self.clipTrackIndices[index].integerValue)) {
        uint64_t linked=self.clipLinkedIdentifiers[index].unsignedLongLongValue;
        if(linked==0) {
            self.clipTrackIndices[index]=@0;
            if(![self commitTimelineArraysToEngine:NO]) { self.projectStatus.stringValue=@"Could not move this clip back to the primary storyline."; return; }
            [self normalizeMagneticStoryline];
            self.projectStatus.stringValue=@"Clip returned to the primary video storyline";
            return;
        }
        if(!_timelineEngine.removeLinkedClips(linked)) { self.projectStatus.stringValue=@"Could not reattach audio to its video clip."; NSBeep(); return; }
        self.selectedTimelineClipID=@(linked);
        [self normalizeMagneticStoryline];
        self.projectStatus.stringValue=@"Audio reattached to its video clip";
        return;
    }
    uint64_t selectedID=identifier.unsignedLongLongValue;
    BOOL hasDetachedAudio=NO;
    for(NSNumber *linkedID in self.clipLinkedIdentifiers) if(linkedID.unsignedLongLongValue==selectedID) { hasDetachedAudio=YES; break; }
    if(hasDetachedAudio) {
        if(_timelineEngine.removeLinkedClips(selectedID)) {
            [self normalizeMagneticStoryline];
            self.projectStatus.stringValue=@"Audio reattached to its video clip";
        }
        return;
    }
    NSURL *url=self.timelineItems[index];
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Checking audio: %@",url.lastPathComponent];
    [asset loadValuesAsynchronouslyForKeys:@[@"tracks"] completionHandler:^{
        NSError *error=nil;
        AVKeyValueStatus status=[asset statusOfValueForKey:@"tracks" error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSUInteger current=[self.clipIdentifiers indexOfObject:@(selectedID)];
            if(current==NSNotFound) return;
            if(status!=AVKeyValueStatusLoaded || [asset tracksWithMediaType:AVMediaTypeAudio].count==0) {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"%@ has no readable audio track%@",url.lastPathComponent,error ? [NSString stringWithFormat:@": %@",error.localizedDescription] : @""];
                NSBeep();
                return;
            }
            [self detachAudioFromClipID:@(selectedID)];
        });
    }];
}

- (void)splitSelectedClip:(id)sender {
    (void)sender;
    NSNumber *identifier=self.selectedTimelineClipID;
    if(!identifier) { NSBeep(); return; }
    NSUInteger index=[self.clipIdentifiers indexOfObject:identifier];
    if(index==NSNotFound) return;
    NSURL *url=self.timelineItems[index];
    double fps=_timelineEngine.frameRate().value();
    int64_t cutFrame=(int64_t)llround(MAX(0.0,(self.playheadX-4.0)/self.timelinePixelsPerSecond)*fps);
    if(!_timelineEngine.split(identifier.unsignedLongLongValue,cutFrame)) {
        self.projectStatus.stringValue=@"Move the playhead inside the selected clip to split it.";
        NSBeep();
        return;
    }
    [self syncTimelineArraysFromEngine];
    NSUInteger rightIndex=NSNotFound;
    for(NSUInteger i=0;i<_timelineEngine.clips().size();i++) {
        const nocturne::Clip& clip=_timelineEngine.clips()[i];
        if(clip.id!=identifier.unsignedLongLongValue && clip.timelineStart==cutFrame &&
           [self.clipIdentifiers[i] unsignedLongLongValue]==clip.id) { rightIndex=i; break; }
    }
    if(rightIndex!=NSNotFound)
        self.selectedTimelineClipID=self.clipIdentifiers[rightIndex];
    if(rightIndex!=NSNotFound) self.selectedClip=[@{@"url":url,@"id":self.selectedTimelineClipID,@"index":@(rightIndex)} mutableCopy];
    [self normalizeMagneticStoryline];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Split %@ at playhead",url.lastPathComponent];
}
- (void)deleteSelectedClip:(id)sender {
    (void)sender;
    NSNumber *identifier=self.selectedTimelineClipID;
    if(!identifier || !_timelineEngine.rippleDelete(identifier.unsignedLongLongValue)) { NSBeep(); return; }
    self.selectedClip=nil;
    self.selectedTimelineClipID=nil;
    [self normalizeMagneticStoryline];
}
- (void)undoTimelineEdit:(id)sender {
    (void)sender;
    if(!_timelineEngine.undo()) { NSBeep(); return; }
    self.selectedClip=nil;
    self.selectedTimelineClipID=nil;
    [self normalizeMagneticStoryline];
    self.projectStatus.stringValue=@"Timeline edit undone";
}
- (void)redoTimelineEdit:(id)sender {
    (void)sender;
    if(!_timelineEngine.redo()) { NSBeep(); return; }
    self.selectedClip=nil;
    self.selectedTimelineClipID=nil;
    [self normalizeMagneticStoryline];
    self.projectStatus.stringValue=@"Timeline edit redone";
}

- (void)changeFrameRate:(id)sender {
    (void)sender;
    NSString *value = self.frameRatePopup.titleOfSelectedItem;
    self.projectFrameRate = (NSInteger)llround(value.doubleValue);
    if ([value isEqualToString:@"23.976"]) self.projectFrameRate = 24;
    if ([value isEqualToString:@"29.97"]) self.projectFrameRate = 30;
    _timelineEngine.setFrameRate(NFXFrameRate(value));
    for (NSView *view in [self.timeline.subviews copy]) {
        if ([view isKindOfClass:[NSTextField class]] && view.tag == 901) {
            ((NSTextField *)view).stringValue = [NSString stringWithFormat:@"Sequence: %@ fps  •  Source clips retain their original frame rates", value];
        }
    }
}

- (void)importMedia:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"Import video and audio media";
    panel.message = @"Choose video, audio, or image files to add to the media library.";
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = NO;
    panel.canChooseFiles = YES;
    panel.allowedFileTypes = @[@"mov", @"mp4", @"m4v", @"mkv", @"avi", @"wav", @"aif", @"aiff", @"mp3", @"m4a", @"aac", @"jpg", @"jpeg", @"png", @"tif", @"tiff"];
    if ([panel runModal] != NSModalResponseOK) return;
    [self addMediaURLs:panel.URLs];
    if (panel.URLs.count) {
        self.selectedMediaURL = panel.URLs.firstObject;
        [self playMediaURL:self.selectedMediaURL];
        self.projectStatus.stringValue = [NSString stringWithFormat:@"Selected %@ • click ADD TO TIMELINE", self.selectedMediaURL.lastPathComponent];
    }
    [self rebuildMediaLibrary];
    self.projectStatus.stringValue = [NSString stringWithFormat:@"%lu media item(s) imported", (unsigned long)self.mediaItems.count];
}

- (void)rebuildMediaLibrary {
    for (NSView *view in [self.mediaList.subviews copy]) [view removeFromSuperview];
    CGFloat y = MAX(0, (CGFloat)self.mediaItems.count * 34);
    for (NSInteger i = 0; i < (NSInteger)self.mediaItems.count; i++) {
        NSURL *url = self.mediaItems[i];
        y -= 34;
        NFXMediaDragView *item = [[NFXMediaDragView alloc] initWithFrame:NSMakeRect(2, y, 204, 30)];
        item.mediaURL = url;
        BOOL mediaExists=[[NSFileManager defaultManager] fileExistsAtPath:url.path];
        item.displayTitle = mediaExists ? url.lastPathComponent : [@"MISSING • " stringByAppendingString:url.lastPathComponent];
        item.toolTip = url.path;
        item.onSelect = ^{
            self.selectedMediaURL=url;
            if([[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"Selected: %@",url.lastPathComponent];
                [self playMediaURL:url];
            } else {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"Missing media: %@ • choose File > Relink Selected Media…",url.lastPathComponent];
            }
        };
        [self.mediaList addSubview:item];
    }
    self.mediaList.frame = NSMakeRect(0, 0, 208, MAX(34, (CGFloat)self.mediaItems.count * 34));
}

- (void)relinkSelectedMedia:(id)sender {
    (void)sender;
    NSURL *missingURL=self.selectedMediaURL;
    if(!missingURL.isFileURL || [[NSFileManager defaultManager] fileExistsAtPath:missingURL.path]) {
        self.projectStatus.stringValue=@"Select a missing item in the Media Library before relinking.";
        NSBeep();
        return;
    }
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    panel.title=[NSString stringWithFormat:@"Relink %@",missingURL.lastPathComponent];
    panel.message=@"Choose the replacement media file. All timeline clips that used the missing file will be updated.";
    panel.canChooseDirectories=NO;
    panel.canChooseFiles=YES;
    panel.allowsMultipleSelection=NO;
    if([panel runModal]!=NSModalResponseOK || !panel.URL.isFileURL) return;
    NSURL *replacementURL=panel.URL;
    for(NSUInteger i=0;i<self.mediaItems.count;i++)
        if([self.mediaItems[i] isEqual:missingURL]) self.mediaItems[i]=replacementURL;
    for(NSUInteger i=0;i<self.timelineItems.count;i++)
        if([self.timelineItems[i] isEqual:missingURL]) self.timelineItems[i]=replacementURL;
    if(![self commitTimelineArraysToEngine:NO]) {
        self.projectStatus.stringValue=@"Could not update the timeline with the replacement media.";
        NFXLog(@"MEDIA_RELINK_FAILED old=%@ new=%@",missingURL.path,replacementURL.path);
        return;
    }
    self.selectedMediaURL=replacementURL;
    if(self.selectedClip) self.selectedClip[@"url"]=replacementURL;
    [self rebuildMediaLibrary];
    [self normalizeMagneticStoryline];
    [self playMediaURL:replacementURL];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Relinked %@ • save the project to keep this path",replacementURL.lastPathComponent];
    NFXLog(@"MEDIA_RELINKED old=%@ new=%@",missingURL.path,replacementURL.path);
}

- (void)selectMedia:(NSButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.mediaItems.count) return;
    NSURL *url = self.mediaItems[sender.tag];
    self.selectedMediaURL = url;
    self.projectStatus.stringValue = [NSString stringWithFormat:@"Selected: %@ • click ADD TO TIMELINE", url.lastPathComponent];
    [self playMediaURL:url];
}

- (void)playMediaURL:(NSURL *)url {
    [self removeSequenceTimeObserver];
    self.previewURL=url;
    if(self.observedPreviewItem) {
        @try { [self.observedPreviewItem removeObserver:self forKeyPath:@"status" context:(__bridge void *)self]; }
        @catch(NSException *exception) { (void)exception; }
        self.observedPreviewItem=nil;
    }
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:asset];
    self.observedPreviewItem=item;
    [item addObserver:self forKeyPath:@"status" options:(NSKeyValueObservingOptionInitial|NSKeyValueObservingOptionNew) context:(__bridge void *)self];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Loading preview: %@",url.lastPathComponent];
    self.player=[AVPlayer playerWithPlayerItem:item];
    self.playerView.player=self.player;
    [self beginPreviewTimeObservationForURL:url];
    [self.player play];
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey,id> *)change context:(void *)context {
    if(context==(__bridge void *)self && [keyPath isEqualToString:@"status"] && [object isKindOfClass:[AVPlayerItem class]]) {
        AVPlayerItem *item=(AVPlayerItem *)object;
        AVPlayerItemStatus status=item.status;
        NSError *error=item.error;
        dispatch_async(dispatch_get_main_queue(), ^{
            if(item!=self.observedPreviewItem) return;
            if(status==AVPlayerItemStatusReadyToPlay) {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"Playing preview: %@",self.previewURL.lastPathComponent];
            } else if(status==AVPlayerItemStatusFailed) {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not play %@: %@",self.previewURL.lastPathComponent,error.localizedDescription ?: @"AVPlayer reported an unknown playback error."];
            }
        });
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)addSelectedToTimeline:(id)sender {
    (void)sender;
    NSURL *mediaToAdd=self.selectedMediaURL;
    if(!mediaToAdd && self.mediaItems.count) mediaToAdd=self.mediaItems.firstObject;
    if(!mediaToAdd) {
        self.projectStatus.stringValue=@"Import media, select an item in the Media Library, then click ADD TO TIMELINE.";
        NSBeep();
        return;
    }
    self.selectedMediaURL=mediaToAdd;
    [self appendURLToTimeline:mediaToAdd];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Added to timeline: %@",mediaToAdd.lastPathComponent];
}

- (void)rebuildTimeline {
    NFXLog(@"TIMELINE_REBUILD clip_count=%lu",(unsigned long)self.timelineItems.count);
    __weak typeof(self) weakSelf = self;
    for (NSView *view in [self.clipList.subviews copy]) [view removeFromSuperview];
    CGFloat storylineEnd=0;
    for(NSUInteger i=0;i<self.clipOffsets.count && i<self.clipWidths.count;i++)
        storylineEnd=MAX(storylineEnd,self.clipOffsets[i].doubleValue+self.clipWidths[i].doubleValue);
    for(NSNumber *trackValue in self.clipTrackIndices) {
        NSInteger track=MAX(0,MIN(15,trackValue.integerValue));
        if(NFXIsAudioTrack(track)) self.audioTrackCount=MAX(self.audioTrackCount,(track+1)/2);
        else self.videoTrackCount=MAX(self.videoTrackCount,track/2+1);
    }
    CGFloat visibleWidth=MAX(self.rootView.bounds.size.width-42,760);
    CGFloat contentWidth=MAX(visibleWidth,storylineEnd+180);
    NSInteger lastTrackIndex=MAX(NFXVideoTrackIndex(self.videoTrackCount-1),NFXAudioTrackIndex(self.audioTrackCount-1));
    NSInteger rowCount=lastTrackIndex+1;
    CGFloat contentHeight=MAX(170.0,10.0+rowCount*160.0);
    NSMutableDictionary<NSNumber *,NSView *> *trackLanes=[NSMutableDictionary dictionary];
    for(NSInteger trackIndex=0;trackIndex<=lastTrackIndex;trackIndex++) {
        BOOL audioTrack=NFXIsAudioTrack(trackIndex);
        NSInteger ordinal=audioTrack ? (trackIndex+1)/2 : trackIndex/2;
        if((audioTrack && ordinal>=self.audioTrackCount) || (!audioTrack && ordinal>=self.videoTrackCount)) continue;
        CGFloat rowY=5.0+trackIndex*160.0;
        NSTextField *label=[self text:NFXTrackName(trackIndex) size:9 color:EditorColor(0.72,0.74,0.82)];
        label.frame=NSMakeRect(4,rowY+64,116,18);
        [self.clipList addSubview:label];
        NFXDropView *row=[[NFXDropView alloc] initWithFrame:NSMakeRect(124,rowY,contentWidth-132,150)];
        row.wantsLayer=YES;
        row.layer.backgroundColor=audioTrack ? EditorColor(0.09,0.105,0.115).CGColor : EditorColor(0.105,0.11,0.13).CGColor;
        row.layer.cornerRadius=3;
        if(audioTrack) row.toolTip=@"Audio track — select clips and route audio tracks with the TRACK menu.";
        [trackLanes setObject:row forKey:@(trackIndex)];
        [self.clipList addSubview:row];
        __weak NFXDropView *weakRow=row;
        NSInteger destinationTrack=trackIndex;
        row.dropLocationHandler=^(NSArray<NSURL *> *urls,NSPoint rowPoint) {
            NFXDropView *activeRow=weakRow;
            EditorAppDelegate *editor=weakSelf;
            if(!activeRow || !editor) return;
            NSPoint documentPoint=[activeRow convertPoint:rowPoint toView:editor.clipList];
            [editor insertDroppedURLs:urls atPoint:documentPoint trackIndex:destinationTrack];
        };
        row.timelineZoomHandler=^(CGFloat magnification,NSPoint point) { (void)point; [weakSelf zoomTimelineByFactor:exp(magnification)]; };
        row.timelineScrubHandler=^(CGFloat rowX) { [weakSelf seekTimelineToX:rowX]; };
        if(trackIndex==0) {
            NFXTimelineRulerView *ruler=[[NFXTimelineRulerView alloc] initWithFrame:NSMakeRect(0,130,contentWidth-132,20)];
            ruler.pixelsPerSecond=self.timelinePixelsPerSecond;
            ruler.onScrub=^(CGFloat x) { [weakSelf seekTimelineToX:x]; };
            [row addSubview:ruler];
        }
    }
    for(NSInteger i=0;i<(NSInteger)self.timelineItems.count;i++) {
        NSView *clipParent=trackLanes[self.clipTrackIndices[i]];
        if(!clipParent) {
            NFXLog(@"TIMELINE_CLIP_LANE_MISSING clip=%@ track=%@",self.clipIdentifiers[i],self.clipTrackIndices[i]);
            continue;
        }
        __weak NSView *weakClipLane=clipParent;
        NSURL *url=self.timelineItems[i];
        NFXClipView *clip=[[NFXClipView alloc] initWithFrame:NSMakeRect(self.clipOffsets[i].doubleValue,3,self.clipWidths[i].doubleValue,132)];
        __weak NFXClipView *weakClip=clip;
        clip.onZoom=^(CGFloat magnification,NSPoint point) { [weakSelf zoomTimelineByFactor:exp(magnification)]; };
        NSNumber *clipIdentifier=self.clipIdentifiers[i];
        double initialSourceIn=self.clipSourceIns[i].doubleValue;
        double initialSourceDuration=self.clipSourceDurations[i].doubleValue;
        NSInteger currentTrack=self.clipTrackIndices[i].integerValue;
        NSNumber *previousClipIdentifier=nil,*nextClipIdentifier=nil;
        NSURL *previousURL=nil,*nextURL=nil;
        double previousSourceIn=0,previousSourceDuration=0,nextSourceIn=0,nextSourceDuration=0;
        CGFloat nearestPreviousEnd=-CGFLOAT_MAX,nearestNextStart=CGFLOAT_MAX;
        CGFloat currentStart=self.clipOffsets[i].doubleValue,currentEnd=currentStart+self.clipWidths[i].doubleValue;
        for(NSUInteger neighborIndex=0;neighborIndex<self.timelineItems.count;neighborIndex++) {
            if(neighborIndex==i || self.clipTrackIndices[neighborIndex].integerValue!=currentTrack) continue;
            CGFloat neighborStart=self.clipOffsets[neighborIndex].doubleValue;
            CGFloat neighborEnd=neighborStart+self.clipWidths[neighborIndex].doubleValue;
            if(neighborEnd<=currentStart && neighborEnd>nearestPreviousEnd) { nearestPreviousEnd=neighborEnd; previousClipIdentifier=self.clipIdentifiers[neighborIndex]; previousURL=self.timelineItems[neighborIndex]; previousSourceIn=self.clipSourceIns[neighborIndex].doubleValue; previousSourceDuration=self.clipSourceDurations[neighborIndex].doubleValue; }
            if(neighborStart>=currentEnd && neighborStart<nearestNextStart) { nearestNextStart=neighborStart; nextClipIdentifier=self.clipIdentifiers[neighborIndex]; nextURL=self.timelineItems[neighborIndex]; nextSourceIn=self.clipSourceIns[neighborIndex].doubleValue; nextSourceDuration=self.clipSourceDurations[neighborIndex].doubleValue; }
        }
        clip.clipIdentifier=clipIdentifier;
        clip.onSelect=^{
            EditorAppDelegate *editor=weakSelf;
            NSView *activeLane=weakClipLane;
            if(!editor || !activeLane) return;
            editor.selectedTimelineClipID=clipIdentifier;
            editor.selectedClip=[@{@"url":url,@"id":clipIdentifier,@"index":@(i)} mutableCopy];
            [editor rebuildTrackPopup];
            NFXLog(@"TIMELINE_CLIP_SELECTED id=%@ index=%ld",clipIdentifier,(long)i);
            editor.projectStatus.stringValue=[NSString stringWithFormat:@"Selected clip: %@",url.lastPathComponent];
            for(NSView *view in [activeLane.subviews copy]) if([view isKindOfClass:[NFXClipView class]]) { NFXClipView *clipView=(NFXClipView *)view; clipView.selected=(clipView==weakClip); [clipView setNeedsDisplay:YES]; }
        };
        clip.onChange=^(CGFloat x,CGFloat width,CGFloat dx,NSInteger edge) {
            if(edge==-4) {
                if(!previousClipIdentifier || !previousURL || !nextClipIdentifier || !nextURL || !isfinite(weakSelf.timelinePixelsPerSecond) || weakSelf.timelinePixelsPerSecond<=0) return;
                double previousTotal=CMTimeGetSeconds([AVURLAsset URLAssetWithURL:previousURL options:nil].duration);
                double nextTotal=CMTimeGetSeconds([AVURLAsset URLAssetWithURL:nextURL options:nil].duration);
                if(!isfinite(previousTotal) || previousTotal<=0 || !isfinite(nextTotal) || nextTotal<=0) return;
                double minimumDelta=MAX(-previousSourceDuration+0.05,-nextSourceIn);
                double maximumDelta=MIN(previousTotal-previousSourceIn-previousSourceDuration,nextSourceDuration-0.05);
                if(maximumDelta<minimumDelta) return;
                double requestedDelta=(x-weakClip.initialX)/weakSelf.timelinePixelsPerSecond;
                double delta=MIN(maximumDelta,MAX(minimumDelta,requestedDelta));
                CGFloat pixelDelta=delta*weakSelf.timelinePixelsPerSecond;
                NSUInteger previousIndex=[weakSelf.clipIdentifiers indexOfObject:previousClipIdentifier];
                NSUInteger nextIndex=[weakSelf.clipIdentifiers indexOfObject:nextClipIdentifier];
                if(previousIndex==NSNotFound || nextIndex==NSNotFound || previousIndex>=weakSelf.clipWidths.count || nextIndex>=weakSelf.clipWidths.count) return;
                double nextPreviousDuration=previousSourceDuration+delta;
                double nextFollowingIn=nextSourceIn+delta;
                double nextFollowingDuration=nextSourceDuration-delta;
                CGFloat previousWidth=nextPreviousDuration*weakSelf.timelinePixelsPerSecond;
                CGFloat nextWidth=nextFollowingDuration*weakSelf.timelinePixelsPerSecond;
                weakSelf.clipSourceDurations[previousIndex]=@(nextPreviousDuration);
                weakSelf.clipWidths[previousIndex]=@(previousWidth);
                weakSelf.clipOffsets[i]=@(weakClip.initialX+pixelDelta);
                weakSelf.clipOffsets[nextIndex]=@(weakClip.initialX+pixelDelta+weakClip.initialWidth);
                weakSelf.clipSourceIns[nextIndex]=@(nextFollowingIn);
                weakSelf.clipSourceDurations[nextIndex]=@(nextFollowingDuration);
                weakSelf.clipWidths[nextIndex]=@(nextWidth);
                for(NSView *view in [weakClipLane.subviews copy]) {
                    if(![view isKindOfClass:[NFXClipView class]]) continue;
                    NFXClipView *neighbor=(NFXClipView *)view;
                    if([neighbor.clipIdentifier isEqual:previousClipIdentifier]) {
                        NSRect frame=neighbor.frame;
                        frame.size.width=previousWidth;
                        neighbor.frame=frame;
                    } else if([neighbor.clipIdentifier isEqual:nextClipIdentifier]) {
                        neighbor.frame=NSMakeRect(weakClip.initialX+pixelDelta+weakClip.initialWidth,3,nextWidth,132);
                    }
                }
                weakClip.frame=NSMakeRect(weakClip.initialX+pixelDelta,3,weakClip.initialWidth,132);
                weakSelf.projectStatus.stringValue=[NSString stringWithFormat:@"Slide edit • offset %+.2f sec",delta];
                return;
            }
            if(edge==-3) {
                if(!isfinite(weakSelf.timelinePixelsPerSecond) || weakSelf.timelinePixelsPerSecond<=0) return;
                double sourceTotal=CMTimeGetSeconds([AVURLAsset URLAssetWithURL:weakSelf.timelineItems[i] options:nil].duration);
                if(!isfinite(sourceTotal) || sourceTotal<=0) return;
                double minimumDelta=-initialSourceIn;
                double maximumDelta=sourceTotal-initialSourceIn-initialSourceDuration;
                if(maximumDelta<minimumDelta) return;
                double requestedDelta=dx/weakSelf.timelinePixelsPerSecond;
                double delta=MIN(maximumDelta,MAX(minimumDelta,requestedDelta));
                weakSelf.clipSourceIns[i]=@(initialSourceIn+delta);
                weakSelf.clipSourceDurations[i]=@(initialSourceDuration);
                weakClip.frame=NSMakeRect(weakClip.initialX,3,weakClip.initialWidth,132);
                weakSelf.projectStatus.stringValue=[NSString stringWithFormat:@"Slip edit • source offset %+.2f sec",delta];
                return;
            }
            if(edge==-2) {
                if(!previousClipIdentifier || !previousURL || !isfinite(weakSelf.timelinePixelsPerSecond) || weakSelf.timelinePixelsPerSecond<=0) return;
                double previousTotal=CMTimeGetSeconds([AVURLAsset URLAssetWithURL:previousURL options:nil].duration);
                if(!isfinite(previousTotal) || previousTotal<=0) return;
                double requestedDelta=(x-weakClip.initialX)/weakSelf.timelinePixelsPerSecond;
                double minimumDelta=MAX(-previousSourceDuration+0.05,-initialSourceIn);
                double maximumDelta=MIN(previousTotal-previousSourceIn-previousSourceDuration,initialSourceDuration-0.05);
                if(maximumDelta<minimumDelta) return;
                double delta=MIN(maximumDelta,MAX(minimumDelta,requestedDelta));
                CGFloat pixelDelta=delta*weakSelf.timelinePixelsPerSecond;
                NSUInteger previousIndex=[weakSelf.clipIdentifiers indexOfObject:previousClipIdentifier];
                if(previousIndex==NSNotFound || previousIndex>=weakSelf.clipWidths.count) return;
                double nextPreviousDuration=previousSourceDuration+delta;
                double nextCurrentIn=initialSourceIn+delta;
                double nextCurrentDuration=initialSourceDuration-delta;
                CGFloat previousWidth=nextPreviousDuration*weakSelf.timelinePixelsPerSecond;
                CGFloat currentWidth=nextCurrentDuration*weakSelf.timelinePixelsPerSecond;
                weakSelf.clipSourceDurations[previousIndex]=@(nextPreviousDuration);
                weakSelf.clipWidths[previousIndex]=@(previousWidth);
                weakSelf.clipSourceIns[i]=@(nextCurrentIn);
                weakSelf.clipSourceDurations[i]=@(nextCurrentDuration);
                weakSelf.clipOffsets[i]=@(weakClip.initialX+pixelDelta);
                weakSelf.clipWidths[i]=@(currentWidth);
                for(NSView *view in [weakClipLane.subviews copy]) {
                    if([view isKindOfClass:[NFXClipView class]] && [((NFXClipView *)view).clipIdentifier isEqual:previousClipIdentifier]) {
                        NSRect frame=view.frame;
                        frame.size.width=previousWidth;
                        view.frame=frame;
                        break;
                    }
                }
                weakClip.frame=NSMakeRect(weakClip.initialX+pixelDelta,3,currentWidth,132);
                return;
            }
            CGFloat threshold=8.0;
            CGFloat bestDistance=threshold;
            CGFloat snapAdjustment=0;
            BOOL didSnap=NO;
            CGFloat movingInitialX=weakClip.initialX;
            CGFloat currentRight=x+width;
            for(NSUInteger other=0;other<weakSelf.clipOffsets.count;other++) {
                if(other==i) continue;
                CGFloat targets[2]={
                    weakSelf.clipOffsets[other].doubleValue,
                    weakSelf.clipOffsets[other].doubleValue+weakSelf.clipWidths[other].doubleValue
                };
                for(NSUInteger targetIndex=0;targetIndex<2;targetIndex++) {
                    CGFloat target=targets[targetIndex];
                    CGFloat adjustment=0;
                    if(edge<0) adjustment=target-x;
                    else if(edge>0) adjustment=target-currentRight;
                    else {
                        CGFloat leftAdjustment=target-x;
                        CGFloat rightAdjustment=target-currentRight;
                        adjustment=fabs(leftAdjustment)<=fabs(rightAdjustment) ? leftAdjustment : rightAdjustment;
                    }
                    CGFloat distance=fabs(adjustment);
                    if(distance<bestDistance) { bestDistance=distance; snapAdjustment=adjustment; didSnap=YES; }
                }
            }
            if(isfinite(weakSelf.playheadX)) {
                CGFloat target=weakSelf.playheadX;
                CGFloat adjustment=0;
                if(edge<0) adjustment=target-x;
                else if(edge>0) adjustment=target-currentRight;
                else {
                    CGFloat leftAdjustment=target-x;
                    CGFloat rightAdjustment=target-currentRight;
                    adjustment=fabs(leftAdjustment)<=fabs(rightAdjustment) ? leftAdjustment : rightAdjustment;
                }
                CGFloat distance=fabs(adjustment);
                if(distance<bestDistance) { bestDistance=distance; snapAdjustment=adjustment; didSnap=YES; }
            }
            if(didSnap) {
                if(edge>0) width=MAX(12.0,width+snapAdjustment);
                else x=MAX(0.0,x+snapAdjustment);
                dx=x-movingInitialX;
            }
            if(edge==-1) {
                double delta=dx/weakSelf.timelinePixelsPerSecond;
                double oldDuration=weakSelf.clipSourceDurations[i].doubleValue;
                double nextIn=MAX(0,weakSelf.clipSourceIns[i].doubleValue+delta);
                double actualDelta=nextIn-weakSelf.clipSourceIns[i].doubleValue;
                weakSelf.clipSourceIns[i]=@(nextIn);
                double sourceTotal=CMTimeGetSeconds([AVURLAsset URLAssetWithURL:weakSelf.timelineItems[i] options:nil].duration);
                double available=MAX(0.05,sourceTotal-nextIn);
                weakSelf.clipSourceDurations[i]=@(MIN(available,MAX(0.05,oldDuration-actualDelta)));
                width=MAX(12,weakSelf.clipSourceDurations[i].doubleValue*weakSelf.timelinePixelsPerSecond);
            } else if(edge>0) {
                double sourceTotal=CMTimeGetSeconds([AVURLAsset URLAssetWithURL:weakSelf.timelineItems[i] options:nil].duration);
                double available=MAX(0.05,sourceTotal-weakSelf.clipSourceIns[i].doubleValue);
                double duration=MIN(available,MAX(0.05,width/weakSelf.timelinePixelsPerSecond));
                weakSelf.clipSourceDurations[i]=@(duration);
                width=duration*weakSelf.timelinePixelsPerSecond;
            }
            weakSelf.clipWidths[i]=@(width);
            weakClip.frame=NSMakeRect(x,3,width,132);
            if(edge!=1) weakSelf.clipOffsets[i]=@(x);
        };
        clip.onFinish=^{
            if(weakClip.didMove) {
                NSMutableArray<NSNumber *> *order=[NSMutableArray array];
                for(NSUInteger k=0;k<weakSelf.timelineItems.count;k++) [order addObject:@(k)];
                [order sortUsingComparator:^NSComparisonResult(NSNumber *a,NSNumber *b) { NSUInteger ai=a.unsignedIntegerValue,bi=b.unsignedIntegerValue; NSInteger at=weakSelf.clipTrackIndices[ai].integerValue,bt=weakSelf.clipTrackIndices[bi].integerValue; if(at!=bt) return at<bt?NSOrderedAscending:NSOrderedDescending; return [weakSelf.clipOffsets[ai] compare:weakSelf.clipOffsets[bi]]; }];
                NSMutableArray *items=[NSMutableArray array], *widths=[NSMutableArray array], *offsets=[NSMutableArray array], *ins=[NSMutableArray array], *durations=[NSMutableArray array], *identifiers=[NSMutableArray array], *tracks=[NSMutableArray array], *links=[NSMutableArray array]; NSUInteger newIndex=0;
                for(NSUInteger k=0;k<order.count;k++) { NSUInteger old=order[k].unsignedIntegerValue; if(old==(NSUInteger)i) newIndex=k; [items addObject:weakSelf.timelineItems[old]]; [widths addObject:weakSelf.clipWidths[old]]; [offsets addObject:weakSelf.clipOffsets[old]]; [ins addObject:weakSelf.clipSourceIns[old]]; [durations addObject:weakSelf.clipSourceDurations[old]]; [identifiers addObject:weakSelf.clipIdentifiers[old]]; [tracks addObject:weakSelf.clipTrackIndices[old]]; [links addObject:weakSelf.clipLinkedIdentifiers[old]]; }
                weakSelf.timelineItems=items; weakSelf.clipWidths=widths; weakSelf.clipOffsets=offsets; weakSelf.clipSourceIns=ins; weakSelf.clipSourceDurations=durations; weakSelf.clipIdentifiers=identifiers; weakSelf.clipTrackIndices=tracks; weakSelf.clipLinkedIdentifiers=links;
                weakSelf.selectedTimelineClipID=clipIdentifier;
                weakSelf.selectedClip=[@{@"url":url,@"id":clipIdentifier,@"index":@(newIndex)} mutableCopy];
                if(![weakSelf commitTimelineArraysToEngine:NO]) {
                    weakSelf.projectStatus.stringValue=@"Could not commit this timeline edit.";
                    NFXLog(@"TIMELINE_MODEL_COMMIT_FAILED operation=move_or_trim");
                }
            } else { weakSelf.selectedTimelineClipID=clipIdentifier; weakSelf.selectedClip=[@{@"url":url,@"id":clipIdentifier,@"index":@(i)} mutableCopy]; }
            [weakSelf normalizeMagneticStoryline];
            if(weakClip.trimEdge==-2) weakSelf.projectStatus.stringValue=@"Roll edit adjusted the cut without changing sequence duration";
            else if(weakClip.trimEdge==-3) weakSelf.projectStatus.stringValue=@"Slip edit changed the source range without moving or resizing the clip";
            else if(weakClip.trimEdge==-4) weakSelf.projectStatus.stringValue=@"Slide edit moved the clip without changing sequence duration";
        };
        clip.wantsLayer=YES;
        clip.layer.cornerRadius=3;
        BOOL audioOnly=NFXIsAudioTrack(self.clipTrackIndices[i].integerValue);
        clip.audioOnlyDisplay=audioOnly;
        clip.displayTitle=audioOnly ? [@"♪  " stringByAppendingString:url.lastPathComponent] : url.lastPathComponent;
        clip.toolTip=@"Drag the body to move • drag an edge to trim • Shift-drag the body to slip • Option-drag the body to slide • Option-drag the left edge to roll";
        clip.selected=[self.selectedTimelineClipID isEqual:self.clipIdentifiers[i]];
        if(audioOnly) [clip setAudioWaveformURL:url sourceIn:self.clipSourceIns[i].doubleValue duration:self.clipSourceDurations[i].doubleValue];
        else [clip setThumbnailURL:url sourceIn:self.clipSourceIns[i].doubleValue duration:self.clipSourceDurations[i].doubleValue];
        [clipParent addSubview:clip];
    }
    self.clipList.frame=NSMakeRect(0,0,contentWidth,contentHeight);
    if(!self.playheadView) {
        self.playheadView=[[NFXPlayheadView alloc] initWithFrame:NSMakeRect(0,0,contentWidth,contentHeight)];
        self.playheadView.onScrub=^(CGFloat x) { [weakSelf seekTimelineToX:x-124.0]; };
    } else self.playheadView.frame=NSMakeRect(0,0,contentWidth,contentHeight);
    ((NFXDropView *)self.clipList).timelineZoomHandler=^(CGFloat magnification,NSPoint point) { [weakSelf zoomTimelineByFactor:exp(magnification)]; };
    ((NFXDropView *)self.clipList).timelineScrubHandler=nil;
    self.playheadView.playheadX=124.0+self.playheadX;
    [self.clipList addSubview:self.playheadView positioned:NSWindowAbove relativeTo:nil];
    ((NFXDropView *)self.clipList).dropLocationHandler=^(NSArray<NSURL *> *urls,NSPoint point) {
        [weakSelf insertDroppedURLs:urls atPoint:point];
    };
}


- (void)zoomOutTimeline:(id)sender { (void)sender; [self zoomTimelineByFactor:0.8]; }
- (void)zoomInTimeline:(id)sender { (void)sender; [self zoomTimelineByFactor:1.25]; }
- (void)zoomTimelineByFactor:(CGFloat)factor {
    if(!isfinite(factor) || factor<=0 || !self.timelineScrollView) return;
    CGFloat oldScale=self.timelinePixelsPerSecond;
    CGFloat newScale=MIN(240.0,MAX(12.0,oldScale*factor));
    if(fabs(newScale-oldScale)<0.01) return;

    NSClipView *clipView=self.timelineScrollView.contentView;
    CGFloat oldOrigin=clipView.bounds.origin.x;
    CGFloat viewportWidth=clipView.bounds.size.width;
    // Keep the middle of the visible timeline fixed while zooming. This avoids
    // jumping to an empty part of the document or losing the visible clips.
    CGFloat anchorInViewport=viewportWidth*0.5;
    CGFloat anchorInDocument=oldOrigin+anchorInViewport;
    CGFloat ratio=newScale/oldScale;

    self.timelinePixelsPerSecond=newScale;
    for(NSUInteger i=0;i<self.timelineItems.count;i++) {
        double duration=self.clipSourceDurations[i].doubleValue;
        self.clipWidths[i]=@(MAX(12.0,duration*newScale));
    }
    self.playheadX*=ratio;
    [self normalizeMagneticStoryline];
    [self.clipList layoutSubtreeIfNeeded];
    [self.timelineScrollView layoutSubtreeIfNeeded];

    CGFloat desiredOrigin=anchorInDocument*ratio-anchorInViewport;
    CGFloat documentWidth=self.clipList.frame.size.width;
    CGFloat maximumOrigin=MAX(0,documentWidth-viewportWidth);
    desiredOrigin=MIN(maximumOrigin,MAX(0,desiredOrigin));
    [clipView scrollToPoint:NSMakePoint(desiredOrigin,clipView.bounds.origin.y)];
    [self.timelineScrollView reflectScrolledClipView:clipView];

    NSTextField *readout=(NSTextField *)[self.timeline viewWithTag:902];
    readout.stringValue=[NSString stringWithFormat:@"%.0f%%",newScale/48.0*100.0];
}
- (void)seekTimelineToX:(CGFloat)x {
    if(!isfinite(x)) return;
    x=MAX(0,x);
    self.playheadX=x;
    self.playheadView.playheadX=x;
    [self.playheadView setNeedsDisplay:YES];
    if(self.timelineItems.count==0) return;
    NSUInteger index=NSNotFound;
    double sourceTime=0;
    for(NSUInteger i=0;i<self.timelineItems.count;i++) {
        double start=self.clipOffsets[i].doubleValue;
        double width=self.clipWidths[i].doubleValue;
        if(x>=start && x<=start+width) {
            index=i;
            sourceTime=self.clipSourceIns[i].doubleValue+(x-start)/MAX(1.0,self.timelinePixelsPerSecond);
            break;
        }
    }
    if(index==NSNotFound) {
        if(x<self.clipOffsets.firstObject.doubleValue) index=0;
        else index=self.timelineItems.count-1;
        sourceTime=self.clipSourceIns[index].doubleValue;
    }
    NSURL *url=self.timelineItems[index];
    if(!self.player || ![self.previewURL isEqual:url] || !self.player.currentItem) {
        [self removeSequenceTimeObserver];
        self.previewURL=url;
        self.player=[AVPlayer playerWithURL:url];
        self.playerView.player=self.player;
        [self beginPreviewTimeObservationForURL:url];
    }
    [self.player pause];
    [self.player seekToTime:CMTimeMakeWithSeconds(MAX(0,sourceTime),600)
            toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Playhead • %@ • %.2f sec",url.lastPathComponent,sourceTime];
}

- (void)selectTimelineClip:(NSButton *)sender { if(sender.tag>=0 && sender.tag<(NSInteger)self.timelineItems.count) { self.selectedTimelineClipID=self.clipIdentifiers[sender.tag]; self.selectedClip=[@{@"url":self.timelineItems[sender.tag],@"id":self.selectedTimelineClipID,@"index":@(sender.tag)} mutableCopy]; self.projectStatus.stringValue=[self.timelineItems[sender.tag] lastPathComponent]; } }

- (void)playSequence:(id)sender {
    (void)sender;
    if(self.timelineItems.count==0){ NSBeep(); return; }
    NSArray<NSURL *> *sources=[self.timelineItems copy];
    NSArray<NSNumber *> *starts=[self.clipOffsets copy];
    NSArray<NSNumber *> *widths=[self.clipWidths copy];
    NSArray<NSNumber *> *sourceIns=[self.clipSourceIns copy];
    NSArray<NSNumber *> *sourceDurations=[self.clipSourceDurations copy];
    NSArray<NSNumber *> *trackIndices=[self.clipTrackIndices copy];
    NSArray<NSNumber *> *linkedIdentifiers=[self.clipLinkedIdentifiers copy];
    NSArray<NSNumber *> *clipIdentifiers=[self.clipIdentifiers copy];
    NSString *fps=self.frameRatePopup.titleOfSelectedItem ?: @"30";
    int32_t n=30,d=1;
    if([fps isEqualToString:@"23.976"]){n=24000;d=1001;}
    else if([fps isEqualToString:@"29.97"]){n=30000;d=1001;}
    else if([fps isEqualToString:@"59.94"]){n=60000;d=1001;}
    else n=(int32_t)llround(fps.doubleValue);
    self.projectStatus.stringValue=@"Preparing edited timeline…";
    NSMutableArray<AVURLAsset *> *assets=[NSMutableArray array];
    for(NSURL *url in sources) [assets addObject:[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}]];
    dispatch_group_t group=dispatch_group_create();
    for(AVURLAsset *asset in assets){dispatch_group_enter(group);[asset loadValuesAsynchronouslyForKeys:@[@"tracks",@"duration"] completionHandler:^{dispatch_group_leave(group);}];}
    dispatch_group_notify(group,dispatch_get_main_queue(),^{
        for(AVURLAsset *asset in assets) {
            NSError *loadError=nil;
            AVKeyValueStatus tracksStatus=[asset statusOfValueForKey:@"tracks" error:&loadError];
            if(tracksStatus!=AVKeyValueStatusLoaded) {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not read timeline media %@: %@",asset.URL.lastPathComponent,loadError.localizedDescription ?: @"AVFoundation did not load its tracks."];
                return;
            }
            AVKeyValueStatus durationStatus=[asset statusOfValueForKey:@"duration" error:&loadError];
            if(durationStatus!=AVKeyValueStatusLoaded) {
                self.projectStatus.stringValue=[NSString stringWithFormat:@"Could not read timeline media %@: %@",asset.URL.lastPathComponent,loadError.localizedDescription ?: @"AVFoundation did not load its duration."];
                return;
            }
        }
        AVMutableComposition *composition=[AVMutableComposition composition];
        NSMutableArray<AVMutableCompositionTrack *> *videoTracks=[NSMutableArray array];
        NSMutableArray<NSNumber *> *videoLaneIndices=[NSMutableArray array];
        NSMutableArray<NSNumber *> *videoStartSeconds=[NSMutableArray array];
        NSMutableArray<NSNumber *> *videoEndSeconds=[NSMutableArray array];
        NSMutableArray<NSValue *> *videoTransforms=[NSMutableArray array];
        NSMutableArray<AVAudioMixInputParameters *> *audioMixParameters=[NSMutableArray array];
        CGSize render=CGSizeMake(1920,1080);
        BOOL hasVideo=NO;
        for(NSUInteger i=0;i<assets.count;i++){
            AVURLAsset *asset=assets[i];
            AVAssetTrack *v=[[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
            AVAssetTrack *a=[[asset tracksWithMediaType:AVMediaTypeAudio] firstObject];
            double srcIn=sourceIns[i].doubleValue;
            double dur=MIN(sourceDurations[i].doubleValue,MAX(0.0,CMTimeGetSeconds(asset.duration)-srcIn));
            if(!isfinite(dur)||dur<=0.02) continue;
            CMTime sourceStart=CMTimeMakeWithSeconds(srcIn,600);
            CMTime sourceDuration=CMTimeMakeWithSeconds(dur,600);
            CMTime timelineStart=CMTimeMakeWithSeconds(starts[i].doubleValue/self.timelinePixelsPerSecond,600);
            NSError *error=nil;
            NSInteger route=i<trackIndices.count ? trackIndices[i].integerValue : 0;
            if(!NFXIsAudioTrack(route) && v){
                if(!hasVideo && v.naturalSize.width>0 && v.naturalSize.height>0){render=CGSizeMake(fabs(v.naturalSize.width),fabs(v.naturalSize.height));hasVideo=YES;}
                AVMutableCompositionTrack *video=[composition addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
                if([video insertTimeRange:CMTimeRangeMake(sourceStart,sourceDuration) ofTrack:v atTime:timelineStart error:&error]) {
                    [videoTracks addObject:video];
                    [videoLaneIndices addObject:@(route)];
                    double start=CMTimeGetSeconds(timelineStart);
                    [videoStartSeconds addObject:@(start)];
                    [videoEndSeconds addObject:@(start+dur)];
                    CGAffineTransform sourceTransform=v.preferredTransform;
                    [videoTransforms addObject:[NSValue value:&sourceTransform withObjCType:@encode(CGAffineTransform)]];
                } else if(error) NSLog(@"Video insert failed for %@: %@",sources[i],error);
            }
            BOOL audioDetached=NO;
            if(!NFXIsAudioTrack(route) && i<clipIdentifiers.count) for(NSUInteger j=0;j<linkedIdentifiers.count;j++) if(NFXIsAudioTrack(trackIndices[j].integerValue) && linkedIdentifiers[j].unsignedLongLongValue==clipIdentifiers[i].unsignedLongLongValue) { audioDetached=YES; break; }
            if(a && (NFXIsAudioTrack(route) || !audioDetached)){
                NSInteger audioRoute=NFXIsAudioTrack(route) ? route : NFXAudioTrackIndex(0);
                AVMutableCompositionTrack *audio=[composition addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
                NSError *audioError=nil;
                if([audio insertTimeRange:CMTimeRangeMake(sourceStart,sourceDuration) ofTrack:a atTime:timelineStart error:&audioError]) {
                    AVMutableAudioMixInputParameters *parameters=[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:audio];
                    NSNumber *volume=self.audioTrackVolumes[@(audioRoute)];
                    [parameters setVolume:volume ? volume.doubleValue : 0.82 atTime:kCMTimeZero];
                    [audioMixParameters addObject:parameters];
                }
                if(audioError) NSLog(@"Audio insert failed for %@: %@",sources[i],audioError);
            }
        }
        CMTime total=CMTimeMakeWithSeconds(0,600);
        for(NSUInteger i=0;i<starts.count;i++){
            double end=(starts[i].doubleValue+widths[i].doubleValue)/self.timelinePixelsPerSecond;
            CMTime t=CMTimeMakeWithSeconds(end,600); if(CMTimeCompare(t,total)>0) total=t;
        }
        if(CMTimeCompare(total,kCMTimeZero)<=0){self.projectStatus.stringValue=@"No playable clips in timeline";NSBeep();return;}
        hasVideo=videoTracks.count>0;
        hasVideo=videoTracks.count>0;
        AVMutableVideoComposition *vc=[AVMutableVideoComposition videoComposition];
        vc.renderSize=render; vc.frameDuration=CMTimeMake(d,n);
        if(videoTracks.count) vc.instructions=NFXBuildVideoInstructions(videoTracks,videoLaneIndices,videoStartSeconds,videoEndSeconds,videoTransforms,total);
        AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:composition];
        if(audioMixParameters.count) { AVMutableAudioMix *mix=[AVMutableAudioMix audioMix]; mix.inputParameters=audioMixParameters; item.audioMix=mix; }
        if(hasVideo)item.videoComposition=vc;
        [self removeSequenceTimeObserver];
        self.player=[AVPlayer playerWithPlayerItem:item]; self.previewURL=nil; self.playerView.player=self.player; self.playerView.hidden=NO;
        [self beginSequenceTimeObservation];
        self.mixerVisible=NO; [self.mixerView removeFromSuperview]; self.mixerButton.title=@"AUDIO MIXER";
        [self.player play];
        self.projectStatus.stringValue=[NSString stringWithFormat:@"Playing edited timeline • %@ fps • %lu clips",fps,(unsigned long)sources.count];
    });
}

- (void)exportTimeline:(id)sender {
    (void)sender;
    if(self.timelineItems.count==0) { self.projectStatus.stringValue=@"Add clips to the timeline before exporting."; NSBeep(); return; }
    NSAlert *settingsAlert=[[NSAlert alloc] init];
    settingsAlert.messageText=@"Export Settings";
    settingsAlert.informativeText=@"Choose an output container and maximum render resolution.";
    settingsAlert.alertStyle=NSAlertStyleInformational;
    [settingsAlert addButtonWithTitle:@"Continue"];
    [settingsAlert addButtonWithTitle:@"Cancel"];
    NSView *settingsView=[[NSView alloc] initWithFrame:NSMakeRect(0,0,300,82)];
    NSTextField *formatLabel=[NSTextField labelWithString:@"Format"];
    formatLabel.frame=NSMakeRect(0,54,90,20);
    NSPopUpButton *formatPopup=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(112,50,188,26) pullsDown:NO];
    [formatPopup addItemsWithTitles:@[@"QuickTime MOV",@"MPEG-4"]];
    NSTextField *resolutionLabel=[NSTextField labelWithString:@"Resolution"];
    resolutionLabel.frame=NSMakeRect(0,16,90,20);
    NSPopUpButton *resolutionPopup=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(112,12,188,26) pullsDown:NO];
    [resolutionPopup addItemsWithTitles:@[@"Source / Best Available",@"1920 × 1080",@"1280 × 720",@"854 × 480 (480p)",@"640 × 360 (360p)"]];
    [settingsView addSubview:formatLabel];
    [settingsView addSubview:formatPopup];
    [settingsView addSubview:resolutionLabel];
    [settingsView addSubview:resolutionPopup];
    settingsAlert.accessoryView=settingsView;
    if([settingsAlert runModal]!=NSAlertFirstButtonReturn) return;
    BOOL useMP4=(formatPopup.indexOfSelectedItem==1);
    NSString *exportPreset=AVAssetExportPresetHighestQuality;
    if(resolutionPopup.indexOfSelectedItem==1) exportPreset=AVAssetExportPreset1920x1080;
    else if(resolutionPopup.indexOfSelectedItem==2) exportPreset=AVAssetExportPreset1280x720;
    else if(resolutionPopup.indexOfSelectedItem==3) exportPreset=AVAssetExportPreset640x480;
    else if(resolutionPopup.indexOfSelectedItem==4) exportPreset=AVAssetExportPresetLowQuality;
    NSString *fileExtension=useMP4?@"mp4":@"mov";
    AVFileType outputType=useMP4?AVFileTypeMPEG4:AVFileTypeQuickTimeMovie;

    NSSavePanel *panel=[NSSavePanel savePanel];
    panel.title=@"Export NOCTURNE Video";
    panel.nameFieldStringValue=[@"NOCTURNE-Export" stringByAppendingPathExtension:fileExtension];
    panel.allowedFileTypes=@[fileExtension];
    panel.canCreateDirectories=YES;
    if([panel runModal]!=NSModalResponseOK || !panel.URL) return;
    NSURL *outputURL=panel.URL;
    if(![[outputURL.pathExtension lowercaseString] isEqualToString:fileExtension]) outputURL=[outputURL URLByAppendingPathExtension:fileExtension];
    if([[NSFileManager defaultManager] fileExistsAtPath:outputURL.path]) [[NSFileManager defaultManager] removeItemAtURL:outputURL error:nil];

    NSArray<NSURL *> *sources=[self.timelineItems copy];
    NSArray<NSNumber *> *sourceIns=[self.clipSourceIns copy];
    NSArray<NSNumber *> *sourceDurations=[self.clipSourceDurations copy];
    NSArray<NSNumber *> *trackIndices=[self.clipTrackIndices copy];
    NSArray<NSNumber *> *linkedIdentifiers=[self.clipLinkedIdentifiers copy];
    NSArray<NSNumber *> *clipIdentifiers=[self.clipIdentifiers copy];
    NSArray<NSNumber *> *starts=[self.clipOffsets copy];
    NSArray<NSNumber *> *widths=[self.clipWidths copy];
    CGFloat scale=self.timelinePixelsPerSecond;
    NSString *fps=self.frameRatePopup.titleOfSelectedItem ?: @"30";
    int32_t n=30,d=1;
    if([fps isEqualToString:@"23.976"]){n=24000;d=1001;}
    else if([fps isEqualToString:@"29.97"]){n=30000;d=1001;}
    else if([fps isEqualToString:@"59.94"]){n=60000;d=1001;}
    else n=(int32_t)llround(fps.doubleValue);
    self.projectStatus.stringValue=@"Preparing export…";
    NSMutableArray<AVURLAsset *> *assets=[NSMutableArray array];
    for(NSURL *url in sources) [assets addObject:[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}]];
    dispatch_group_t group=dispatch_group_create();
    for(AVURLAsset *asset in assets) {
        dispatch_group_enter(group);
        [asset loadValuesAsynchronouslyForKeys:@[@"tracks",@"duration"] completionHandler:^{ dispatch_group_leave(group); }];
    }
    dispatch_group_notify(group,dispatch_get_main_queue(),^{
        AVMutableComposition *composition=[AVMutableComposition composition];
        NSMutableArray<AVMutableCompositionTrack *> *videoTracks=[NSMutableArray array];
        NSMutableArray<NSNumber *> *videoLaneIndices=[NSMutableArray array];
        NSMutableArray<NSNumber *> *videoStartSeconds=[NSMutableArray array];
        NSMutableArray<NSNumber *> *videoEndSeconds=[NSMutableArray array];
        NSMutableArray<NSValue *> *videoTransforms=[NSMutableArray array];
        NSMutableArray<AVAudioMixInputParameters *> *audioMixParameters=[NSMutableArray array];
        CGSize render=CGSizeMake(1920,1080); BOOL hasVideo=NO; NSError *insertError=nil;
        for(NSUInteger i=0;i<assets.count;i++) {
            AVURLAsset *asset=assets[i];
            AVAssetTrack *v=[[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
            AVAssetTrack *a=[[asset tracksWithMediaType:AVMediaTypeAudio] firstObject];
            double sourceIn=sourceIns[i].doubleValue;
            double sourceDuration=MIN(sourceDurations[i].doubleValue,MAX(0.0,CMTimeGetSeconds(asset.duration)-sourceIn));
            if(!isfinite(sourceDuration)||sourceDuration<=0.02) continue;
            CMTimeRange range=CMTimeRangeMake(CMTimeMakeWithSeconds(sourceIn,600),CMTimeMakeWithSeconds(sourceDuration,600));
            CMTime at=CMTimeMakeWithSeconds(starts[i].doubleValue/scale,600);
            NSInteger route=i<trackIndices.count ? trackIndices[i].integerValue : 0;
            if(!NFXIsAudioTrack(route) && v) {
                if(!hasVideo && v.naturalSize.width>0 && v.naturalSize.height>0) { render=CGSizeMake(fabs(v.naturalSize.width),fabs(v.naturalSize.height)); hasVideo=YES; }
                AVMutableCompositionTrack *video=[composition addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
                if(![video insertTimeRange:range ofTrack:v atTime:at error:&insertError]) break;
                [videoTracks addObject:video];
                [videoLaneIndices addObject:@(route)];
                double start=CMTimeGetSeconds(at);
                [videoStartSeconds addObject:@(start)];
                [videoEndSeconds addObject:@(start+sourceDuration)];
                CGAffineTransform sourceTransform=v.preferredTransform;
                [videoTransforms addObject:[NSValue value:&sourceTransform withObjCType:@encode(CGAffineTransform)]];
            }
            BOOL audioDetached=NO;
            if(!NFXIsAudioTrack(route) && i<clipIdentifiers.count) for(NSUInteger j=0;j<linkedIdentifiers.count;j++) if(NFXIsAudioTrack(trackIndices[j].integerValue) && linkedIdentifiers[j].unsignedLongLongValue==clipIdentifiers[i].unsignedLongLongValue) { audioDetached=YES; break; }
            if(a && (NFXIsAudioTrack(route) || !audioDetached)) {
                NSInteger audioRoute=NFXIsAudioTrack(route) ? route : NFXAudioTrackIndex(0);
                AVMutableCompositionTrack *audio=[composition addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
                NSError *audioError=nil;
                if([audio insertTimeRange:range ofTrack:a atTime:at error:&audioError]) {
                    AVMutableAudioMixInputParameters *parameters=[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:audio];
                    NSNumber *volume=self.audioTrackVolumes[@(audioRoute)];
                    [parameters setVolume:volume ? volume.doubleValue : 0.82 atTime:kCMTimeZero];
                    [audioMixParameters addObject:parameters];
                } else if(!insertError) insertError=audioError;
            }
        }
        if(insertError) { self.projectStatus.stringValue=[NSString stringWithFormat:@"Export assembly failed: %@",insertError.localizedDescription]; NSBeep(); return; }
        hasVideo=videoTracks.count>0;
        CMTime total=kCMTimeZero;
        for(NSUInteger i=0;i<starts.count;i++) { CMTime end=CMTimeMakeWithSeconds((starts[i].doubleValue+widths[i].doubleValue)/scale,600); if(CMTimeCompare(end,total)>0) total=end; }
        if(CMTimeCompare(total,kCMTimeZero)<=0) { self.projectStatus.stringValue=@"Nothing to export."; return; }
        AVMutableVideoComposition *vc=[AVMutableVideoComposition videoComposition];
        vc.renderSize=render; vc.frameDuration=CMTimeMake(d,n);
        if(videoTracks.count) vc.instructions=NFXBuildVideoInstructions(videoTracks,videoLaneIndices,videoStartSeconds,videoEndSeconds,videoTransforms,total);
        AVAssetExportSession *exporter=[[AVAssetExportSession alloc] initWithAsset:composition presetName:exportPreset];
        if(!exporter) { self.projectStatus.stringValue=@"This timeline cannot be exported with the selected media."; NSBeep(); return; }
        if(![exporter.supportedFileTypes containsObject:outputType]) {
            self.projectStatus.stringValue=[NSString stringWithFormat:@"%@ is not supported for this timeline and resolution.",useMP4?@"MPEG-4":@"QuickTime MOV"];
            NSBeep();
            return;
        }
        exporter.outputURL=outputURL; exporter.outputFileType=outputType; exporter.shouldOptimizeForNetworkUse=YES;
        if(hasVideo) exporter.videoComposition=vc;
        if(audioMixParameters.count) { AVMutableAudioMix *mix=[AVMutableAudioMix audioMix]; mix.inputParameters=audioMixParameters; exporter.audioMix=mix; }
        self.projectStatus.stringValue=@"Exporting movie…";
        [exporter exportAsynchronouslyWithCompletionHandler:^{
            dispatch_async(dispatch_get_main_queue(),^{
                if(exporter.status==AVAssetExportSessionStatusCompleted) self.projectStatus.stringValue=[NSString stringWithFormat:@"Export complete: %@",outputURL.lastPathComponent];
                else self.projectStatus.stringValue=[NSString stringWithFormat:@"Export failed: %@",exporter.error.localizedDescription ?: @"Unknown error"];
            });
        }];
    });
}

- (void)openDiagnosticLog:(id)sender {
    (void)sender;
    NFXLog(@"DIAGNOSTIC_LOG_OPENED");
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:NFXDiagnosticLogPath()]];
}

- (void)removeSequenceTimeObserver {
    AVPlayer *observedPlayer=self.sequenceObserverPlayer;
    id token=self.sequenceTimeObserver;
    if(observedPlayer && token) [observedPlayer removeTimeObserver:token];
    self.sequenceTimeObserver=nil;
    self.sequenceObserverPlayer=nil;
}
- (void)updateTimelinePlayheadAtX:(CGFloat)x {
    if(!isfinite(x) || !self.playheadView) return;
    self.playheadX=MAX(0.0,x);
    self.playheadView.playheadX=self.playheadX;
    [self.playheadView setNeedsDisplay:YES];
    if(!self.timelineScrollView || !self.clipList) return;
    NSClipView *clipView=self.timelineScrollView.contentView;
    NSRect visible=clipView.documentVisibleRect;
    CGFloat documentX=124.0+self.playheadX;
    CGFloat nextOrigin=clipView.bounds.origin.x;
    if(documentX>NSMaxX(visible)-72.0) nextOrigin=documentX-visible.size.width*0.75;
    else if(documentX<NSMinX(visible)+24.0) nextOrigin=documentX-24.0;
    CGFloat maximumOrigin=MAX(0.0,self.clipList.frame.size.width-visible.size.width);
    nextOrigin=MIN(maximumOrigin,MAX(0.0,nextOrigin));
    if(fabs(nextOrigin-clipView.bounds.origin.x)>1.0) {
        [clipView scrollToPoint:NSMakePoint(nextOrigin,clipView.bounds.origin.y)];
        [self.timelineScrollView reflectScrolledClipView:clipView];
    }
}
- (void)beginPreviewTimeObservationForURL:(NSURL *)url {
    [self removeSequenceTimeObserver];
    AVPlayer *player=self.player;
    if(!player || !url) return;
    __weak typeof(self) weakSelf=self;
    __weak AVPlayer *weakPlayer=player;
    self.sequenceObserverPlayer=player;
    NFXLog(@"PLAYHEAD_FOLLOW_OBSERVER_ATTACHED mode=preview");
    __block double lastLoggedPreviewTime=-1.0;
    self.sequenceTimeObserver=[player addPeriodicTimeObserverForInterval:CMTimeMake(1,10)
                                                                    queue:dispatch_get_main_queue()
                                                               usingBlock:^(CMTime time) {
        EditorAppDelegate *editor=weakSelf;
        if(!editor || weakPlayer!=editor.player) return;
        double sourceTime=CMTimeGetSeconds(time);
        if(!isfinite(sourceTime) || sourceTime<0) return;
        for(NSUInteger i=0;i<editor.timelineItems.count;i++) {
            if(![editor.timelineItems[i] isEqual:url]) continue;
            double sourceIn=editor.clipSourceIns[i].doubleValue;
            double duration=editor.clipSourceDurations[i].doubleValue;
            if(sourceTime+0.01<sourceIn || sourceTime>sourceIn+duration+0.05) continue;
            CGFloat x=editor.clipOffsets[i].doubleValue+(sourceTime-sourceIn)*editor.timelinePixelsPerSecond;
            [editor updateTimelinePlayheadAtX:x];
            if(lastLoggedPreviewTime<0 || sourceTime-lastLoggedPreviewTime>=2.0) { NFXLog(@"PLAYHEAD_FOLLOW_TICK mode=preview source_time=%.2f timeline_x=%.1f",sourceTime,x); lastLoggedPreviewTime=sourceTime; }
            return;
        }
    }];
}
- (void)beginSequenceTimeObservation {
    [self removeSequenceTimeObserver];
    AVPlayer *player=self.player;
    if(!player) return;
    __weak typeof(self) weakSelf=self;
    __weak AVPlayer *weakPlayer=player;
    self.sequenceObserverPlayer=player;
    NFXLog(@"PLAYHEAD_FOLLOW_OBSERVER_ATTACHED mode=sequence");
    __block double lastLoggedSequenceTime=-1.0;
    self.sequenceTimeObserver=[player addPeriodicTimeObserverForInterval:CMTimeMake(1,10)
                                                                    queue:dispatch_get_main_queue()
                                                               usingBlock:^(CMTime time) {
        EditorAppDelegate *editor=weakSelf;
        if(!editor || weakPlayer!=editor.player) return;
        double seconds=CMTimeGetSeconds(time);
        if(!isfinite(seconds) || seconds<0 || !editor.playheadView) return;
        CGFloat x=4.0+seconds*editor.timelinePixelsPerSecond;
        [editor updateTimelinePlayheadAtX:x];
        if(lastLoggedSequenceTime<0 || seconds-lastLoggedSequenceTime>=2.0) { NFXLog(@"PLAYHEAD_FOLLOW_TICK mode=sequence seconds=%.2f timeline_x=%.1f",seconds,x); lastLoggedSequenceTime=seconds; }
    }];
}

- (void)togglePlayback:(id)sender { (void)sender; if(self.player.rate>0) [self.player pause]; else [self.player play]; }

- (void)showEditor:(id)sender {
    (void)sender;
    self.mixerVisible = NO;
    [self.mixerView removeFromSuperview];
    self.playerView.hidden = NO;
    self.mixerButton.title = @"AUDIO MIXER";
}

- (void)toggleMixer:(id)sender {
    (void)sender;
    if (self.mixerVisible) { [self showEditor:nil]; return; }
    self.mixerVisible = YES;
    self.playerView.hidden = YES;
    self.mixerView = [[AudioMixerView alloc] initWithFrame:self.workspace.bounds];
    self.mixerView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.mixerView.audioTracks=[self audioMixerTrackDescriptors];
    __weak typeof(self) weakSelf=self;
    self.mixerView.onTrackVolumeChanged=^(NSInteger track,CGFloat volume) { weakSelf.audioTrackVolumes[@(track)]=@(volume); weakSelf.projectStatus.stringValue=[NSString stringWithFormat:@"%@ fader set to %.1f dB; applies to the next playback or export.",NFXTrackName(track),volume>0 ? 20.0*log10(volume) : -INFINITY]; };
    self.mixerView.onTrackPanChanged=^(NSInteger track,CGFloat pan) { weakSelf.audioTrackPans[@(track)]=@(pan); };
    [self.workspace addSubview:self.mixerView];
    self.mixerButton.title = @"BACK TO EDIT";
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    [self removeSequenceTimeObserver];
    return YES;
}
@end
