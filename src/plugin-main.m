/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * Plugin entry point. Registers Syphon components:
 *   - Syphon Output  (OBS canvas → other apps, via Tools menu)
 *   - Syphon Filter  (per-source → other apps)
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import <obs-module.h>
#import <obs-frontend-api.h>
#import "plugin-support.h"

OBS_DECLARE_MODULE()
OBS_MODULE_AUTHOR("Ryan Rotella")
OBS_MODULE_USE_DEFAULT_LOCALE("obs-syphon", "en-US")

/* ── Factory function declarations ────────────────────────────────── */

extern struct obs_output_info create_syphon_output_info(void);
extern struct obs_source_info create_syphon_filter_info(void);

/* Output singleton management (defined in syphon-output.m) */
extern void syphon_output_create_instance(void);
extern void syphon_output_destroy_instance(void);
extern void syphon_output_auto_start(void);

/* Settings panel (defined in syphon-settings.m) */
extern void syphon_settings_show(void);
extern void syphon_settings_destroy(void);

/* ── Info structs ─────────────────────────────────────────────────── */

static struct obs_output_info syphon_output_info;
static struct obs_source_info syphon_filter_info;

/* ── Tools menu callback ──────────────────────────────────────────── */

static void syphon_tools_menu_clicked(void *param)
{
	UNUSED_PARAMETER(param);
	syphon_settings_show();
}

/* ── Frontend event callback ──────────────────────────────────────── */

static void syphon_frontend_event(enum obs_frontend_event event, void *param)
{
	UNUSED_PARAMETER(param);

	switch (event) {
	case OBS_FRONTEND_EVENT_FINISHED_LOADING:
		syphon_output_auto_start();
		break;
	case OBS_FRONTEND_EVENT_EXIT:
		syphon_settings_destroy();
		syphon_output_destroy_instance();
		break;
	default:
		break;
	}
}

/* ── Module lifecycle ─────────────────────────────────────────────── */

bool obs_module_load(void)
{
	syphon_log(LOG_INFO, "obs-syphon v" OBS_SYPHON_VERSION " loading");

	/* Register the Syphon output type */
	syphon_output_info = create_syphon_output_info();
	obs_register_output(&syphon_output_info);

	/* Register the Syphon filter type */
	syphon_filter_info = create_syphon_filter_info();
	obs_register_source(&syphon_filter_info);

	/* Create the output singleton */
	syphon_output_create_instance();

	/* Add "Syphon Output" to the Tools menu */
	obs_frontend_add_tools_menu_item(
		obs_module_text("SyphonOutput"),
		syphon_tools_menu_clicked, NULL);

	/* Listen for frontend events (auto-start, clean shutdown) */
	obs_frontend_add_event_callback(syphon_frontend_event, NULL);

	syphon_log(LOG_INFO, "obs-syphon loaded successfully");
	return true;
}

void obs_module_unload(void)
{
	syphon_settings_destroy();
	syphon_output_destroy_instance();
	syphon_log(LOG_INFO, "obs-syphon unloaded");
}

const char *obs_module_name(void)
{
	return "obs-syphon";
}

const char *obs_module_description(void)
{
	return "Syphon video sharing for macOS — send OBS video to "
	       "other applications on the same machine";
}
