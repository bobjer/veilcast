#import "../include/veilcast.h"
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

@interface SyphonMetalServer : NSObject
- (nullable instancetype)initWithName:(nullable NSString *)name device:(id<MTLDevice>)device options:(nullable NSDictionary *)options;
@property (readonly) BOOL hasClients;
@property (readonly) NSDictionary *serverDescription;
- (void)publishFrameTexture:(id<MTLTexture>)texture onCommandBuffer:(id<MTLCommandBuffer>)commandBuffer imageRegion:(NSRect)region flipped:(BOOL)flipped;
- (void)stop;
@end
FOUNDATION_EXPORT NSString *const SyphonServerDescriptionUUIDKey;
FOUNDATION_EXPORT NSString *const SyphonServerDescriptionAppNameKey;
