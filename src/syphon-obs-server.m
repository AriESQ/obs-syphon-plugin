/*
 * obs-syphon - Syphon integration for OBS Studio (macOS)
 *
 * SyphonOBSServer implementation.
 *
 * Uses the same IOSurface-based approach as SyphonMetalServer:
 * - newSurfaceForWidth:height: returns a retained IOSurface
 * - We write into it (via gs_copy_texture or memcpy)
 * - publish sends it to connected clients
 * - CFRelease when done with the surface reference
 *
 * Copyright (C) 2024-2026 Ryan Rotella
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#import "syphon-obs-server.h"
#import "plugin-support.h"
#import <string.h>

@implementation SyphonOBSServer {
	/* GPU path: OBS texture wrapping Syphon's IOSurface */
	gs_texture_t *_gpuTexture;
	size_t _gpuWidth;
	size_t _gpuHeight;

	/* CPU path: direct IOSurface reference for memcpy */
	IOSurfaceRef _cpuSurface;
	size_t _cpuWidth;
	size_t _cpuHeight;
}

- (instancetype)initWithName:(NSString *)name
		     options:(NSDictionary *)options
{
	self = [super initWithName:name options:options];
	if (self) {
		syphon_log(LOG_INFO, "Syphon server '%s' created",
			   name.UTF8String);
	}
	return self;
}

#pragma mark - GPU path (filter)

- (void)publishTexture:(gs_texture_t *)texture
		  width:(size_t)width
		 height:(size_t)height
{
	if (!texture || width == 0 || height == 0)
		return;

	/* Recreate the IOSurface-backed texture when dimensions change */
	BOOL sizeChanged =
		(width != _gpuWidth || height != _gpuHeight);
	if (sizeChanged || !_gpuTexture) {
		if (_gpuTexture) {
			gs_texture_destroy(_gpuTexture);
			_gpuTexture = NULL;
		}

		IOSurfaceRef surface =
			[self newSurfaceForWidth:width
					  height:height
					 options:nil];
		if (!surface)
			return;

		_gpuTexture = gs_texture_create_from_iosurface(surface);
		CFRelease(surface); /* gs_texture retains internally */

		_gpuWidth = width;
		_gpuHeight = height;
	}

	if (_gpuTexture) {
		gs_copy_texture(_gpuTexture, texture);
		[self publish];
	}
}

#pragma mark - CPU path (output)

- (void)publishFrameData:(const uint8_t *)data
		 linesize:(uint32_t)linesize
		    width:(size_t)width
		   height:(size_t)height
		 flipped:(BOOL)flipped
{
	if (!data || width == 0 || height == 0)
		return;

	/* Recreate the IOSurface when dimensions change */
	BOOL sizeChanged =
		(width != _cpuWidth || height != _cpuHeight);
	if (sizeChanged || !_cpuSurface) {
		if (_cpuSurface) {
			CFRelease(_cpuSurface);
			_cpuSurface = NULL;
		}

		_cpuSurface = [self newSurfaceForWidth:width
						height:height
					       options:nil];
		_cpuWidth = width;
		_cpuHeight = height;
	}

	if (!_cpuSurface)
		return;

	IOSurfaceLock(_cpuSurface, 0, NULL);

	void *baseAddr = IOSurfaceGetBaseAddress(_cpuSurface);
	size_t surfBytesPerRow = IOSurfaceGetBytesPerRow(_cpuSurface);
	size_t copyBytes = width * 4; /* BGRA = 4 bytes per pixel */

	if (flipped) {
		/* User requested inversion — reverse row order */
		for (size_t y = 0; y < height; y++) {
			memcpy((uint8_t *)baseAddr + y * surfBytesPerRow,
			       data + (height - 1 - y) * linesize,
			       copyBytes);
		}
	} else {
		/* Default: direct copy. OBS raw frames are top-down,
		 * which matches Syphon's expected orientation. */
		for (size_t y = 0; y < height; y++) {
			memcpy((uint8_t *)baseAddr + y * surfBytesPerRow,
			       data + y * linesize, copyBytes);
		}
	}

	IOSurfaceUnlock(_cpuSurface, 0, NULL);
	[self publish];
}

#pragma mark - Cleanup

- (void)destroyGraphicsResources
{
	if (_gpuTexture) {
		gs_texture_destroy(_gpuTexture);
		_gpuTexture = NULL;
	}
	_gpuWidth = 0;
	_gpuHeight = 0;
}

- (void)stop
{
	if (_cpuSurface) {
		CFRelease(_cpuSurface);
		_cpuSurface = NULL;
	}
	_cpuWidth = 0;
	_cpuHeight = 0;

	syphon_log(LOG_INFO, "Syphon server stopped");
	[super stop];
}

@end
