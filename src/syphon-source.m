/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * Syphon Source: receives video from another application via Syphon
 * and presents it as an OBS source. Uses SyphonClientBase subclass
 * with IOSurface for zero-copy, backend-agnostic frame sharing.
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <obs-module.h>
#import <IOSurface/IOSurface.h>
#import <Syphon/Syphon.h>
#import <Syphon/SyphonSubclassing.h>
#import "plugin-support.h"

/* ── SyphonOBSClient: IOSurface-based Syphon client ──────────────── */

@interface SyphonOBSClient : SyphonClientBase {
	BOOL _newFrameReady;
}
- (BOOL)newFrameReady;
- (void)clearNewFrame;
@end

@implementation SyphonOBSClient

- (void)invalidateFrame
{
	@synchronized(self) {
		_newFrameReady = YES;
	}
}

- (BOOL)newFrameReady
{
	@synchronized(self) {
		return _newFrameReady;
	}
}

- (void)clearNewFrame
{
	@synchronized(self) {
		_newFrameReady = NO;
	}
}

@end

/* ── Source data ───────────────────────────────────────────────────── */

struct syphon_source_data {
	obs_source_t *source;
	SyphonOBSClient *client;
	gs_texture_t *texture;

	char *server_uuid;
	bool allow_transparency;

	uint32_t width;
	uint32_t height;
	bool active;

	/* Notification observer tokens (for cleanup) */
	id announce_observer;
	id retire_observer;
};

/* ── Server discovery helpers ─────────────────────────────────────── */

static NSDictionary *find_server_by_uuid(const char *uuid)
{
	if (!uuid || !*uuid)
		return nil;

	NSString *target = @(uuid);
	NSArray *servers =
		[[SyphonServerDirectory sharedDirectory] servers];

	for (NSDictionary *desc in servers) {
		NSString *serverUUID =
			desc[SyphonServerDescriptionUUIDKey];
		if ([serverUUID isEqualToString:target])
			return desc;
	}
	return nil;
}

static NSString *server_display_name(NSDictionary *desc)
{
	NSString *appName = desc[SyphonServerDescriptionAppNameKey] ?: @"?";
	NSString *srvName = desc[SyphonServerDescriptionNameKey] ?: @"";

	if (srvName.length > 0)
		return [NSString stringWithFormat:@"%@ — %@", appName,
						  srvName];
	return appName;
}

/* ── Client lifecycle ─────────────────────────────────────────────── */

static void connect_to_server(struct syphon_source_data *data,
			      NSDictionary *desc)
{
	if (data->client) {
		[data->client stop];
		data->client = nil;
	}

	if (!desc)
		return;

	data->client = [[SyphonOBSClient alloc]
		initWithServerDescription:desc
				  options:nil
			  newFrameHandler:nil];

	if (data->client) {
		NSString *name = server_display_name(desc);
		syphon_log(LOG_INFO, "Connected to Syphon server: %s",
			   name.UTF8String);
	} else {
		syphon_log(LOG_WARNING,
			   "Failed to connect to Syphon server");
	}
}

/* ── Notification observers for server announce/retire ────────────── */

static void on_server_announce(struct syphon_source_data *data)
{
	/* If we have a target UUID but no client, try reconnecting */
	if (data->server_uuid && !data->client) {
		NSDictionary *desc = find_server_by_uuid(data->server_uuid);
		if (desc)
			connect_to_server(data, desc);
	}
}

static void on_server_retire(struct syphon_source_data *data)
{
	if (!data->client)
		return;

	/* Check if our server is still valid */
	if (!data->client.isValid) {
		syphon_log(LOG_INFO, "Syphon server retired, disconnecting");
		[data->client stop];
		data->client = nil;
	}
}

/* ── Source callbacks ─────────────────────────────────────────────── */

static const char *syphon_source_get_name(void *unused)
{
	UNUSED_PARAMETER(unused);
	return obs_module_text("SyphonSource");
}

