/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * SyphonOBSServer: SyphonServerBase subclass that publishes OBS textures
 * via IOSurface. Backend-agnostic — works with both Metal and OpenGL.
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Syphon/Syphon.h>
#import <Syphon/SyphonSubclassing.h>
#import <obs-module.h>

@interface SyphonOBSServer : SyphonServerBase

/*
 * GPU path — publish an OBS gs_texture_t directly.
 * Copies from the OBS texture into Syphon's IOSurface via gs_copy_texture.
 * MUST be called within the OBS graphics context (render callback or
 * between obs_enter_graphics / obs_leave_graphics).
 */
- (void)publishTexture:(gs_texture_t *)texture
                  width:(size_t)width
                 height:(size_t)height;

/*
 * CPU path — publish raw BGRA pixel data.
 * Copies pixel data into Syphon's IOSurface via memcpy.
 * Can be called from any thread (no OBS graphics context needed).
 */
- (void)publishFrameData:(const uint8_t *)data
                 linesize:(uint32_t)linesize
                    width:(size_t)width
                   height:(size_t)height
                  flipped:(BOOL)flipped;

/*
 * Destroy OBS graphics resources (gs_texture_t).
 * Must be called within the OBS graphics context before dealloc.
 */
- (void)destroyGraphicsResources;

@end
