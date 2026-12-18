//
//  AppDelegate.m
//  AWDLControl
//
//  Created by James Howard on 12/31/25.
//

#import "AppDelegate.h"

#import "../Common/HelperProtocol.h"
#import "Reachability.h"

#import <os/log.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UserNotifications/UserNotifications.h>

#define LOG OS_LOG_DEFAULT

typedef NS_ENUM(NSInteger, AWDLMode) {
    AWDLModeGame,
    AWDLModeUp,
    AWDLModeDown,
};

NSString *const DefaultsAWDLMode = @"AWDLMode";
NSString *const DefaultsHideWithoutTerminating = @"HideWithoutTerminating";
NSString *const DefaultsSendNotifications = @"SendNotifications";

@interface NSImage (MenuExtras)

- (NSImage *)menuItemImage;

@end

@interface AppDelegate () <NSWindowDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate> {
    AWDLMode _awdlMode;
    BOOL _needsRegisterAtLogin;
    NSInteger _awdlEnabled;
}

@property (strong) IBOutlet NSWindow *window;
@property (strong) IBOutlet NSMenu *statusMenu;
@property (strong) IBOutlet NSMenuItem *activeMenuItem;
@property (strong) IBOutlet NSMenuItem *activeMenuSeparator;
@property (strong) IBOutlet NSMenuItem *gameModeMenuItem;
@property (strong) IBOutlet NSMenuItem *downMenuItem;
@property (strong) IBOutlet NSMenuItem *upMenuItem;
@property (strong) IBOutlet NSMenuItem *hideMenuItem;
@property (strong) IBOutlet NSMenuItem *updatesMenuItem;
@property (strong) NSWindow *settingsWindow;
@property (strong) NSArray<NSButton *> *modeButtons;
@property (strong) NSTextField *modeStatus;
@property (strong) NSButton *showIconCheckbox;
@property (strong) NSButton *startAtLoginCheckbox;
@property (strong) NSButton *notificationsCheckbox;
@property BOOL awaitingNotificationSettings;
@property (strong) NSStatusItem *statusItem;

@property (strong) IBOutlet NSButton *registerButton;
@property (strong) IBOutlet NSButton *openAtLoginCheckbox;

@property BOOL userClosedWindow;
@property BOOL hideStatusItemWithoutTerminating;

@property SMAppService *helperService;
@property NSXPCConnection *helperConnection;
@property NSTimer *helperStatusTimer;
@property NSTimer *helperConnectionTimer;
@property BOOL receivedHelperCheckinReply;
@property NSInteger reregisterCount;

@property Reachability *reachability;
@property NSRunningApplication *lastGameApp;

@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification {
    [UNUserNotificationCenter currentNotificationCenter].delegate = self;
    self.window.delegate = self;
    _awdlEnabled = -1;
    _awdlMode = [[NSUserDefaults standardUserDefaults] integerForKey:DefaultsAWDLMode];
    _hideStatusItemWithoutTerminating = [[NSUserDefaults standardUserDefaults] boolForKey:DefaultsHideWithoutTerminating];
    self.helperService = [SMAppService daemonServiceWithPlistName:@"com.jh.AWDLControl.Helper.plist"];
    [self updateHelperStatus];

    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self selector:@selector(updateAutoAWDLMode) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateAutoAWDLMode) name:ReachabilityDidChangeNotification object:nil];
    self.reachability = [Reachability new];
}

- (void)applicationWillTerminate:(NSNotification *)aNotification {
    // Insert code here to tear down your application
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app {
    return YES;
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    self.userClosedWindow = YES;
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return self.userClosedWindow || self.helperService.status != SMAppServiceStatusEnabled;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)hasVisibleWindows {
    [self showSettings:sender];
    return NO;
}

- (IBAction)showSettings:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    if (self.helperService.status != SMAppServiceStatusEnabled) {
        [self updateHelperStatusUI];
        [self.window makeKeyAndOrderFront:nil];
        return;
    }

    if (!self.settingsWindow) {
        [self createSettingsWindow];
    }
    [self updateActiveMenuItem];
    [self refreshStartAtLogin];
    [self refreshNotifications];
    [self.settingsWindow makeKeyAndOrderFront:nil];
}

- (NSTextField *)settingsCaption:(NSString *)text {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    label.textColor = NSColor.secondaryLabelColor;
    label.preferredMaxLayoutWidth = 400;
    return label;
}

