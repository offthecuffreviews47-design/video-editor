#import "EditorAppDelegate.h"
#import "AudioMixerView.h"
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <math.h>

@interface NFXDropView : NSView
@property(nonatomic,copy) void (^dropHandler)(NSArray<NSURL *> *);
@end
@implementation NFXDropView
- (instancetype)initWithFrame:(NSRect)r { if ((self=[super initWithFrame:r])) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]]; return self; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)s { return NSDragOperationCopy; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)s { NSArray *u=[s.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}]; if(u.count && self.dropHandler) self.dropHandler(u); return u.count>0; }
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


@interface NFXClipView : NSView
@property(nonatomic,copy) void (^dropHandler)(NSArray<NSURL *> *);
@property(nonatomic,copy) void (^onSelect)(void);
@property(nonatomic,copy) void (^onChange)(CGFloat,CGFloat,CGFloat,NSInteger);
@property(nonatomic,copy) void (^onFinish)(void);
@property(nonatomic) CGFloat downX,initialX,initialWidth;
@property(nonatomic) BOOL trim;
@property(nonatomic) NSInteger trimEdge;
@end
@implementation NFXClipView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { (void)sender; return NSDragOperationCopy; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if (urls.count && self.dropHandler) self.dropHandler(urls);
    return urls.count > 0;
}
- (void)drawRect:(NSRect)r { (void)r; [[NSColor colorWithCalibratedRed:.30 green:.23 blue:.45 alpha:1] setFill]; [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:4 yRadius:4] fill]; }
- (NSView *)hitTest:(NSPoint)p { return NSPointInRect(p,self.bounds) ? self : nil; }
- (void)mouseDown:(NSEvent *)e {
    if(self.onSelect)self.onSelect();
    self.downX=e.locationInWindow.x;
    self.initialX=self.frame.origin.x;
    self.initialWidth=self.frame.size.width;
    CGFloat local=[self convertPoint:e.locationInWindow fromView:nil].x;
    self.trimEdge = local < 10 ? -1 : ((self.initialWidth-local) < 10 ? 1 : 0);
    self.trim = self.trimEdge != 0;
}
- (void)mouseDragged:(NSEvent *)e {
    CGFloat dx=e.locationInWindow.x-self.downX;
    CGFloat x=self.initialX, w=self.initialWidth;
    if(self.trimEdge < 0) { x=MAX(0,self.initialX+dx); w=MAX(12,self.initialWidth-dx); }
    else if(self.trimEdge > 0) { w=MAX(12,self.initialWidth+dx); }
    else { x=MAX(0,self.initialX+dx); }
    if(self.onChange)self.onChange(x,w,dx,self.trimEdge);
}
- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if(self.onFinish) self.onFinish();
}
@end

@interface EditorAppDelegate ()
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSView *rootView;
@property(nonatomic, strong) NSView *workspace;
@property(nonatomic, strong) NSView *browser;
@property(nonatomic, strong) NSView *timeline;
@property(nonatomic, strong) NSView *timelineTracks;
@property(nonatomic, strong) NSScrollView *timelineScrollView;
@property(nonatomic, strong) AVPlayerView *playerView;
@property(nonatomic, strong) AVPlayer *player;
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
@property(nonatomic) CGFloat timelinePixelsPerSecond;
@property(nonatomic) CGFloat playheadX;
@property(nonatomic, strong) NSView *mediaList;
@property(nonatomic, strong) NSURL *selectedMediaURL;
@property(nonatomic, strong) NSMutableDictionary *selectedClip;
@property(nonatomic, strong) NSView *clipList;
@property(nonatomic) BOOL mixerVisible;
@property(nonatomic) NSInteger projectFrameRate;
@end

