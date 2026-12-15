#import "EditorAppDelegate.h"
#import "AudioMixerView.h"

static NSColor *EditorColor(CGFloat r, CGFloat g, CGFloat b) {
    return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1.0];
}

@interface EditorAppDelegate ()
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSView *rootView;
@property(nonatomic, strong) NSView *workspace;
@property(nonatomic, strong) NSView *viewerView;
@property(nonatomic, strong) AudioMixerView *mixerView;
@property(nonatomic, strong) NSButton *mixerButton;
@property(nonatomic) BOOL mixerVisible;
@end

@implementation EditorAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    NSRect frame = NSMakeRect(0, 0, 1440, 900);
    self.window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"NOCTURNE Video";
    self.window.minSize = NSMakeSize(1050, 680);
    self.window.backgroundColor = EditorColor(0.055, 0.058, 0.068);

    self.rootView = [[NSView alloc] initWithFrame:frame];
    self.rootView.wantsLayer = YES;
    self.rootView.layer.backgroundColor = EditorColor(0.055, 0.058, 0.068).CGColor;
    self.rootView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.window.contentView = self.rootView;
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
    CGFloat width = self.rootView.bounds.size.width;
    CGFloat height = self.rootView.bounds.size.height;

    NSView *header = [self panel:NSMakeRect(0, height - 54, width, 54) color:EditorColor(0.09, 0.095, 0.11)];
    header.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [self.rootView addSubview:header];

    NSTextField *brand = [self text:@"NOCTURNE  /  VIDEO" size:14 color:EditorColor(0.90, 0.88, 0.96)];
    brand.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    brand.frame = NSMakeRect(20, 17, 240, 22);
    [header addSubview:brand];

    NSButton *editButton = [NSButton buttonWithTitle:@"EDIT" target:self action:@selector(showEditor:)];
    editButton.frame = NSMakeRect(width - 230, 13, 82, 28);
    editButton.autoresizingMask = NSViewMinXMargin;
    [header addSubview:editButton];

    self.mixerButton = [NSButton buttonWithTitle:@"AUDIO MIXER" target:self action:@selector(toggleMixer:)];
    self.mixerButton.frame = NSMakeRect(width - 140, 13, 120, 28);
    self.mixerButton.autoresizingMask = NSViewMinXMargin;
    [header addSubview:self.mixerButton];

    CGFloat bodyHeight = height - 54 - 238;
    NSView *browser = [self panel:NSMakeRect(0, 238, 220, bodyHeight) color:EditorColor(0.085, 0.09, 0.105)];
    browser.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
    [self.rootView addSubview:browser];
    NSTextField *browserTitle = [self text:@"LIBRARY" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    browserTitle.frame = NSMakeRect(16, bodyHeight - 34, 180, 18);
    browserTitle.autoresizingMask = NSViewMinYMargin;
    [browser addSubview:browserTitle];
    NSTextField *emptyLibrary = [self text:@"Import media to begin" size:11 color:EditorColor(0.45, 0.48, 0.54)];
    emptyLibrary.frame = NSMakeRect(16, bodyHeight - 62, 180, 18);
    emptyLibrary.autoresizingMask = NSViewMinYMargin;
    [browser addSubview:emptyLibrary];

    NSView *inspector = [self panel:NSMakeRect(width - 260, 238, 260, bodyHeight) color:EditorColor(0.085, 0.09, 0.105)];
    inspector.autoresizingMask = NSViewHeightSizable | NSViewMinXMargin;
    [self.rootView addSubview:inspector];
    NSTextField *inspectorTitle = [self text:@"INSPECTOR" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    inspectorTitle.frame = NSMakeRect(16, bodyHeight - 34, 180, 18);
    inspectorTitle.autoresizingMask = NSViewMinYMargin;
    [inspector addSubview:inspectorTitle];
    NSTextField *inspectorNote = [self text:@"Select a clip to inspect it" size:11 color:EditorColor(0.45, 0.48, 0.54)];
    inspectorNote.frame = NSMakeRect(16, bodyHeight - 62, 220, 18);
    inspectorNote.autoresizingMask = NSViewMinYMargin;
    [inspector addSubview:inspectorNote];

    self.workspace = [self panel:NSMakeRect(220, 238, width - 480, bodyHeight) color:EditorColor(0.045, 0.048, 0.057)];
    self.workspace.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.rootView addSubview:self.workspace];
    [self showEditor:nil];

    NSView *timeline = [self panel:NSMakeRect(0, 0, width, 238) color:EditorColor(0.075, 0.08, 0.095)];
    timeline.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [self.rootView addSubview:timeline];
    NSTextField *timelineTitle = [self text:@"TIMELINE" size:11 color:EditorColor(0.70, 0.72, 0.77)];
    timelineTitle.frame = NSMakeRect(18, 205, 180, 18);
    [timeline addSubview:timelineTitle];
    NSTextField *timelineNote = [self text:@"Magnetic timeline engine — foundation milestone" size:11 color:EditorColor(0.45, 0.48, 0.54)];
    timelineNote.frame = NSMakeRect(18, 178, 460, 18);
    [timeline addSubview:timelineNote];
    NSView *track = [self panel:NSMakeRect(18, 42, width - 36, 112) color:EditorColor(0.105, 0.11, 0.13)];
    track.autoresizingMask = NSViewWidthSizable;
    track.layer.cornerRadius = 5;
    [timeline addSubview:track];
    NSTextField *trackLabel = [self text:@"PRIMARY STORYLINE" size:10 color:EditorColor(0.55, 0.61, 0.69)];
    trackLabel.frame = NSMakeRect(12, 78, 200, 18);
    [track addSubview:trackLabel];
}

- (void)showEditor:(id)sender {
    (void)sender;
    self.mixerVisible = NO;
    [self.mixerView removeFromSuperview];
    [self.viewerView removeFromSuperview];
    self.viewerView = [self panel:self.workspace.bounds color:EditorColor(0.035, 0.038, 0.047)];
    self.viewerView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.workspace addSubview:self.viewerView];
    NSTextField *viewer = [self text:@"VIEWER" size:12 color:EditorColor(0.54, 0.57, 0.64)];
    viewer.alignment = NSTextAlignmentCenter;
    viewer.frame = NSMakeRect(0, self.workspace.bounds.size.height / 2 - 12, self.workspace.bounds.size.width, 24);
    viewer.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin;
    [self.viewerView addSubview:viewer];
    self.mixerButton.title = @"AUDIO MIXER";
}

- (void)toggleMixer:(id)sender {
    (void)sender;
    if (self.mixerVisible) { [self showEditor:nil]; return; }
    self.mixerVisible = YES;
    [self.viewerView removeFromSuperview];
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