- (void)createSettingsWindow {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 480)
                                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                    backing:NSBackingStoreBuffered defer:NO];
    window.title = @"AWDL Control Settings";
    window.releasedWhenClosed = NO;
    window.restorable = NO;
    self.settingsWindow = window;

    NSStackView *stack = [NSStackView new];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);
    window.contentView = stack;

    NSTextField *heading = [NSTextField labelWithString:@"AWDL mode"];
    heading.font = [NSFont boldSystemFontOfSize:15];
    self.modeStatus = [NSTextField labelWithString:@""];
    self.modeStatus.textColor = NSColor.secondaryLabelColor;
    self.modeStatus.lineBreakMode = NSLineBreakByTruncatingTail;
    self.modeStatus.alignment = NSTextAlignmentRight;
    [heading setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *header = [NSStackView stackViewWithViews:@[heading, [NSView new], self.modeStatus]];
    header.alignment = NSLayoutAttributeFirstBaseline;
    [stack addArrangedSubview:header];
    [header.widthAnchor constraintEqualToConstant:432].active = YES;
    [stack setCustomSpacing:14 afterView:header];

    NSArray *titles = @[self.gameModeMenuItem.title, self.upMenuItem.title, self.downMenuItem.title];
    NSArray *descriptions = @[
        @"Turns AWDL off to reduce lag when a recognized game is active on Wi-Fi. Turns it back on when you switch apps or quit the game.",
        @"Keeps AWDL on, even while you play. Choose this for AirDrop and Continuity to work as usual.",
        @"Keeps AWDL off in every app. This can reduce Wi-Fi lag, but AirDrop and some Continuity features won’t work."
    ];
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSInteger mode = 0; mode < titles.count; mode++) {
        NSButton *button = [NSButton radioButtonWithTitle:titles[mode] target:self action:@selector(changeMode:)];
        button.tag = mode;
        button.accessibilityHelp = descriptions[mode];
        [buttons addObject:button];
        [stack addArrangedSubview:button];
        [stack setCustomSpacing:3 afterView:button];
        NSTextField *caption = [self settingsCaption:descriptions[mode]];
        NSStackView *detail = [NSStackView stackViewWithViews:@[caption]];
        detail.edgeInsets = NSEdgeInsetsMake(0, 20, 0, 0);
        [stack addArrangedSubview:detail];
        [stack setCustomSpacing:14 afterView:detail];
    }
    self.modeButtons = buttons;

    NSBox *divider = [NSBox new];
    divider.boxType = NSBoxSeparator;
    [stack addArrangedSubview:divider];
    [divider.widthAnchor constraintEqualToAnchor:header.widthAnchor].active = YES;
    [stack setCustomSpacing:16 afterView:divider];
    NSTextField *general = [NSTextField labelWithString:@"General"];
    general.font = heading.font;
    [stack addArrangedSubview:general];
    self.startAtLoginCheckbox = [NSButton checkboxWithTitle:@"Start at Login" target:self action:@selector(toggleStartAtLogin:)];
    NSButton *notifications = [NSButton checkboxWithTitle:@"Notify me when Game Mode changes AWDL" target:self action:@selector(toggleNotifications:)];
    self.notificationsCheckbox = notifications;
    self.showIconCheckbox = [NSButton checkboxWithTitle:@"Show icon in menu bar" target:self action:@selector(toggleIcon:)];
    self.showIconCheckbox.state = !self.hideStatusItemWithoutTerminating;

    [stack addArrangedSubview:self.startAtLoginCheckbox];
    [stack addArrangedSubview:notifications];
    [stack addArrangedSubview:self.showIconCheckbox];
    [stack setCustomSpacing:3 afterView:self.showIconCheckbox];
    NSTextField *hint = [self settingsCaption:@"If you hide the icon, reopen AWDL Control to return to Settings."];
    [stack addArrangedSubview:hint];
    [stack setCustomSpacing:20 afterView:hint];

    NSButton *about = [NSButton buttonWithTitle:@"About" target:self action:@selector(showAbout:)];
    NSButton *updates = [NSButton buttonWithTitle:self.updatesMenuItem.title target:self.updatesMenuItem.target action:self.updatesMenuItem.action];
    NSButton *quit = [NSButton buttonWithTitle:@"Quit AWDL Control" target:NSApp action:@selector(terminate:)];
    NSStackView *actions = [NSStackView stackViewWithViews:@[about, updates, [NSView new], quit]];
    [stack addArrangedSubview:actions];
    [actions.widthAnchor constraintEqualToAnchor:header.widthAnchor].active = YES;
    [window setContentSize:NSMakeSize(NSWidth(window.contentView.bounds), stack.fittingSize.height)];
    [window center];
}