@implementation EditorAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.mediaItems = [NSMutableArray array];
    self.timelineItems = [NSMutableArray array];
    self.clipWidths = [NSMutableArray array]; self.clipOffsets = [NSMutableArray array];
    self.clipSourceIns = [NSMutableArray array]; self.clipSourceDurations = [NSMutableArray array];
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

    CGFloat bodyHeight = height - 54 - 250;
    self.browser = [[NFXDropView alloc] initWithFrame:NSMakeRect(0, 250, 240, bodyHeight)];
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

    NSView *inspector = [self panel:NSMakeRect(width - 250, 250, 250, bodyHeight) color:EditorColor(0.085, 0.09, 0.105)];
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

    self.workspace = [self panel:NSMakeRect(240, 250, width - 490, bodyHeight) color:EditorColor(0.035, 0.038, 0.047)];
    self.workspace.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.rootView addSubview:self.workspace];
    self.playerView = [[AVPlayerView alloc] initWithFrame:self.workspace.bounds];
    self.playerView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.playerView.controlsStyle = AVPlayerViewControlsStyleFloating;
    self.playerView.videoGravity = AVLayerVideoGravityResizeAspect;
    self.playerView.player = nil;
    [self.workspace addSubview:self.playerView];

    self.timeline = [self panel:NSMakeRect(0, 0, width, 250) color:EditorColor(0.075, 0.08, 0.095)];
    self.timeline.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [self.rootView addSubview:self.timeline];
    NSTextField *timelineTitle = [self text:@"TIMELINE" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    timelineTitle.frame = NSMakeRect(18, 222, 180, 18);
    [self.timeline addSubview:timelineTitle];
    NSButton *appendButton = [NSButton buttonWithTitle:@"＋ ADD TO TIMELINE" target:self action:@selector(addSelectedToTimeline:)];
    appendButton.frame = NSMakeRect(190, 216, 160, 28);
    [self.timeline addSubview:appendButton];
    NSButton *splitButton = [NSButton buttonWithTitle:@"SPLIT" target:self action:@selector(splitSelectedClip:)];
    splitButton.frame = NSMakeRect(356, 216, 60, 28);
    [self.timeline addSubview:splitButton];
    NSButton *deleteButton = [NSButton buttonWithTitle:@"DELETE" target:self action:@selector(deleteSelectedClip:)];
    deleteButton.frame = NSMakeRect(422, 216, 70, 28);
    [self.timeline addSubview:deleteButton];
    NSButton *playSequenceButton = [NSButton buttonWithTitle:@"PLAY TIMELINE" target:self action:@selector(playSequence:)];
    playSequenceButton.frame = NSMakeRect(500, 216, 130, 28);
    [self.timeline addSubview:playSequenceButton];
    NSTextField *fpsReadout = [self text:@"Sequence: 30 fps  •  Mixed source frame rates supported" size:10 color:EditorColor(0.53, 0.58, 0.66)];
    fpsReadout.frame = NSMakeRect(18, 194, 480, 16);
    fpsReadout.tag = 901;
    [self.timeline addSubview:fpsReadout];
    self.timelineScrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 8, width - 24, 178)];
    self.timelineScrollView.autoresizingMask = NSViewWidthSizable;
    self.timelineScrollView.hasHorizontalScroller = YES;
    self.timelineScrollView.hasVerticalScroller = YES;
    self.clipList = [[NFXDropView alloc] initWithFrame:NSMakeRect(0, 0, width - 42, 170)];
    ((NFXDropView *)self.clipList).dropHandler = ^(NSArray<NSURL *> *urls) { [weakSelf addMediaURLs:urls]; for (NSURL *u in urls) [weakSelf appendURLToTimeline:u]; };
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
    NSMenuItem *imp=[[NSMenuItem alloc] initWithTitle:@"Import Media…" action:@selector(importMedia:) keyEquivalent:@"i"]; imp.keyEquivalentModifierMask=NSEventModifierFlagCommand; imp.target=self; [fm addItem:imp]; [fm addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"]; file.submenu=fm; [main addItem:file];
    NSMenuItem *edit=[[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""]; NSMenu *em=[[NSMenu alloc] initWithTitle:@"Edit"];
    NSMenuItem *sp=[[NSMenuItem alloc] initWithTitle:@"Split Selected Clip" action:@selector(splitSelectedClip:) keyEquivalent:@"b"]; sp.keyEquivalentModifierMask=NSEventModifierFlagCommand; sp.target=self; [em addItem:sp];
    NSMenuItem *del=[[NSMenuItem alloc] initWithTitle:@"Delete Selected Clip" action:@selector(deleteSelectedClip:) keyEquivalent:@""]; del.target=self; [em addItem:del]; NSMenuItem *play=[[NSMenuItem alloc] initWithTitle:@"Play Timeline" action:@selector(playSequence:) keyEquivalent:@" "]; play.keyEquivalentModifierMask=NSEventModifierFlagCommand; play.target=self; [em addItem:play]; edit.submenu=em; [main addItem:edit]; NSApp.mainMenu=main;
}
- (void)addMediaURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) {
        if (![self.mediaItems containsObject:u]) [self.mediaItems addObject:u];
    }
    if (!self.selectedMediaURL && self.mediaItems.count) self.selectedMediaURL = self.mediaItems.firstObject;
    [self rebuildMediaLibrary];
    self.projectStatus.stringValue = [NSString stringWithFormat:@"%lu media item(s) imported • %@ selected", (unsigned long)self.mediaItems.count, self.selectedMediaURL.lastPathComponent ?: @"no media"];
}
- (void)appendURLToTimeline:(NSURL *)url {
    if(!url) return;
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    double seconds=CMTimeGetSeconds(asset.duration);
    if(!isfinite(seconds) || seconds<=0) seconds=4.0;
    CGFloat width=MAX(48.0,seconds*self.timelinePixelsPerSecond);
    CGFloat end=0;
    for(NSUInteger i=0;i<self.clipOffsets.count;i++) end=MAX(end,self.clipOffsets[i].doubleValue+self.clipWidths[i].doubleValue);
    [self.timelineItems addObject:url];
    [self.clipWidths addObject:@(width)];
    [self.clipOffsets addObject:@(end+4)];
    [self.clipSourceIns addObject:@0];
    [self.clipSourceDurations addObject:@(seconds)];
    self.selectedMediaURL=url;
    [self rebuildTimeline];
    self.projectStatus.stringValue=[NSString stringWithFormat:@"Added %@ to primary storyline",url.lastPathComponent];
}
- (void)normalizeMagneticStoryline {
    NSUInteger count=self.timelineItems.count;
    if(count==0) return;
    NSMutableArray<NSDictionary *> *ordered=[NSMutableArray arrayWithCapacity:count];
    for(NSUInteger i=0;i<count;i++) {
        [ordered addObject:@{@"url":self.timelineItems[i],@"width":self.clipWidths[i],@"offset":self.clipOffsets[i],@"sourceIn":self.clipSourceIns[i],@"sourceDuration":self.clipSourceDurations[i]}];
    }
    [ordered sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        return [a[@"offset"] compare:b[@"offset"]];
    }];
    [self.timelineItems removeAllObjects]; [self.clipWidths removeAllObjects]; [self.clipOffsets removeAllObjects];
    [self.clipSourceIns removeAllObjects]; [self.clipSourceDurations removeAllObjects];
    CGFloat cursor=4;
    for(NSDictionary *clip in ordered) {
        [self.timelineItems addObject:clip[@"url"]];
        [self.clipWidths addObject:clip[@"width"]];
        [self.clipOffsets addObject:@(cursor)];
        [self.clipSourceIns addObject:clip[@"sourceIn"]];
        [self.clipSourceDurations addObject:clip[@"sourceDuration"]];
        cursor+= [clip[@"width"] doubleValue];
    }
    if(self.selectedClip) {
        NSURL *selectedURL=self.selectedClip[@"url"];
        NSUInteger index=[self.timelineItems indexOfObject:selectedURL];
        if(index!=NSNotFound) self.selectedClip=[@{@"url":selectedURL,@"index":@(index)} mutableCopy];
    }
    [self rebuildTimeline];
}
- (void)splitSelectedClip:(id)sender {
    (void)sender;
    if(!self.selectedClip){ NSBeep(); return; }
    NSUInteger i=[self.selectedClip[@"index"] unsignedIntegerValue];
    if(i>=self.timelineItems.count) return;
    CGFloat oldWidth=self.clipWidths[i].doubleValue;
    if(oldWidth<24){ NSBeep(); return; }
    CGFloat leftWidth=floor(oldWidth/2.0), rightWidth=oldWidth-leftWidth;
    double oldDuration=self.clipSourceDurations[i].doubleValue;
    double leftDuration=oldDuration*(leftWidth/oldWidth);
    NSURL *url=self.timelineItems[i];
    self.clipWidths[i]=@(leftWidth);
    self.clipSourceDurations[i]=@(leftDuration);
    [self.timelineItems insertObject:url atIndex:i+1];
    [self.clipWidths insertObject:@(rightWidth) atIndex:i+1];
    [self.clipOffsets insertObject:@(self.clipOffsets[i].doubleValue+leftWidth) atIndex:i+1];
    [self.clipSourceIns insertObject:@(self.clipSourceIns[i].doubleValue+leftDuration) atIndex:i+1];
    [self.clipSourceDurations insertObject:@(oldDuration-leftDuration) atIndex:i+1];
    self.selectedClip=[@{@"url":url,@"index":@(i+1)} mutableCopy];
    [self rebuildTimeline];
}
- (void)deleteSelectedClip:(id)sender {
    (void)sender;
    if(!self.selectedClip) return;
    NSUInteger idx=[self.selectedClip[@"index"] unsignedIntegerValue];
    if(idx>=self.timelineItems.count) return;
    CGFloat start=self.clipOffsets[idx].doubleValue, removed=self.clipWidths[idx].doubleValue;
    [self.timelineItems removeObjectAtIndex:idx];
    [self.clipWidths removeObjectAtIndex:idx];
    [self.clipOffsets removeObjectAtIndex:idx];
    [self.clipSourceIns removeObjectAtIndex:idx];
    [self.clipSourceDurations removeObjectAtIndex:idx];
    for(NSUInteger j=0;j<self.clipOffsets.count;j++) if(self.clipOffsets[j].doubleValue>=start+removed-0.5) self.clipOffsets[j]=@(MAX(0,self.clipOffsets[j].doubleValue-removed-4));
    self.selectedClip=nil;
    [self rebuildTimeline];
}

