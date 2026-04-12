/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * Syphon Filter: attach to any OBS source to send that source's
 * video to other applications via Syphon. Uses the GPU-efficient
 * path: renders the parent source to a texrender, then copies the
 * texture into Syphon's IOSurface via gs_copy_texture.
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <obs-module.h>
#import "plugin-support.h"
#import "syphon-obs-server.h"

/* ── Data ─────────────────────────────────────────────────────────── */

struct syphon_filter_data {
	obs_source_t *source;
	SyphonOBSServer *server;
	gs_texrender_t *texrender;

	char *server_name;
	uint32_t width;
	uint32_t height;
	bool active;
	bool rendering;
};

/* ── Offscreen render callback ────────────────────────────────────── */

static void syphon_filter_offscreen_render(void *param, uint32_t cx,
					   uint32_t cy)
{
	UNUSED_PARAMETER(cx);
	UNUSED_PARAMETER(cy);

	struct syphon_filter_data *data = param;
	if (!data->active || !data->server || data->rendering)
		return;

	obs_source_t *target = obs_filter_get_target(data->source);
	obs_source_t *parent = obs_filter_get_parent(data->source);
	if (!target || !parent)
		return;

	/* Only render when the parent source is actually showing */
	if (!obs_source_showing(parent))
		return;

	uint32_t width = obs_source_get_base_width(target);
	uint32_t height = obs_source_get_base_height(target);
	if (width == 0 || height == 0)
		return;

	data->width = width;
	data->height = height;

	gs_texrender_reset(data->texrender);
	if (!gs_texrender_begin(data->texrender, width, height))
		return;

	/* Prevent re-entrancy if the source triggers another render */
	data->rendering = true;

	struct vec4 clear_color;
	vec4_zero(&clear_color);
	gs_clear(GS_CLEAR_COLOR, &clear_color, 0.0f, 0);
	/* Flip Y: Syphon expects bottom-up (OpenGL convention),
	 * but OBS renders top-down. Swapping top/bottom corrects this. */
	gs_ortho(0.0f, (float)width, (float)height, 0.0f, -100.0f, 100.0f);

	gs_blend_state_push();
	gs_blend_function(GS_BLEND_ONE, GS_BLEND_ZERO);
	obs_source_video_render(target);
	gs_blend_state_pop();

	gs_texrender_end(data->texrender);

	gs_texture_t *tex = gs_texrender_get_texture(data->texrender);
	if (tex) {
		[data->server publishTexture:tex width:width height:height];
	}

	data->rendering = false;
}

/* ── Filter callbacks ─────────────────────────────────────────────── */

static const char *syphon_filter_get_name(void *unused)
{
	UNUSED_PARAMETER(unused);
	return obs_module_text("SyphonFilter");
}

static void syphon_filter_start_server(struct syphon_filter_data *data)
{
	if (data->server)
		return;

	const char *name = data->server_name;
	if (!name || !*name) {
		/* Default: use the parent source name */
		obs_source_t *parent = obs_filter_get_parent(data->source);
		if (parent)
			name = obs_source_get_name(parent);
		if (!name || !*name)
			name = "OBS Source";
	}

	data->server =
		[[SyphonOBSServer alloc] initWithName:@(name) options:nil];

	if (data->server) {
		syphon_log(LOG_INFO, "Syphon filter server started: %s",
			   name);
	}
}

static void syphon_filter_stop_server(struct syphon_filter_data *data)
{
	if (!data->server)
		return;

	[data->server destroyGraphicsResources];
	[data->server stop];
	data->server = nil;
	syphon_log(LOG_INFO, "Syphon filter server stopped");
}

static void *syphon_filter_create(obs_data_t *settings, obs_source_t *source)
{
	struct syphon_filter_data *data =
		bzalloc(sizeof(struct syphon_filter_data));
	data->source = source;
	data->active = false;
	data->rendering = false;

	const char *name = obs_data_get_string(settings, "server_name");
	data->server_name = name && *name ? bstrdup(name) : NULL;

	obs_enter_graphics();
	data->texrender = gs_texrender_create(GS_BGRA, GS_ZS_NONE);
	obs_leave_graphics();

	return data;
}

static void syphon_filter_destroy(void *param)
{
	struct syphon_filter_data *data = param;
	if (!data)
		return;

	if (data->active) {
		obs_remove_main_render_callback(syphon_filter_offscreen_render,
						data);
		data->active = false;
	}

	obs_enter_graphics();
	syphon_filter_stop_server(data);
	if (data->texrender)
		gs_texrender_destroy(data->texrender);
	obs_leave_graphics();

	bfree(data->server_name);
	bfree(data);
}

static void syphon_filter_update(void *param, obs_data_t *settings)
{
	struct syphon_filter_data *data = param;
	const char *name = obs_data_get_string(settings, "server_name");

	bfree(data->server_name);
	data->server_name = (name && *name) ? bstrdup(name) : NULL;

	/* Restart the server if it's running (name may have changed) */
	if (data->active && data->server) {
		obs_enter_graphics();
		syphon_filter_stop_server(data);
		obs_leave_graphics();
		syphon_filter_start_server(data);
	}
}

static void syphon_filter_video_render(void *param, gs_effect_t *effect)
{
	UNUSED_PARAMETER(effect);
	struct syphon_filter_data *data = param;

	/* Pass video through unchanged — the actual Syphon publishing
	 * happens in the offscreen render callback */
	obs_source_skip_video_filter(data->source);
}

static void syphon_filter_activate(void *param)
{
	struct syphon_filter_data *data = param;

	syphon_filter_start_server(data);
	obs_add_main_render_callback(syphon_filter_offscreen_render, data);
	data->active = true;
}

static void syphon_filter_deactivate(void *param)
{
	struct syphon_filter_data *data = param;

	data->active = false;
	obs_remove_main_render_callback(syphon_filter_offscreen_render, data);

	obs_enter_graphics();
	syphon_filter_stop_server(data);
	obs_leave_graphics();
}

static obs_properties_t *syphon_filter_get_properties(void *param)
{
	UNUSED_PARAMETER(param);

	obs_properties_t *props = obs_properties_create();

	obs_properties_add_text(
		props, "server_name",
		obs_module_text("SyphonFilter.ServerName"),
		OBS_TEXT_DEFAULT);

	return props;
}

static void syphon_filter_get_defaults(obs_data_t *settings)
{
	obs_data_set_default_string(settings, "server_name", "");
}

static uint32_t syphon_filter_get_width(void *param)
{
	struct syphon_filter_data *data = param;
	return data->width;
}

static uint32_t syphon_filter_get_height(void *param)
{
	struct syphon_filter_data *data = param;
	return data->height;
}

/* ── Registration ─────────────────────────────────────────────────── */

struct obs_source_info create_syphon_filter_info(void)
{
	struct obs_source_info info = {0};

	info.id = "syphon_filter";
	info.type = OBS_SOURCE_TYPE_FILTER;
	info.output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_SRGB;
	info.get_name = syphon_filter_get_name;
	info.create = syphon_filter_create;
	info.destroy = syphon_filter_destroy;
	info.update = syphon_filter_update;
	info.video_render = syphon_filter_video_render;
	info.activate = syphon_filter_activate;
	info.deactivate = syphon_filter_deactivate;
	info.get_properties = syphon_filter_get_properties;
	info.get_defaults = syphon_filter_get_defaults;
	info.get_width = syphon_filter_get_width;
	info.get_height = syphon_filter_get_height;

	return info;
}