- (void)changeMode:(NSButton *)sender {
    [self setAWDLMode:sender.tag];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (self.settingsWindow.isVisible) {
        [self refreshStartAtLogin];
        [self refreshNotifications];
    }
}

- (void)refreshStartAtLogin {
    self.startAtLoginCheckbox.state = [SMAppService mainAppService].status == SMAppServiceStatusEnabled
        ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)toggleStartAtLogin:(NSButton *)sender {
    [self setStartAtLogin:sender.state == NSControlStateValueOn];
}

- (void)setStartAtLogin:(BOOL)enabled {
    SMAppService *service = [SMAppService mainAppService];
    SMAppServiceStatus status = service.status;
    NSError *error = nil;
    if (enabled && (status == SMAppServiceStatusNotRegistered || status == SMAppServiceStatusNotFound)) {
        [service registerAndReturnError:&error];
    } else if (!enabled && status != SMAppServiceStatusNotRegistered) {
        [service unregisterAndReturnError:&error];
    }

    [self refreshStartAtLogin];
    if (enabled && service.status == SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
    } else if (error) {
        os_log_error(LOG, "Login item update failed: %{public}@", error);
        [NSApp presentError:error];
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    completionHandler(UNNotificationPresentationOptionBanner);
}

- (void)refreshNotifications {
    NSButton *button = self.notificationsCheckbox;
    if (!button.enabled) return;
    if (!self.awaitingNotificationSettings && ![[NSUserDefaults standardUserDefaults] boolForKey:DefaultsSendNotifications]) {
        button.state = NSControlStateValueOff;
        return;
    }

    button.enabled = NO;
    [[UNUserNotificationCenter currentNotificationCenter] getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL authorized = settings.authorizationStatus == UNAuthorizationStatusAuthorized;
            if (self.awaitingNotificationSettings) {
                self.awaitingNotificationSettings = NO;
                [[NSUserDefaults standardUserDefaults] setBool:authorized forKey:DefaultsSendNotifications];
            }
            button.state = authorized ? NSControlStateValueOn : NSControlStateValueOff;
            button.enabled = YES;
        });
    }];
}

- (void)finishNotificationRequest:(BOOL)granted error:(NSError *)error {
    [[NSUserDefaults standardUserDefaults] setBool:granted forKey:DefaultsSendNotifications];
    self.notificationsCheckbox.state = granted ? NSControlStateValueOn : NSControlStateValueOff;
    self.notificationsCheckbox.enabled = YES;
    if (granted) return;

    if (error && !([error.domain isEqualToString:UNErrorDomain] && error.code == UNErrorCodeNotificationsNotAllowed)) {
        [NSApp presentError:error];
        return;
    }

    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Notifications are turned off for AWDL Control";
    alert.informativeText = @"In System Settings → Notifications → AWDL Control, turn on Allow Notifications, then return to AWDL Control.";
    [alert addButtonWithTitle:@"Open System Settings"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.settingsWindow completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn) return;
        NSString *pane = @"x-apple.systempreferences:com.apple.Notifications-Settings.extension";
        NSString *url = [pane stringByAppendingFormat:@"?id=%@", NSBundle.mainBundle.bundleIdentifier];
        NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
        self.awaitingNotificationSettings = [workspace openURL:[NSURL URLWithString:url]]
            || [workspace openURL:[NSURL URLWithString:pane]];
    }];
}

- (void)toggleNotifications:(NSButton *)sender {
    self.awaitingNotificationSettings = NO;
    if (sender.state == NSControlStateValueOff) {
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:DefaultsSendNotifications];
        return;
    }

    sender.enabled = NO;
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (settings.authorizationStatus == UNAuthorizationStatusAuthorized) {
                [self finishNotificationRequest:YES error:nil];
            } else if (settings.authorizationStatus == UNAuthorizationStatusDenied) {
                [self finishNotificationRequest:NO error:nil];
            } else {
                [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert
                    completionHandler:^(BOOL granted, NSError *error) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self finishNotificationRequest:granted error:error];
                        });
                    }];
            }
        });
    }];
}

- (void)toggleIcon:(NSButton *)sender {
    [self setIconHidden:sender.state == NSControlStateValueOff];
}

