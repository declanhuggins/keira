// SPDX-License-Identifier: MIT
#import <notify.h>
#import <QuartzCore/QuartzCore.h>

// ExtensionFoundation provides the peer identity on the connection wrapper.
@interface NSXPCConnection (KeiraPeer)
@property(nonatomic, readonly) audit_token_t auditToken;
@end

// Only the QuartzCore methods needed to publish a layer tree to CALayerHost.
@interface CAContext : NSObject
+ (nullable instancetype)remoteContextWithOptions:(NSDictionary<NSString *, id> * _Nonnull)options NS_SWIFT_NAME(remoteContext(withOptions:));
@property(nonatomic, strong, nullable) CALayer *layer;
@property(nonatomic, readonly) uint32_t contextId;
@end
