/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * Native macOS settings panel for the Syphon Output.
 * Uses AppKit (NSPanel) — no Qt dependency needed.
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <Cocoa/Cocoa.h>
#import <obs-module.h>
#import <obs-frontend-api.h>
#import <util/config-file.h>
#import "plugin-support.h"

/* ── Output management (from syphon-output.m) ─────────────────────── */

extern void syphon_output_toggle(void);
extern bool syphon_output_is_active(void);
extern void syphon_output_apply_settings(const char *name, bool flip);

/* ── Config helpers ───────────────────────────────────────────────── */

static const char *CONFIG_SECTION = "SyphonOutput";

static config_t *get_config(void)
{
	return obs_frontend_get_global_config();
}

static const char *config_server_name(void)
{
	config_t *cfg = get_config();
	const char *name = config_get_string(cfg, CONFIG_SECTION,
					     "server_name");
	return (name && *name) ? name : "OBS Studio";
}

static bool config_auto_start(void)
{
	return config_get_bool(get_config(), CONFIG_SECTION, "auto_start");
}

static bool config_flip(void)
{
	return config_get_bool(get_config(), CONFIG_SECTION, "flip");
}

static void syphon_config_save(const char *name, bool auto_start, bool flip)
{
	config_t *cfg = get_config();
	config_set_string(cfg, CONFIG_SECTION, "server_name", name);
	config_set_bool(cfg, CONFIG_SECTION, "auto_start", auto_start);
	config_set_bool(cfg, CONFIG_SECTION, "flip", flip);
	config_save_safe(cfg, "tmp", NULL);
}

/* ── Settings Panel Controller ────────────────────────────────────── */

@interface SyphonSettingsController : NSObject <NSWindowDelegate>

@property(strong) NSPanel *panel;
@property(strong) NSTextField *nameField;
@property(strong) NSButton *autoStartCheck;
@property(strong) NSButton *flipCheck;
@property(strong) NSButton *startStopButton;
@property(strong) NSTextField *statusLabel;
@property(strong) NSTimer *statusTimer;

+ (instancetype)shared;
- (void)show;

@end

@implementation SyphonSettingsController

+ (instancetype)shared
{
	static SyphonSettingsController *instance = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		instance = [[SyphonSettingsController alloc] init];
	});
	return instance;
}

- (instancetype)init
{
	self = [super init];
	if (self) {
		[self buildPanel];
	}
	return self;
}

- (void)buildPanel
{
	CGFloat panelW = 340;
	CGFloat panelH = 280;

	NSUInteger styleMask = NSWindowStyleMaskTitled |
			       NSWindowStyleMaskClosable |
			       NSWindowStyleMaskUtilityWindow;

	_panel = [[NSPanel alloc]
		initWithContentRect:NSMakeRect(0, 0, panelW, panelH)
			  styleMask:styleMask
			    backing:NSBackingStoreBuffered
			      defer:YES];
	_panel.title = @"Syphon Output";
	_panel.delegate = self;
	_panel.level = NSFloatingWindowLevel;
	_panel.hidesOnDeactivate = NO;
	[_panel center];

	NSView *content = _panel.contentView;
	CGFloat x = 20;
	CGFloat y = panelH - 40;
	CGFloat fieldW = panelW - 40;

	/* ── Header ──────────────────────────────────── */
	NSTextField *header = [NSTextField labelWithString:
		@"Send OBS video to other apps via Syphon"];
	header.frame = NSMakeRect(x, y, fieldW, 17);
	header.textColor = NSColor.secondaryLabelColor;
	header.font = [NSFont systemFontOfSize:11];
	[content addSubview:header];
	y -= 30;

	/* ── Server Name ─────────────────────────────── */
	NSTextField *nameLabel = [NSTextField labelWithString:@"Server Name"];
	nameLabel.frame = NSMakeRect(x, y, fieldW, 17);
	nameLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
	[content addSubview:nameLabel];
	y -= 24;

	_nameField = [[NSTextField alloc]
		initWithFrame:NSMakeRect(x, y, fieldW, 24)];
	_nameField.stringValue = @(config_server_name());
	_nameField.placeholderString = @"OBS Studio";
	_nameField.font = [NSFont systemFontOfSize:13];
	_nameField.bezelStyle = NSTextFieldRoundedBezel;
	[content addSubview:_nameField];
	y -= 32;

	/* ── Checkboxes ──────────────────────────────── */
	_autoStartCheck = [NSButton checkboxWithTitle:
		@"Start automatically when OBS launches"
		target:nil action:nil];
	_autoStartCheck.frame = NSMakeRect(x, y, fieldW, 18);
	_autoStartCheck.state = config_auto_start()
		? NSControlStateValueOn : NSControlStateValueOff;
	[content addSubview:_autoStartCheck];
	y -= 24;

	_flipCheck = [NSButton checkboxWithTitle:
		@"Flip image vertically"
		target:nil action:nil];
	_flipCheck.frame = NSMakeRect(x, y, fieldW, 18);
	_flipCheck.state = config_flip()
		? NSControlStateValueOn : NSControlStateValueOff;
	[content addSubview:_flipCheck];
	y -= 36;

	/* ── Separator ───────────────────────────────── */
	NSBox *separator = [[NSBox alloc]
		initWithFrame:NSMakeRect(x, y, fieldW, 1)];
	separator.boxType = NSBoxSeparator;
	[content addSubview:separator];
	y -= 28;

	/* ── Status ──────────────────────────────────── */
	_statusLabel = [NSTextField labelWithString:@"Status: Inactive"];
	_statusLabel.frame = NSMakeRect(x, y, fieldW, 17);
	_statusLabel.font = [NSFont systemFontOfSize:12];
	[content addSubview:_statusLabel];
	y -= 36;

	/* ── Buttons ─────────────────────────────────── */
	_startStopButton = [[NSButton alloc]
		initWithFrame:NSMakeRect(x, y, 120, 32)];
	_startStopButton.bezelStyle = NSBezelStyleRounded;
	_startStopButton.title = @"Start";
	_startStopButton.target = self;
	_startStopButton.action = @selector(startStopClicked:);
	[content addSubview:_startStopButton];

	NSButton *closeButton = [[NSButton alloc]
		initWithFrame:NSMakeRect(panelW - 100 - x, y, 100, 32)];
	closeButton.bezelStyle = NSBezelStyleRounded;
	closeButton.title = @"Close";
	closeButton.target = self;
	closeButton.action = @selector(closeClicked:);
	[content addSubview:closeButton];
}

