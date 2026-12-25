//
//  VideoDecoderRenderer.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import AVFoundation;

#import "ConnectionCallbacks.h"

#include "Limelight.h"

@interface VideoDecoderRenderer : NSObject

- (id)initWithView:(UIView*)view callbacks:(id<ConnectionCallbacks>)callbacks useFramePacing:(BOOL)useFramePacing;

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate;
- (void)start;
- (void)stop;
- (void)setHdrMode:(BOOL)enabled;
// A second layer that gets every frame too (the zoom mode's minimap); pass nil to stop
+ (void)setMirrorLayer:(AVSampleBufferDisplayLayer *)layer;
// Another one: the copy of the stream on an external screen while the phone shows the stream too
+ (void)setScreenMirrorLayer:(AVSampleBufferDisplayLayer *)layer;
// Every layer that gets a copy of the frames now (either of the two above)
+ (NSArray<AVSampleBufferDisplayLayer *> *)mirrorLayers;
// NO: frames still arrive (and still go to the mirror layer) but are not given to the stream's own
// layer, so nothing is decoded for it (the companion-only layout, the stream hidden). Back to YES, the
// layer waits for the next full frame; the caller asks the host for one.
+ (void)setPresenting:(BOOL)presenting;

- (int)submitDecodeBuffer:(unsigned char *)data length:(int)length bufferType:(int)bufferType decodeUnit:(PDECODE_UNIT)du;

@end
