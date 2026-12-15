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
@property(nonatomic,copy) void (^onChange)(CGFloat,CGFloat);
@property(nonatomic) CGFloat downX,initialX,initialWidth;
@property(nonatomic) BOOL trim;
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
- (void)mouseDown:(NSEvent *)e { if(self.onSelect)self.onSelect(); self.downX=e.locationInWindow.x; self.initialX=self.frame.origin.x; self.initialWidth=self.frame.size.width; CGFloat local=[self convertPoint:e.locationInWindow fromView:nil].x; self.trim=(self.initialWidth-local)<12; }
- (void)mouseDragged:(NSEvent *)e { CGFloat dx=e.locationInWindow.x-self.downX; CGFloat x=self.trim?self.initialX:MAX(0,self.initialX+dx); CGFloat w=self.trim?MAX(40,self.initialWidth+dx):self.initialWidth; if(self.onChange)self.onChange(x,w); }
@end

@interface EditorAppDelegate ()
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSView *rootView;
@property(nonatomic, strong) NSView *workspace;
@property(nonatomic, strong) NSView *browser;
@property(nonatomic, strong) NSView *timeline;
@property(nonatomic, strong) NSView *timelineTracks;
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
    NSScrollView *timelineScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 8, width - 24, 178)];
    timelineScroll.autoresizingMask = NSViewWidthSizable;
    timelineScroll.hasHorizontalScroller = YES;
    timelineScroll.hasVerticalScroller = YES;
    self.clipList = [[NFXDropView alloc] initWithFrame:NSMakeRect(0, 0, width - 42, 170)];
    ((NFXDropView *)self.clipList).dropHandler = ^(NSArray<NSURL *> *urls) { [weakSelf addMediaURLs:urls]; for (NSURL *u in urls) [weakSelf appendURLToTimeline:u]; };
    timelineScroll.documentView = self.clipList;
    [self.timeline addSubview:timelineScroll];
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
- (void)appendURLToTimeline:(NSURL *)url { if(!url)return; [self.timelineItems addObject:url]; [self.clipWidths addObject:@166]; [self.clipOffsets addObject:@(4+(self.timelineItems.count-1)*174)]; self.selectedMediaURL=url; [self rebuildTimeline]; self.projectStatus.stringValue=[NSString stringWithFormat:@"%lu clip(s) on timeline",(unsigned long)self.timelineItems.count]; }
- (void)splitSelectedClip:(id)sender { (void)sender; if(!self.selectedClip){ NSBeep(); return; } NSUInteger i=[self.selectedClip[@"index"] unsignedIntegerValue]; if(i>=self.timelineItems.count)return; NSURL *url=self.timelineItems[i]; CGFloat old=self.clipWidths[i].doubleValue; if(old<80){NSBeep();return;} self.clipWidths[i]=@(old/2); [self.timelineItems insertObject:url atIndex:i+1]; [self.clipWidths insertObject:@(old/2) atIndex:i+1]; [self.clipOffsets insertObject:@(self.clipOffsets[i].doubleValue+old/2) atIndex:i+1]; self.selectedClip=nil; [self rebuildTimeline]; }
- (void)deleteSelectedClip:(id)sender { (void)sender; if(!self.selectedClip)return; NSUInteger idx=[self.selectedClip[@"index"] unsignedIntegerValue]; if(idx<self.timelineItems.count){[self.timelineItems removeObjectAtIndex:idx];[self.clipWidths removeObjectAtIndex:idx];[self.clipOffsets removeObjectAtIndex:idx];} self.selectedClip=nil; [self rebuildTimeline]; }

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
    CGFloat contentWidth = MAX(self.rootView.bounds.size.width - 42, 760);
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
        if (row == 1 || row == 2) {
            for (NSInteger i = 0; i < (NSInteger)self.timelineItems.count; i++) {
                NSURL *url = self.timelineItems[i];
                NFXClipView *clip = [[NFXClipView alloc] initWithFrame:NSMakeRect(self.clipOffsets[i].doubleValue, 3, self.clipWidths[i].doubleValue, 23)];
                __weak NFXClipView *weakClip = clip;
                clip.dropHandler = ^(NSArray<NSURL *> *urls) {
                    [weakSelf addMediaURLs:urls];
                    for (NSURL *droppedURL in urls) [weakSelf appendURLToTimeline:droppedURL];
                };
                clip.onSelect = ^{ weakSelf.selectedClip = [@{@"url": url, @"index": @(i)} mutableCopy]; weakSelf.projectStatus.stringValue = url.lastPathComponent; };
                clip.onChange = ^(CGFloat x, CGFloat width) { weakClip.frame = NSMakeRect(x, 3, width, 23); weakSelf.clipOffsets[i]=@(x); weakSelf.clipWidths[i]=@(width); };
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
}

- (void)selectTimelineClip:(NSButton *)sender { if(sender.tag>=0 && sender.tag<(NSInteger)self.timelineItems.count) { self.selectedClip=[@{@"url":self.timelineItems[sender.tag]} mutableCopy]; self.projectStatus.stringValue=[self.timelineItems[sender.tag] lastPathComponent]; } }

- (void)playSequence:(id)sender {
    (void)sender;
    if (self.timelineItems.count == 0) { NSBeep(); return; }
    NSArray<NSURL *> *sources = [self.timelineItems copy];
    NSString *fpsTitle = self.frameRatePopup.titleOfSelectedItem ?: @"30";
    int32_t fpsNumerator = 30, fpsDenominator = 1;
    if ([fpsTitle isEqualToString:@"23.976"]) { fpsNumerator = 24000; fpsDenominator = 1001; }
    else if ([fpsTitle isEqualToString:@"29.97"]) { fpsNumerator = 30000; fpsDenominator = 1001; }
    else { fpsNumerator = (int32_t)llround(fpsTitle.doubleValue); }
    self.projectStatus.stringValue = @"Preparing real-time sequence playback…";
    NSMutableArray<AVURLAsset *> *assets = [NSMutableArray arrayWithCapacity:sources.count];
    for (NSURL *url in sources) [assets addObject:[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}]];
    dispatch_group_t group = dispatch_group_create();
    for (AVURLAsset *asset in assets) {
        dispatch_group_enter(group);
        [asset loadValuesAsynchronouslyForKeys:@[@"tracks", @"duration"] completionHandler:^{ dispatch_group_leave(group); }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        AVMutableComposition *composition = [AVMutableComposition composition];
        AVMutableCompositionTrack *video = [composition addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        AVMutableCompositionTrack *audio = [composition addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
        CMTime cursor = kCMTimeZero;
        CGSize renderSize = CGSizeMake(1920, 1080);
        BOOL insertedVideo = NO;
        for (AVURLAsset *asset in assets) {
            NSError *error = nil;
            if ([asset statusOfValueForKey:@"tracks" error:&error] != AVKeyValueStatusLoaded ||
                [asset statusOfValueForKey:@"duration" error:&error] != AVKeyValueStatusLoaded) continue;
            CMTime duration = asset.duration;
            if (!CMTIME_IS_NUMERIC(duration) || CMTimeCompare(duration, kCMTimeZero) <= 0) continue;
            AVAssetTrack *sourceVideo = [[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
            AVAssetTrack *sourceAudio = [[asset tracksWithMediaType:AVMediaTypeAudio] firstObject];
            if (sourceVideo && video) {
                if (!insertedVideo && sourceVideo.naturalSize.width > 0 && sourceVideo.naturalSize.height > 0) {
                    renderSize = CGSizeMake(fabs(sourceVideo.naturalSize.width), fabs(sourceVideo.naturalSize.height));
                    insertedVideo = YES;
                }
                [video insertTimeRange:CMTimeRangeMake(kCMTimeZero, duration) ofTrack:sourceVideo atTime:cursor error:&error];
            }
            if (sourceAudio && audio) {
                NSError *audioError = nil;
                [audio insertTimeRange:CMTimeRangeMake(kCMTimeZero, duration) ofTrack:sourceAudio atTime:cursor error:&audioError];
            }
            cursor = CMTimeAdd(cursor, duration);
        }
        if (CMTIME_IS_INVALID(cursor) || CMTimeCompare(cursor, kCMTimeZero) <= 0) {
            self.projectStatus.stringValue = @"No playable video or audio clips found";
            NSBeep();
            return;
        }
        AVMutableVideoComposition *videoComposition = [AVMutableVideoComposition videoComposition];
        videoComposition.renderSize = renderSize;
        videoComposition.frameDuration = CMTimeMake(fpsDenominator, fpsNumerator);
        if (insertedVideo && video) {
            AVMutableVideoCompositionInstruction *instruction = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
            instruction.timeRange = CMTimeRangeMake(kCMTimeZero, cursor);
            AVMutableVideoCompositionLayerInstruction *layer = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:video];
            instruction.layerInstructions = @[layer];
            videoComposition.instructions = @[instruction];
        }
        AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:composition];
        if (insertedVideo) item.videoComposition = videoComposition;
        self.player = [AVPlayer playerWithPlayerItem:item];
        self.playerView.player = self.player;
        self.playerView.hidden = NO;
        self.mixerVisible = NO;
        [self.mixerView removeFromSuperview];
        self.mixerButton.title = @"AUDIO MIXER";
        [self.player play];
        self.projectStatus.stringValue = [NSString stringWithFormat:@"Sequence playing • %@ fps • %lu clips", fpsTitle, (unsigned long)sources.count];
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
