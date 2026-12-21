//
//  XPCClient.m
//  AltStore
//
//  Created by s s on 2025/7/20.
//  Copyright © 2025 SideStore. All rights reserved.
//
#include "XPCServer.h"
#include "../LiveContainer/utils.h"
#include "../LiveContainer/LCSharedUtils.h"
@import UIKit;

@interface SideStoreClient(Swift)
- (void)performRefreshForRealWithIdentifier:(NSString*)identifier
                            mangledTypeName:(NSString*)mangledTypeName
                                     server:(id <RefreshServer> _Nonnull)server;

@end

static LiveProcessSideStoreHandler* handler = nil;

// akimbo hub: HubBridge lives in the (forked) SideStore binary; reached by name, no link dependency
@interface NSObject (AkimboHubBridge)
+ (id)shared;
- (void)handleJSON:(NSString*)command args:(NSString*)args reply:(void (^)(NSString*))reply;
- (void)setEventSink:(void (^)(NSString*))sink;
@end

static id AkimboHubBridge(void) {
    Class cls = NSClassFromString(@"HubBridge");
    if (!cls || ![cls respondsToSelector:@selector(shared)]) return nil;
    id bridge = [cls shared];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if ([bridge respondsToSelector:@selector(setEventSink:)]) {
            [bridge setEventSink:^(NSString* json) {
                [handler.server hubEvent:json];
            }];
        }
    });
    return bridge;
}
void installSideStoreHooks(void);

@implementation SideStoreClient

+ (SideStoreClient*)shared {
    static SideStoreClient* sharedClient = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedClient = [SideStoreClient new];
    });

    return sharedClient;
}

+ (void)load {
    if(!NSUserDefaults.isSideStore) return;
    
    installSideStoreHooks();
    
    if(!NSUserDefaults.isLiveProcess) return;
    
    handler = [PrivClass(LiveProcessSideStoreHandler) shared];
    installSideStoreNotificationHooks();
    handler.connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(RefreshClient)];
    handler.connection.exportedObject = SideStoreClient.shared;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appDidFinishLaunching:)
                                                 name:UIApplicationDidFinishLaunchingNotification
                                               object:nil];
}

// Implement the callback method
+ (void)appDidFinishLaunching:(NSNotification *)notification {
    NSDictionary *launchOptions = notification.userInfo;
    [handler.server finishedLaunching];
}

- (void) relaunchLC {
    [LCSharedUtils launchToGuestAppWithClassicMode:0];
}

- (void)hubCommand:(NSString*)command args:(NSString*)args reply:(void (^)(NSString* json))reply {
    id bridge = AkimboHubBridge();
    if (!bridge) {
        reply(@"{\"ok\":false,\"stage\":\"bridge\",\"error\":\"This SideStore build has no HubBridge (use the akimbohh/SideStore hub build)\"}");
        return;
    }
    [bridge handleJSON:command args:args ?: @"{}" reply:reply];
}

- (void)refreshAllAppsWithIdentifier:(NSString*)identifier mangledTypeName:(NSString *)mangledTypeName {
    if(!handler) {
        return;
    }
    [self performRefreshForRealWithIdentifier:identifier mangledTypeName:mangledTypeName server:handler.server];
}

@end