- (void)changeFrameRate:(id)sender {
    (void)sender;
    NSString *value = self.frameRatePopup.titleOfSelectedItem;
    self.projectFrameRate = (NSInteger)llround(value.doubleValue);
    if ([value isEqualToString:@"23.976"]) self.projectFrameRate = 24;
    if ([value isEqualToString:@"29.97"]) self.projectFrameRate = 30;
    for (NSView *view in self.timeline.subviews) {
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
        // Make imported media immediately usable on the primary storyline.
        for (NSURL *url in panel.URLs) [self appendURLToTimeline:url];
    }
    [self rebuildMediaLibrary];
    self.projectStatus.stringValue = [NSString stringWithFormat:@"%lu media item(s) imported", (unsigned long)self.mediaItems.count];
}

- (void)rebuildMediaLibrary {
    for (NSView *view in self.mediaList.subviews) [view removeFromSuperview];
    CGFloat y = MAX(0, (CGFloat)self.mediaItems.count * 34);
    for (NSInteger i = 0; i < (NSInteger)self.mediaItems.count; i++) {
        NSURL *url = self.mediaItems[i];
        y -= 34;
        NFXMediaDragView *item = [[NFXMediaDragView alloc] initWithFrame:NSMakeRect(2, y, 204, 30)];
        item.mediaURL = url;
        item.displayTitle = url.lastPathComponent;
        item.toolTip = url.path;
        item.onSelect = ^{ self.selectedMediaURL=url; self.projectStatus.stringValue=[NSString stringWithFormat:@"Selected: %@",url.lastPathComponent]; [self playMediaURL:url]; };
        [self.mediaList addSubview:item];
    }
    self.mediaList.frame = NSMakeRect(0, 0, 208, MAX(34, (CGFloat)self.mediaItems.count * 34));
}

