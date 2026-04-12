/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <obs-module.h>

#define OBS_SYPHON_VERSION "1.0.0"
#define OBS_SYPHON_LOG_PREFIX "[obs-syphon] "

#define syphon_log(level, msg, ...) \
	blog(level, OBS_SYPHON_LOG_PREFIX msg, ##__VA_ARGS__)