static void *syphon_source_create(obs_data_t *settings, obs_source_t *source)
{
	struct syphon_source_data *data =
		bzalloc(sizeof(struct syphon_source_data));
	data->source = source;

	const char *uuid = obs_data_get_string(settings, "server_uuid");
	data->server_uuid = (uuid && *uuid) ? bstrdup(uuid) : NULL;
	data->allow_transparency =
		obs_data_get_bool(settings, "allow_transparency");

	/* Observe Syphon server announcements for auto-reconnect */
	data->announce_observer = [[NSNotificationCenter defaultCenter]
		addObserverForName:SyphonServerAnnounceNotification
			    object:nil
			     queue:[NSOperationQueue mainQueue]
			usingBlock:^(NSNotification *note) {
				UNUSED_PARAMETER(note);
				on_server_announce(data);
			}];

	data->retire_observer = [[NSNotificationCenter defaultCenter]
		addObserverForName:SyphonServerRetireNotification
			    object:nil
			     queue:[NSOperationQueue mainQueue]
			usingBlock:^(NSNotification *note) {
				UNUSED_PARAMETER(note);
				on_server_retire(data);
			}];

	/* Try connecting immediately */
	if (data->server_uuid) {
		NSDictionary *desc = find_server_by_uuid(data->server_uuid);
		if (desc)
			connect_to_server(data, desc);
	}

	return data;
}

static void syphon_source_destroy(void *param)
{
	struct syphon_source_data *data = param;
	if (!data)
		return;

	if (data->announce_observer) {
		[[NSNotificationCenter defaultCenter]
			removeObserver:data->announce_observer];
		data->announce_observer = nil;
	}
	if (data->retire_observer) {
		[[NSNotificationCenter defaultCenter]
			removeObserver:data->retire_observer];
		data->retire_observer = nil;
	}

	if (data->client) {
		[data->client stop];
		data->client = nil;
	}

	obs_enter_graphics();
	if (data->texture) {
		gs_texture_destroy(data->texture);
		data->texture = NULL;
	}
	obs_leave_graphics();


	bfree(data->server_uuid);
	bfree(data);
}

static void syphon_source_update(void *param, obs_data_t *settings)
{
	struct syphon_source_data *data = param;

	const char *uuid = obs_data_get_string(settings, "server_uuid");
	data->allow_transparency =
		obs_data_get_bool(settings, "allow_transparency");

	/* Check if the server selection changed */
	bool uuid_changed = false;
	if (!data->server_uuid && uuid && *uuid)
		uuid_changed = true;
	else if (data->server_uuid && (!uuid || !*uuid))
		uuid_changed = true;
	else if (data->server_uuid && uuid &&
		 strcmp(data->server_uuid, uuid) != 0)
		uuid_changed = true;

	if (uuid_changed) {
		bfree(data->server_uuid);
		data->server_uuid =
			(uuid && *uuid) ? bstrdup(uuid) : NULL;

		NSDictionary *desc = find_server_by_uuid(data->server_uuid);
		connect_to_server(data, desc);

		/* Clear old texture on server change */
		obs_enter_graphics();
		if (data->texture) {
			gs_texture_destroy(data->texture);
			data->texture = NULL;
		}
		obs_leave_graphics();
	
	}
}

static void syphon_source_video_tick(void *param, float seconds)
{
	UNUSED_PARAMETER(seconds);
	struct syphon_source_data *data = param;

	if (!data->client || ![data->client newFrameReady])
		return;

	/* newSurface returns a retained IOSurface — caller must CFRelease */
	IOSurfaceRef surface = [data->client newSurface];
	if (!surface)
		return;

	uint32_t w = (uint32_t)IOSurfaceGetWidth(surface);
	uint32_t h = (uint32_t)IOSurfaceGetHeight(surface);
	bool size_changed = (w != data->width || h != data->height);
	data->width = w;
	data->height = h;

	/* Recreate texture on first frame or when resolution changes;
	 * otherwise just rebind to pick up the new surface contents */
	if (!data->texture || size_changed) {
		if (data->texture)
			gs_texture_destroy(data->texture);
		data->texture = gs_texture_create_from_iosurface(surface);
	} else {
		gs_texture_rebind_iosurface(data->texture, surface);
	}

	CFRelease(surface);
	[data->client clearNewFrame];
}