- (void)selectMedia:(NSButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.mediaItems.count) return;
    NSURL *url = self.mediaItems[sender.tag];
    self.selectedMediaURL = url;
    self.projectStatus.stringValue = [NSString stringWithFormat:@"Selected: %@ • click ADD TO TIMELINE", url.lastPathComponent];
    [self playMediaURL:url];
}

- (void)playMediaURL:(NSURL *)url {
    self.player = [AVPlayer playerWithURL:url];
    self.playerView.player = self.player;
    [self.player play];
}

- (void)addSelectedToTimeline:(id)sender {
    (void)sender;
    if (!self.selectedMediaURL) {
        if (self.mediaItems.count) self.selectedMediaURL = self.mediaItems.firstObject;
        else {
            self.projectStatus.stringValue = @"Import a video or audio file first.";
            NSBeep();
            return;
        }
    }
    [self appendURLToTimeline:self.selectedMediaURL];
    self.projectStatus.stringValue = [NSString stringWithFormat:@"Added to timeline: %@", self.selectedMediaURL.lastPathComponent];
}

- (void)rebuildTimeline {
    __weak typeof(self) weakSelf = self;
    for (NSView *view in self.clipList.subviews) [view removeFromSuperview];
    CGFloat rowHeight = 34;
    NSArray<NSString *> *tracks = @[@"V2  •  Video 2", @"V1  •  Primary Video", @"A1  •  Dialogue", @"A2  •  Music", @"A3  •  Effects", @"A4  •  Ambience"];
    CGFloat contentHeight = tracks.count * rowHeight;

    // The scroll view's document must grow with the actual end of the storyline.
    // Previously it stayed at window width, so clips appended beyond that width
    // existed in the model but were outside the scrollable document.
    CGFloat storylineEnd = 0;
    for (NSUInteger i = 0; i < self.clipOffsets.count && i < self.clipWidths.count; i++) {
        storylineEnd = MAX(storylineEnd, self.clipOffsets[i].doubleValue + self.clipWidths[i].doubleValue);
    }
    CGFloat visibleWidth = MAX(self.rootView.bounds.size.width - 42, 760);
    CGFloat contentWidth = MAX(visibleWidth, storylineEnd + 180);
    for (NSInteger row = 0; row < (NSInteger)tracks.count; row++) {
        CGFloat y = contentHeight - (row + 1) * rowHeight;
        NSTextField *label = [self text:tracks[row] size:9 color:EditorColor(0.66, 0.69, 0.76)];
        label.frame = NSMakeRect(4, y + 7, 116, 18);
        [self.clipList addSubview:label];
        NFXDropView *lane = [[NFXDropView alloc] initWithFrame:NSMakeRect(124, y + 2, contentWidth - 132, 29)];
        lane.wantsLayer = YES;
        lane.layer.backgroundColor = EditorColor(0.105, 0.11, 0.13).CGColor;
        lane.layer.cornerRadius = 3;
        lane.dropHandler = ^(NSArray<NSURL *> *urls) {
            [weakSelf addMediaURLs:urls];
            for (NSURL *url in urls) [weakSelf appendURLToTimeline:url];
        };
        [self.clipList addSubview:lane];
        if (row == 1) {
            for (NSInteger i = 0; i < (NSInteger)self.timelineItems.count; i++) {
                NSURL *url = self.timelineItems[i];
                NFXClipView *clip = [[NFXClipView alloc] initWithFrame:NSMakeRect(self.clipOffsets[i].doubleValue, 3, self.clipWidths[i].doubleValue, 23)];
                __weak NFXClipView *weakClip = clip;
                clip.dropHandler = ^(NSArray<NSURL *> *urls) {
                    [weakSelf addMediaURLs:urls];
                    for (NSURL *droppedURL in urls) [weakSelf appendURLToTimeline:droppedURL];
                };
                clip.onSelect = ^{ weakSelf.selectedClip = [@{@"url": url, @"index": @(i)} mutableCopy]; weakSelf.projectStatus.stringValue = [NSString stringWithFormat:@"Selected clip: %@",url.lastPathComponent]; };
                clip.onChange = ^(CGFloat x, CGFloat width, CGFloat dx, NSInteger edge) {
                    weakClip.frame = NSMakeRect(x, 3, width, 23);
                    if(edge<0) {
                        double delta=dx/weakSelf.timelinePixelsPerSecond;
                        weakSelf.clipSourceIns[i]=@(MAX(0,weakSelf.clipSourceIns[i].doubleValue+delta));
                        weakSelf.clipSourceDurations[i]=@(MAX(0.05,weakSelf.clipSourceDurations[i].doubleValue-delta));
                        weakSelf.clipOffsets[i]=@(x);
                    } else if(edge>0) {
                        weakSelf.clipSourceDurations[i]=@(MAX(0.05,width/weakSelf.timelinePixelsPerSecond));
                    } else {
                        CGFloat snapped=MAX(0,x);
                        for(NSUInteger j=0;j<weakSelf.clipOffsets.count;j++) if(j!=(NSUInteger)i) {
                            CGFloat end=weakSelf.clipOffsets[j].doubleValue+weakSelf.clipWidths[j].doubleValue;
                            if(fabs(snapped-end)<9) snapped=end+4;
                            if(fabs(snapped-(weakSelf.clipOffsets[j].doubleValue-weakSelf.clipWidths[i].doubleValue))<9) snapped=MAX(0,weakSelf.clipOffsets[j].doubleValue-weakSelf.clipWidths[i].doubleValue-4);
                        }
                        weakSelf.clipOffsets[i]=@(snapped);
                        weakClip.frame=NSMakeRect(snapped,3,width,23);
                    }
                    weakSelf.clipWidths[i]=@(width);
                };
                clip.onFinish = ^{
                    if(weakSelf.selectedClip) weakSelf.selectedClip[@"index"]=@(i);
                    [weakSelf normalizeMagneticStoryline];
                };
                clip.wantsLayer = YES;
                clip.layer.cornerRadius = 3;
                [lane addSubview:clip];
                NSTextField *name = [self text:url.lastPathComponent size:9 color:EditorColor(0.94, 0.93, 0.97)];
                name.frame = NSMakeRect(5, 3, 156, 17);
                name.lineBreakMode = NSLineBreakByTruncatingTail;
                [clip addSubview:name];
            }
        }
    }
    self.clipList.frame = NSMakeRect(0, 0, contentWidth, contentHeight);

    // Keep the primary storyline row fully inside the visible portion of the
    // timeline when the six track lanes exceed the scroll view's height.
    if (self.timelineScrollView) {
        NSPoint origin = self.timelineScrollView.contentView.bounds.origin;
        CGFloat visibleHeight = self.timelineScrollView.contentView.bounds.size.height;
        origin.y = MAX(0, contentHeight - visibleHeight);
        [self.timelineScrollView.contentView scrollToPoint:origin];
        [self.timelineScrollView reflectScrolledClipView:self.timelineScrollView.contentView];
    }
}