- (void)show
{
	/* Refresh UI from config */
	_nameField.stringValue = @(config_server_name());
	_autoStartCheck.state = config_auto_start()
		? NSControlStateValueOn : NSControlStateValueOff;
	_flipCheck.state = config_flip()
		? NSControlStateValueOn : NSControlStateValueOff;

	[self updateStatus];

	/* Start a timer to poll status while panel is visible */
	_statusTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
		target:self selector:@selector(updateStatus)
		userInfo:nil repeats:YES];

	[_panel makeKeyAndOrderFront:nil];
}

- (void)updateStatus
{
	bool active = syphon_output_is_active();

	if (active) {
		_statusLabel.stringValue = [NSString stringWithFormat:
			@"● Broadcasting as \"%@\"",
			_nameField.stringValue];
		_statusLabel.textColor = NSColor.systemGreenColor;
		_startStopButton.title = @"Stop";
	} else {
		_statusLabel.stringValue = @"○ Inactive";
		_statusLabel.textColor = NSColor.secondaryLabelColor;
		_startStopButton.title = @"Start";
	}
}

- (void)saveSettings
{
	const char *name = _nameField.stringValue.UTF8String;
	bool autoStart = (_autoStartCheck.state == NSControlStateValueOn);
	bool flip = (_flipCheck.state == NSControlStateValueOn);

	syphon_config_save(name, autoStart, flip);

	/* Apply settings to running output if active */
	syphon_output_apply_settings(name, flip);
}

/* ── Actions ──────────────────────────────────────────────────────── */

- (void)startStopClicked:(id)sender
{
	UNUSED_PARAMETER(sender);

	/* Save settings before starting */
	[self saveSettings];
	syphon_output_toggle();

	/* Update UI after a brief delay for state to settle */
	dispatch_after(
		dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
		dispatch_get_main_queue(), ^{
			[self updateStatus];
		});
}

- (void)closeClicked:(id)sender
{
	UNUSED_PARAMETER(sender);
	[self saveSettings];
	[_panel orderOut:nil];
}

- (void)windowWillClose:(NSNotification *)notification
{
	UNUSED_PARAMETER(notification);
	[self saveSettings];
	[_statusTimer invalidate];
	_statusTimer = nil;
}

- (void)destroy
{
	[_statusTimer invalidate];
	_statusTimer = nil;
	[_panel orderOut:nil];
	_panel = nil;
}

@end

/* ── C interface (called from plugin-main.m) ──────────────────────── */

void syphon_settings_show(void)
{
	[[SyphonSettingsController shared] show];
}

void syphon_settings_destroy(void)
{
	[[SyphonSettingsController shared] destroy];
}

/* Accessors for other modules */
const char *syphon_config_server_name(void)
{
	return config_server_name();
}

bool syphon_config_auto_start(void)
{
	return config_auto_start();
}

bool syphon_config_flip(void)
{
	return config_flip();
}