- (void)setIconHidden:(BOOL)hidden {
    self.hideStatusItemWithoutTerminating = hidden;
    [[NSUserDefaults standardUserDefaults] setBool:hidden forKey:DefaultsHideWithoutTerminating];
    [self updateIconVisibility];
}

- (void)updateIconVisibility {
    BOOL hidden = self.hideStatusItemWithoutTerminating;
    self.statusItem.behavior = hidden ? NSStatusItemBehaviorRemovalAllowed : NSStatusItemBehaviorTerminationOnRemoval;
    self.statusItem.visible = !hidden;
    self.showIconCheckbox.state = !hidden;
}

- (void)menuWillOpen:(NSMenu *)menu {
    self.hideMenuItem.hidden = !([NSEvent modifierFlags] & NSEventModifierFlagOption);
}

// MARK: IBActions

- (IBAction)registerHelper:(id)sender {
    // updateHelperStatus can finish setup synchronously.
    _needsRegisterAtLogin = self.openAtLoginCheckbox.state == NSControlStateValueOn;
    if (self.helperService.status == SMAppServiceStatusNotRegistered
        || self.helperService.status == SMAppServiceStatusNotFound) {
        NSError *err = nil;
        [self.helperService registerAndReturnError:&err];
        if (err) {
            os_log_error(LOG, "SMAppService register error: %{public}@", err);
            // generally not helpful to present this error to the user because there is an async notification prompt
            // that the user is seeing at this point.
        }
        [self updateHelperStatus];
    } else if (self.helperService.status == SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
    }
}

- (IBAction)goAuto:(id)sender {
    [self setAWDLMode:AWDLModeGame];
}

- (IBAction)goDown:(id)sender {
    [self setAWDLMode:AWDLModeDown];
}

- (IBAction)goUp:(id)sender {
    [self setAWDLMode:AWDLModeUp];
}

- (IBAction)showAbout:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    [NSApp orderFrontStandardAboutPanel:nil];
}

- (IBAction)hideWithoutTerminating:(id)sender {
    [self setIconHidden:YES];
}

// MARK: Mode Set

/// Returns the active game, or nil if the active app isn't a game.
- (NSRunningApplication *)activeGame {
    NSRunningApplication *app = [[NSWorkspace sharedWorkspace] frontmostApplication];

    NSURL *bundleURL = [app bundleURL];
    if (!bundleURL) {
        return nil; // Games are in bundles
    }

    NSURL *infoURL = [[bundleURL URLByAppendingPathComponent:@"Contents"] URLByAppendingPathComponent:@"Info.plist"];
    NSData *infoData = [NSData dataWithContentsOfURL:infoURL];
    if (!infoData) {
        return nil;
    }

    @try {
        NSDictionary *plistData = [NSPropertyListSerialization propertyListWithData:infoData options:0 format:NULL error:NULL];
        if (![plistData isKindOfClass:[NSDictionary class]]) {
            return nil;
        }

        if ([plistData[@"LSApplicationCategoryType"] isEqualToString:@"public.app-category.games"]
            || [plistData[@"LSSupportsGameMode"] boolValue]) {
            return app;
        }
    } @catch (id exc) { }

    return nil;
}

- (void)updateAutoAWDLMode {
    if (_awdlMode != AWDLModeGame || !self.helperConnection)
        return;

    BOOL onWiFi = _reachability.interfaceType == nw_interface_type_wifi;
    NSRunningApplication *gameApp = [self activeGame];
    BOOL inGame = gameApp != nil;
    if (gameApp) {
        self.lastGameApp = gameApp;
    }

    NSInteger lastEnabled = _awdlEnabled;
    [self setAWDLEnabled:!(onWiFi && inGame)];
    NSInteger enabled = _awdlEnabled;

    if (lastEnabled != enabled && (lastEnabled != -1 || enabled == 0) && [[NSUserDefaults standardUserDefaults] boolForKey:DefaultsSendNotifications]) {
        UNMutableNotificationContent *noteContent = [UNMutableNotificationContent new];
        noteContent.title = @"AWDL Control";
        if (enabled == 1) {
            noteContent.body = @"AirDrop & Continuity are now available";
        } else {
            noteContent.body = [NSString stringWithFormat:@"AWDL is disabled while using %@. AirDrop & Continuity are unavailable.", gameApp.localizedName];
        }
        // Each timer should clear only its own notification during rapid game switches.
        NSString *identifier = [@"AWDLChange-" stringByAppendingString:NSUUID.UUID.UUIDString];
        UNNotificationRequest *note = [UNNotificationRequest requestWithIdentifier:identifier content:noteContent trigger:nil];
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        [center addNotificationRequest:note withCompletionHandler:^(NSError *error) {
            if (error) {
                os_log_error(LOG, "Game Mode notification failed: %{public}@", error);
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [UNUserNotificationCenter.currentNotificationCenter removeDeliveredNotificationsWithIdentifiers:@[identifier]];
            });
        }];
    }
}

