/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * Syphon Output: sends the full OBS program canvas to other applications
 * via Syphon. Uses the raw_video callback (CPU path) so it works
 * regardless of the active OBS graphics backend.
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <obs-module.h>
#import <obs-frontend-api.h>
#import "plugin-support.h"
#import "syphon-obs-server.h"

/* ── Data ─────────────────────────────────────────────────────────── */

struct syphon_output_data {
	obs_output_t *output;
	SyphonOBSServer *server;
	bool active;
};

/* ── Helpers ──────────────────────────────────────────────────────── */

static const char *syphon_output_get_server_name(obs_data_t *settings)
{
	const char *name = obs_data_get_string(settings, "server_name");
	if (!name || !*name)
		name = "OBS Studio";
	return name;
}

/* ── Output callbacks ─────────────────────────────────────────────── */

static const char *syphon_output_get_name(void *unused)
{
	UNUSED_PARAMETER(unused);
	return obs_module_text("SyphonOutput");
}

static void *syphon_output_create(obs_data_t *settings, obs_output_t *output)
{
	struct syphon_output_data *data =
		bzalloc(sizeof(struct syphon_output_data));
	data->output = output;
	data->active = false;

	UNUSED_PARAMETER(settings);
	return data;
}

static void syphon_output_destroy(void *param)
{
	struct syphon_output_data *data = param;
	if (!data)
		return;

	if (data->server) {
		obs_enter_graphics();
		[data->server destroyGraphicsResources];
		obs_leave_graphics();
		[data->server stop];
		data->server = nil;
	}

	bfree(data);
}

static bool syphon_output_start(void *param)
{
	struct syphon_output_data *data = param;
	obs_data_t *settings = obs_output_get_settings(data->output);
	const char *name = syphon_output_get_server_name(settings);

	data->server =
		[[SyphonOBSServer alloc] initWithName:@(name) options:nil];
	obs_data_release(settings);

	if (!data->server) {
		syphon_log(LOG_ERROR,
			   "Failed to create Syphon server for output");
		return false;
	}

	struct video_scale_info vsi = {0};
	vsi.format = VIDEO_FORMAT_BGRA;
	obs_output_set_video_conversion(data->output, &vsi);

	data->active = true;
	obs_output_begin_data_capture(data->output, OBS_OUTPUT_VIDEO);

	syphon_log(LOG_INFO, "Syphon output started: %s", name);
	return true;
}

static void syphon_output_stop(void *param, uint64_t ts)
{
	struct syphon_output_data *data = param;
	UNUSED_PARAMETER(ts);

	data->active = false;
	obs_output_end_data_capture(data->output);

	if (data->server) {
		obs_enter_graphics();
		[data->server destroyGraphicsResources];
		obs_leave_graphics();
		[data->server stop];
		data->server = nil;
	}

	syphon_log(LOG_INFO, "Syphon output stopped");
}

static void syphon_output_raw_video(void *param, struct video_data *frame)
{
	struct syphon_output_data *data = param;
	if (!data->active || !data->server)
		return;

	struct obs_video_info ovi;
	if (!obs_get_video_info(&ovi))
		return;

	[data->server publishFrameData:frame->data[0]
			       linesize:frame->linesize[0]
				  width:ovi.output_width
				 height:ovi.output_height];
}

static void syphon_output_update(void *param, obs_data_t *settings)
{
	struct syphon_output_data *data = param;

	/* If the server is running and the name changed, restart it */
	if (data->active && data->server) {
		syphon_output_stop(data, 0);
		syphon_output_start(data);
	}

	UNUSED_PARAMETER(settings);
}

static obs_properties_t *syphon_output_get_properties(void *param)
{
	UNUSED_PARAMETER(param);

	obs_properties_t *props = obs_properties_create();

	obs_properties_add_text(props, "server_name",
				obs_module_text("SyphonOutput.ServerName"),
				OBS_TEXT_DEFAULT);

	return props;
}

static void syphon_output_get_defaults(obs_data_t *settings)
{
	obs_data_set_default_string(settings, "server_name", "OBS Studio");
}

/* ── Registration ─────────────────────────────────────────────────── */

struct obs_output_info create_syphon_output_info(void)
{
	struct obs_output_info info = {0};

	info.id = "syphon_output";
	info.flags = OBS_OUTPUT_VIDEO;
	info.get_name = syphon_output_get_name;
	info.create = syphon_output_create;
	info.destroy = syphon_output_destroy;
	info.start = syphon_output_start;
	info.stop = syphon_output_stop;
	info.raw_video = syphon_output_raw_video;
	info.update = syphon_output_update;
	info.get_properties = syphon_output_get_properties;
	info.get_defaults = syphon_output_get_defaults;

	return info;
}

/* ── Output singleton + Tools menu integration ────────────────────── */

static obs_output_t *syphon_output_instance = NULL;

void syphon_output_create_instance(void)
{
	obs_data_t *settings = obs_data_create();
	syphon_output_instance =
		obs_output_create("syphon_output", "Syphon Output",
				  settings, NULL);
	obs_data_release(settings);
}

void syphon_output_destroy_instance(void)
{
	if (syphon_output_instance) {
		if (obs_output_active(syphon_output_instance))
			obs_output_stop(syphon_output_instance);
		obs_output_release(syphon_output_instance);
		syphon_output_instance = NULL;
	}
}

void syphon_output_toggle(void)
{
	if (!syphon_output_instance)
		return;

	if (obs_output_active(syphon_output_instance)) {
		obs_output_stop(syphon_output_instance);
		syphon_log(LOG_INFO, "Syphon output toggled OFF");
	} else {
		obs_output_start(syphon_output_instance);
		syphon_log(LOG_INFO, "Syphon output toggled ON");
	}
}

bool syphon_output_is_active(void)
{
	return syphon_output_instance &&
	       obs_output_active(syphon_output_instance);
}

void syphon_output_auto_start(void)
{
	if (!syphon_output_instance)
		return;

	obs_data_t *settings =
		obs_output_get_settings(syphon_output_instance);
	bool auto_start = obs_data_get_bool(settings, "auto_start");
	obs_data_release(settings);

	if (auto_start && !obs_output_active(syphon_output_instance)) {
		obs_output_start(syphon_output_instance);
		syphon_log(LOG_INFO, "Syphon output auto-started");
	}
}