- (void)selectTimelineClip:(NSButton *)sender { if(sender.tag>=0 && sender.tag<(NSInteger)self.timelineItems.count) { self.selectedClip=[@{@"url":self.timelineItems[sender.tag]} mutableCopy]; self.projectStatus.stringValue=[self.timelineItems[sender.tag] lastPathComponent]; } }

- (void)playSequence:(id)sender {
    (void)sender;
    if(self.timelineItems.count==0){ NSBeep(); return; }
    NSArray<NSURL *> *sources=[self.timelineItems copy];
    NSArray<NSNumber *> *starts=[self.clipOffsets copy];
    NSArray<NSNumber *> *widths=[self.clipWidths copy];
    NSArray<NSNumber *> *sourceIns=[self.clipSourceIns copy];
    NSArray<NSNumber *> *sourceDurations=[self.clipSourceDurations copy];
    NSString *fps=self.frameRatePopup.titleOfSelectedItem ?: @"30";
    int32_t n=30,d=1;
    if([fps isEqualToString:@"23.976"]){n=24000;d=1001;}
    else if([fps isEqualToString:@"29.97"]){n=30000;d=1001;}
    else n=(int32_t)llround(fps.doubleValue);
    self.projectStatus.stringValue=@"Preparing edited timeline…";
    NSMutableArray<AVURLAsset *> *assets=[NSMutableArray array];
    for(NSURL *url in sources) [assets addObject:[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}]];
    dispatch_group_t group=dispatch_group_create();
    for(AVURLAsset *asset in assets){dispatch_group_enter(group);[asset loadValuesAsynchronouslyForKeys:@[@"tracks",@"duration"] completionHandler:^{dispatch_group_leave(group);}];}
    dispatch_group_notify(group,dispatch_get_main_queue(),^{
        AVMutableComposition *composition=[AVMutableComposition composition];
        AVMutableCompositionTrack *video=[composition addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        AVMutableCompositionTrack *audio=[composition addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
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
            if(v){
                if(!hasVideo && v.naturalSize.width>0 && v.naturalSize.height>0){render=CGSizeMake(fabs(v.naturalSize.width),fabs(v.naturalSize.height));hasVideo=YES;}
                [video insertTimeRange:CMTimeRangeMake(sourceStart,sourceDuration) ofTrack:v atTime:timelineStart error:&error];
                if(error) NSLog(@"Video insert failed for %@: %@",sources[i],error);
            }
            if(a){
                NSError *audioError=nil;
                [audio insertTimeRange:CMTimeRangeMake(sourceStart,sourceDuration) ofTrack:a atTime:timelineStart error:&audioError];
                if(audioError) NSLog(@"Audio insert failed for %@: %@",sources[i],audioError);
            }
        }
        CMTime total=CMTimeMakeWithSeconds(0,600);
        for(NSUInteger i=0;i<starts.count;i++){
            double end=(starts[i].doubleValue+widths[i].doubleValue)/self.timelinePixelsPerSecond;
            CMTime t=CMTimeMakeWithSeconds(end,600); if(CMTimeCompare(t,total)>0) total=t;
        }
        if(CMTimeCompare(total,kCMTimeZero)<=0){self.projectStatus.stringValue=@"No playable clips in timeline";NSBeep();return;}
        AVMutableVideoComposition *vc=[AVMutableVideoComposition videoComposition];
        vc.renderSize=render; vc.frameDuration=CMTimeMake(d,n);
        if(hasVideo){
            AVMutableVideoCompositionInstruction *ins=[AVMutableVideoCompositionInstruction videoCompositionInstruction];
            ins.timeRange=CMTimeRangeMake(kCMTimeZero,total);
            AVMutableVideoCompositionLayerInstruction *layer=[AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:video];
            ins.layerInstructions=@[layer]; vc.instructions=@[ins];
        }
        AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:composition];
        if(hasVideo)item.videoComposition=vc;
        self.player=[AVPlayer playerWithPlayerItem:item]; self.playerView.player=self.player; self.playerView.hidden=NO;
        self.mixerVisible=NO; [self.mixerView removeFromSuperview]; self.mixerButton.title=@"AUDIO MIXER";
        [self.player play];
        self.projectStatus.stringValue=[NSString stringWithFormat:@"Playing edited timeline • %@ fps • %lu clips",fps,(unsigned long)sources.count];
    });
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
    [self.workspace addSubview:self.mixerView];
    self.mixerButton.title = @"BACK TO EDIT";
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}
@end