- (void)setAWDLMode:(AWDLMode)mode {
    _awdlMode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:_awdlMode forKey:@"AWDLMode"];
    switch (mode) {
        case AWDLModeDown:
            [self setAWDLEnabled:NO];
            _gameModeMenuItem.state = NSControlStateValueOff;
            _downMenuItem.state = NSControlStateValueOn;
            _upMenuItem.state = NSControlStateValueOff;
            break;
        case AWDLModeUp:
            [self setAWDLEnabled:YES];
            _gameModeMenuItem.state = NSControlStateValueOff;
            _downMenuItem.state = NSControlStateValueOff;
            _upMenuItem.state = NSControlStateValueOn;
            break;
        case AWDLModeGame:
        default:
            _gameModeMenuItem.state = NSControlStateValueOn;
            _downMenuItem.state = NSControlStateValueOff;
            _upMenuItem.state = NSControlStateValueOff;
            [self updateAutoAWDLMode];
            break;
    }
}

- (void)updateAWDLMode {
    [self setAWDLMode:_awdlMode];
}

- (void)setAWDLEnabled:(BOOL)enabled {
    if (self.helperConnection) {
        if (_awdlEnabled < 0 || enabled != _awdlEnabled)
        {
            _awdlEnabled = enabled;
            [self.helperConnection.remoteObjectProxy setAWDLEnabled:enabled];
        }
    }
    [self updateActiveMenuItem];
}

- (void)updateActiveMenuItem {
    if (!self.helperConnection) {
        _activeMenuItem.image = nil;
        _activeMenuItem.title = @"Helper Inactive";
        _activeMenuItem.hidden = NO;
        _activeMenuSeparator.hidden = NO;
    } else if (_awdlMode == AWDLModeGame) {
        if (self.reachability.interfaceType == nw_interface_type_wired) {
            _activeMenuItem.image = nil;
            _activeMenuItem.title = @"Connected via Ethernet";
        } else if (self.reachability.interfaceType != nw_interface_type_wifi) {
            _activeMenuItem.image = nil;
            _activeMenuItem.title = @"Not Connected via Wi-Fi";
        } else if (self.lastGameApp.active) {
            _activeMenuItem.image = [self.lastGameApp.icon menuItemImage];
            _activeMenuItem.title = [NSString stringWithFormat:@"Active for %@", self.lastGameApp.localizedName];
        } else if (self.lastGameApp && !self.lastGameApp.terminated) {
            _activeMenuItem.image = [self.lastGameApp.icon menuItemImage];
            _activeMenuItem.title = [NSString stringWithFormat:@"Previously Active for %@", self.lastGameApp.localizedName];
        } else {
            _activeMenuItem.image = nil;
            _activeMenuItem.title = @"No Active Games";
        }
        _activeMenuItem.hidden = NO;
        _activeMenuSeparator.hidden = NO;
    } else {
        self.lastGameApp = nil;
        _activeMenuItem.hidden = YES;
        _activeMenuSeparator.hidden = YES;
    }
    for (NSButton *button in self.modeButtons) {
        button.state = button.tag == _awdlMode ? NSControlStateValueOn : NSControlStateValueOff;
    }
    self.modeStatus.stringValue = self.activeMenuItem.hidden ? @"" : self.activeMenuItem.title;
}

// MARK: Helper Registration