static void syphon_source_video_render(void *param, gs_effect_t *effect)
{
	struct syphon_source_data *data = param;

	if (!data->texture)
		return;

	const char *tech_name = data->allow_transparency
					? "Draw"
					: "DrawOpaque";

	gs_effect_t *draw_effect = obs_get_base_effect(OBS_EFFECT_DEFAULT);
	const bool srgb = gs_get_linear_srgb();
	const bool previous_srgb = gs_framebuffer_srgb_enabled();
	gs_enable_framebuffer_srgb(srgb);

	gs_eparam_t *image_param =
		gs_effect_get_param_by_name(draw_effect, "image");
	if (srgb)
		gs_effect_set_texture_srgb(image_param, data->texture);
	else
		gs_effect_set_texture(image_param, data->texture);

	gs_technique_t *tech =
		gs_effect_get_technique(draw_effect, tech_name);
	gs_technique_begin(tech);
	gs_technique_begin_pass(tech, 0);
	gs_draw_sprite(data->texture, 0, data->width, data->height);
	gs_technique_end_pass(tech);
	gs_technique_end(tech);

	gs_enable_framebuffer_srgb(previous_srgb);

	UNUSED_PARAMETER(effect);
}

static uint32_t syphon_source_get_width(void *param)
{
	struct syphon_source_data *data = param;
	return data->width;
}

static uint32_t syphon_source_get_height(void *param)
{
	struct syphon_source_data *data = param;
	return data->height;
}

static obs_properties_t *syphon_source_get_properties(void *param)
{
	UNUSED_PARAMETER(param);

	obs_properties_t *props = obs_properties_create();

	/* Server selection dropdown */
	obs_property_t *list = obs_properties_add_list(
		props, "server_uuid",
		obs_module_text("SyphonSource.ServerList"),
		OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_STRING);

	/* Add "None" option */
	obs_property_list_add_string(
		list, obs_module_text("SyphonSource.ServerList.None"), "");

	/* Populate with available Syphon servers */
	NSArray *servers =
		[[SyphonServerDirectory sharedDirectory] servers];

	for (NSDictionary *desc in servers) {
		NSString *uuid = desc[SyphonServerDescriptionUUIDKey];
		NSString *name = server_display_name(desc);

		obs_property_list_add_string(list, name.UTF8String,
					     uuid.UTF8String);
	}

	/* Transparency toggle */
	obs_properties_add_bool(
		props, "allow_transparency",
		obs_module_text("SyphonSource.AllowTransparency"));

	return props;
}

static void syphon_source_get_defaults(obs_data_t *settings)
{
	obs_data_set_default_string(settings, "server_uuid", "");
	obs_data_set_default_bool(settings, "allow_transparency", false);
}

static void syphon_source_activate(void *param)
{
	struct syphon_source_data *data = param;
	data->active = true;

	/* Try connecting if we have a target but no client */
	if (data->server_uuid && !data->client) {
		NSDictionary *desc = find_server_by_uuid(data->server_uuid);
		if (desc)
			connect_to_server(data, desc);
	}
}

static void syphon_source_deactivate(void *param)
{
	struct syphon_source_data *data = param;
	data->active = false;
}

/* ── Registration ─────────────────────────────────────────────────── */

struct obs_source_info create_syphon_source_info(void)
{
	struct obs_source_info info = {0};

	info.id = "syphon_source";
	info.type = OBS_SOURCE_TYPE_INPUT;
	info.output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW |
			    OBS_SOURCE_SRGB;
	info.get_name = syphon_source_get_name;
	info.create = syphon_source_create;
	info.destroy = syphon_source_destroy;
	info.update = syphon_source_update;
	info.activate = syphon_source_activate;
	info.deactivate = syphon_source_deactivate;
	info.video_tick = syphon_source_video_tick;
	info.video_render = syphon_source_video_render;
	info.get_width = syphon_source_get_width;
	info.get_height = syphon_source_get_height;
	info.get_properties = syphon_source_get_properties;
	info.get_defaults = syphon_source_get_defaults;

	return info;
}