- (void)updateHelperStatusUI {
    BOOL showWindow = NO;
    switch (self.helperService.status) {
        case SMAppServiceStatusNotFound:
        case SMAppServiceStatusNotRegistered:
            self.registerButton.title = @"Register Helper";
            showWindow = YES;
            break;
        case SMAppServiceStatusRequiresApproval:
            self.registerButton.title = @"Enable Helper";
            showWindow = YES;
            break;
        default:
            break;
    }

    if (showWindow && ![self.window isVisible]) {
        [NSApp activateIgnoringOtherApps:YES];
        [self.window makeKeyAndOrderFront:nil];
        [self.settingsWindow orderOut:nil];
        self.statusItem = nil;
    }

    if (!showWindow && !self.statusItem) {
        NSImage *statusIcon = [NSImage imageNamed:@"MenuIcon"];
        statusIcon.template = YES;
        _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:28.0];
        _statusItem.button.image = statusIcon;
        _statusItem.menu = _statusMenu;
        [self updateIconVisibility];
        [self.window close];
    }
}

- (void)updateHelperStatus {
    if (self.helperService.status == SMAppServiceStatusEnabled
        && !self.helperConnection) {
        [self connectXPC];
        [self.helperStatusTimer invalidate];
        self.helperStatusTimer = nil;
        [self updateAWDLMode];

        if (_needsRegisterAtLogin) {
            _needsRegisterAtLogin = NO;
            [self setStartAtLogin:YES];
        }
    } else if (!self.helperStatusTimer) {
        // Set up a timer to poll the status on a regular interval until the helper is enabled.
        // There's no notification or kvo for the status property on SMAppService, so this is the
        // best we can do to know if the user changes it in System Settings.
        self.helperStatusTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updateHelperStatus) userInfo:nil repeats:YES];
        self.helperStatusTimer.tolerance = 1.0;
    }

    [self updateHelperStatusUI];
}

- (void)connectXPC {
    os_log_debug(LOG, "Connect XPC");
    self.helperConnection = [[NSXPCConnection alloc] initWithMachServiceName:@"com.jh.xpc.AWDLControl.Helper" options:0];
    self.helperConnection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(HelperProtocol)];
    self.helperConnection.interruptionHandler = ^{
        os_log_error(LOG, "Helper Connection Interrupted");
    };
    self.helperConnection.invalidationHandler = ^{
        os_log_error(LOG, "Helper Connection Invalidated");
    };
    [self.helperConnection activate];
    _helperConnectionTimer = [NSTimer scheduledTimerWithTimeInterval:10.0 target:self selector:@selector(helperConnectionTimerFired:) userInfo:nil repeats:NO];
    __weak typeof(self) weakSelf = self;
    [self.helperConnection.remoteObjectProxy checkinWithReply:^(BOOL ok) {
        os_log_debug(LOG, "Received checkin completion");
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleCheckinReply];
        });
    }];
    [self updateAWDLMode];
}

- (void)helperConnectionTimerFired:(NSTimer *)timer {
    self.helperConnectionTimer = nil;
    self.receivedHelperCheckinReply = NO;
    [self.helperConnection invalidate];
    self.helperConnection = nil;

    self.reregisterCount++;

    // If we get here, that means the helper never checked in.
    // This is really a macOS bug, since the SMAppService
    // shouldn't have reported the helper as registered but not launched it.

    if (self.reregisterCount > 1) {
        NSAlert *alert = [NSAlert new];
        alert.alertStyle = NSAlertStyleCritical;
        alert.messageText = @"Unable to communicate with helper";
        NSString *appName = [[NSBundle mainBundle] infoDictionary][(__bridge NSString *)kCFBundleNameKey];
        alert.informativeText = [NSString stringWithFormat:
                                 @"Try disabling the %@ background item in System Settings and then re-launch %@.\n\n"
                                 @"If you see this error repeatedly, delete the app, reboot your system, and re-install the app.", appName, appName];
        [alert addButtonWithTitle:@"System Settings"];
        [NSApp activateIgnoringOtherApps:YES];
        [alert runModal];
        [SMAppService openSystemSettingsLoginItems];
        [NSApp terminate:nil];
    }

    os_log_error(LOG, "Helper connection timed out. Will try re-registering the helper.");
    [self.helperService unregisterWithCompletionHandler:^(NSError * _Nullable error) {
        if (error) {
            os_log_error(LOG, "Helper unregister error: %@", error);
        } else {
            os_log_info(LOG, "Re-presenting helper registration UI");
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateHelperStatusUI];
        });
    }];
}

- (void)handleCheckinReply {
    [self.helperConnectionTimer invalidate];
    self.helperConnectionTimer = nil;
    self.receivedHelperCheckinReply = YES;
}

@end

@implementation NSImage (MenuExtras)

- (NSImage *)menuItemImage {
    NSImage *img = [self copy];
    img.size = NSMakeSize(16, 16);
    return img;
}

@end
