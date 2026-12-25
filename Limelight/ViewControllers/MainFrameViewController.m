//  MainFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import ImageIO;

#import "MainFrameViewController.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Connection.h"
#import "StreamManager.h"
#import "Utils.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "WakeOnLanManager.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamFrameViewController.h"
#import "LoadingFrameViewController.h"
#import "ComputerScrollView.h"
#import "TemporaryApp.h"
#import "IdManager.h"
#import "ConnectionHelper.h"
#if !TARGET_OS_TV
#import "Moonlight-Swift.h"
#endif

#if !TARGET_OS_TV
#import "SettingsViewController.h"
#else
#import <sys/utsname.h>
#endif

#import <VideoToolbox/VideoToolbox.h>

#include <Limelight.h>

@implementation MainFrameViewController {
    NSOperationQueue* _opQueue;
    TemporaryHost* _selectedHost;
    BOOL _showHiddenApps;
    BOOL _menuPreview;      // DEBUG -menuPreview: made-up hosts only, no discovery or polling
    NSString* _uniqueId;
    NSData* _clientCert;
    DiscoveryManager* _discMan;
    AppAssetManager* _appManager;
    StreamConfiguration* _streamConfig;
    UIAlertController* _pairAlert;
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    // With a host chosen, the host list stays beside its apps (master and detail): a column at the
    // left, or in portrait a row along the top. _listInset is the room the apps leave it.
    BOOL _hostDetail;
    BOOL _hostStrip;
    UIEdgeInsets _listInset;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    // The chosen host's Steam games, from its PC helper (port 8744), shown after its apps
    NSArray<HostHelperGame*>* _steamGames;
    NSString* _steamAddress;
    NSCache* _boxArtCache;
    bool _background;
    BOOL _largeAppTiles;
#if TARGET_OS_TV
    UITapGestureRecognizer* _menuRecognizer;
#endif
}
static NSMutableSet* hostList;

- (void)startPairing:(NSString *)PIN {
    // Needs to be synchronous to ensure the alert is shown before any potential
    // failure callback could be invoked.
    dispatch_sync(dispatch_get_main_queue(), ^{
        self->_pairAlert = [UIAlertController alertControllerWithTitle:@"Pairing"
                                                               message:[NSString stringWithFormat:@"Enter the following PIN on the host machine: %@\n\nIf your host PC is running Sunshine, navigate to the Sunshine web UI to enter the PIN.", PIN]
                                                        preferredStyle:UIAlertControllerStyleAlert];
        [self->_pairAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
            }];
        }]];
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
}

- (void)displayPairingFailureDialog:(NSString *)message {
    UIAlertController* failedDialog = [UIAlertController alertControllerWithTitle:@"Pairing Failed"
                                                                          message:message
                                                                   preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:failedDialog];
    [failedDialog addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    
    [_discMan startDiscovery];
    
    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
        [[self activeViewController] presentViewController:failedDialog animated:YES completion:nil];
    }];
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_pairAlert != nil) {
            [self->_pairAlert dismissViewControllerAnimated:YES completion:^{
                [self displayPairingFailureDialog:message];
            }];
            self->_pairAlert = nil;
        }
    });
}

- (void)pairSuccessful:(NSData*)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Store the cert from pairing with the host
        self->_selectedHost.serverCert = serverCert;
        
        [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
        self->_pairAlert = nil;
        
        [self->_discMan startDiscovery];
        [self alreadyPaired];
    });
}

// With no title the button still drew its (empty) glass capsule at the top right: hidden as well
- (void)disableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:nil];
    if (@available(iOS 16.0, *)) self->_upButton.hidden = YES;
#endif
}

- (void)enableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:@"Select New Host"];
    if (@available(iOS 16.0, *)) self->_upButton.hidden = NO;
#endif
}

- (void)updateTitle {
    if (_selectedHost != nil) {
        self.title = _selectedHost.name;
    }
    else if ([hostList count] == 0) {
        self.title = @"Searching for PCs on your network...";
    }
    else {
        self.title = @"Select Host";
    }
}

- (void)alreadyPaired {
    BOOL usingCachedAppList = false;
    
    // Capture the host here because it can change once we
    // leave the main thread
    TemporaryHost* host = _selectedHost;
    if (host == nil) {
        [self hideLoadingFrame: nil];
        return;
    }
    
    if ([host.appList count] > 0) {
        usingCachedAppList = true;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host != self->_selectedHost) {
                [self hideLoadingFrame: nil];
                return;
            }
            
            [self updateAppsForHost:host];
            [self hideLoadingFrame: nil];
        });
    }
    Log(LOG_I, @"Using cached app list: %d", usingCachedAppList);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Exempt this host from discovery while handling the applist query
        [self->_discMan pauseDiscoveryForHost:host];
        
        AppListResponse* appListResp = [ConnectionHelper getAppListForHost:host];
        
        [self->_discMan resumeDiscoveryForHost:host];

        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist: %@", appListResp.statusMessage);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection Interrupted"
                                                                                      message:appListResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                [Utils addHelpOptionToDialog:applistAlert];
                [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
                    [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateApplist:[appListResp getAppList] forHost:host];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                [self->_appManager retrieveAssetsFromHost:host];
                [self hideLoadingFrame: nil];
            });
        }
    });
}

- (void) updateAppEntry:(TemporaryApp*)app forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* savedApp in newHostAppList) {
        if ([app.id isEqualToString:savedApp.id]) {
            savedApp.name = app.name;
            savedApp.hdrSupported = app.hdrSupported;
            savedApp.hidden = app.hidden;
            
            host.appList = newHostAppList;

            [database updateAppsForExistingHost:host];
            return;
        }
    }
}
    
- (void) updateApplist:(NSSet*) newList forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];
    
    for (TemporaryApp* app in newList) {
        BOOL appAlreadyInList = NO;
        for (TemporaryApp* savedApp in newHostAppList) {
            if ([app.id isEqualToString:savedApp.id]) {
                savedApp.name = app.name;
                savedApp.hdrSupported = app.hdrSupported;
                // Don't propagate hidden, because we want the local data to prevail
                appAlreadyInList = YES;
                break;
            }
        }
        if (!appAlreadyInList) {
            app.host = host;
            [newHostAppList addObject:app];
        }
    }
    
    BOOL appWasRemoved;
    do {
        appWasRemoved = NO;
        
        for (TemporaryApp* app in newHostAppList) {
            appWasRemoved = YES;
            for (TemporaryApp* mergedApp in newList) {
                if ([mergedApp.id isEqualToString:app.id]) {
                    appWasRemoved = NO;
                    break;
                }
            }
            if (appWasRemoved) {
                // Removing the app mutates the list we're iterating (which isn't legal).
                // We need to jump out of this loop and restart enumeration.
                
                [newHostAppList removeObject:app];
                
                // It's important to remove the app record from the database
                // since we'll have a constraint violation now that appList
                // doesn't have this app in it.
                [database removeApp:app];
                
                break;
            }
        }
        
        // Keep looping until the list is no longer being mutated
    } while (appWasRemoved);
    
    host.appList = newHostAppList;

    [database updateAppsForExistingHost:host];
    
    // This host may be eligible for a shortcut now that the app list
    // has been populated
    [self updateHostShortcuts];
}

- (void)showHostSelectionView {
#if TARGET_OS_TV
    // Remove the menu button intercept to allow the app to exit
    // when at the host selection view.
    [self.navigationController.view removeGestureRecognizer:_menuRecognizer];
#endif
    
    [_appManager stopRetrieving];
    _showHiddenApps = NO;
    _steamGames = nil;
    _steamAddress = nil;
    _selectedHost = nil;
    _sortedAppList = nil;
    
    [self updateTitle];
    [self disableUpButton];
    
    [self.collectionView reloadData];
#if TARGET_OS_TV
    [self.view addSubview:hostScrollView];
#else
    [self applyHostListLayout];
    [self updateHosts];
#endif
}

- (void) receivedAssetForApp:(TemporaryApp*)app {
    // Update the box art cache now so we don't have to do it
    // on the main thread
    [self updateBoxArtCacheForApp:app];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.collectionView reloadData];
    });
}

- (void)displayDnsFailedDialog {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Network Error"
                                                                   message:@"Failed to resolve host."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) hostClicked:(TemporaryHost *)host view:(UIView *)view {
    // Treat clicks on offline hosts to be long clicks
    // This shows the context menu with wake, delete, etc. rather
    // than just hanging for a while and failing as we would in this
    // code path.
    if (host.state != StateOnline && view != nil) {
        [self hostLongClicked:host view:view];
        return;
    }
    
    Log(LOG_D, @"Clicked host: %@", host.name);
    _selectedHost = host;
    [self updateTitle];
    [self enableUpButton];
#if !TARGET_OS_TV
    if (![host.activeAddress isEqualToString:_steamAddress]) { _steamGames = nil; _steamAddress = nil; }
    [self applyHostListLayout];
    [self updateHosts];   // marks the chosen host
#endif
    [self disableNavigation];
    
#if TARGET_OS_TV
    // Intercept the menu key to go back to the host page
    [self.navigationController.view addGestureRecognizer:_menuRecognizer];
#endif
    
    // If we are online, paired, and have a cached app list, skip straight
    // to the app grid without a loading frame. This is the fast path that users
    // should hit most. Check for a valid view because we don't want to hit the fast
    // path after coming back from streaming, since we need to fetch serverinfo too
    // so that our active game data is correct.
    if (host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0 && view != nil) {
        [self alreadyPaired];
        return;
    }
    
    [self showLoadingFrame: ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Wait for the PC's status to be known
            while (host.state == StateUnknown) {
                sleep(1);
            }
            
            // Don't bother polling if the server is already offline
            if (host.state == StateOffline) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }
            
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
            
            // Exempt this host from discovery while handling the serverinfo request
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];
            
            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    
                    UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                            message:serverInfoResp.statusMessage
                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addHelpOptionToDialog:applistAlert];
                    [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    
                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
                            [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                        }
                    }];
                    
                    host.state = StateOffline;
                });
            } else {
                // Update the host object with this data
                [serverInfoResp populateHost:host];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                    [self->_opQueue addOperation:pMan];
                }
                else {
                    // Not user action, so just return to host screen
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                        }];
                    });
                }
            }
        });
    }];
}

- (UIViewController*) activeViewController {
    // Prefer our own window, since there may not be a key window yet during launch
    UIWindow *window = self.view.window ?: [UIApplication sharedApplication].keyWindow;
    UIViewController *topController = window.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
    Log(LOG_D, @"Long clicked host: %@", host.name);
    NSString* message;
    
    switch (host.state) {
        case StateOffline:
            message = @"Offline";
            break;
            
        case StateOnline:
            if (host.pairState == PairStatePaired) {
                message = @"Online - Paired";
            }
            else {
                message = @"Online - Not Paired";
            }
            break;
        
        case StateUnknown:
            message = @"Connecting";
            break;
            
        default:
            break;
    }
    
    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Wake PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-On-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
            [wolAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
                wolAlert.message = @"Host MAC unknown, unable to send WOL Packet";
            } else {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [WakeOnLanManager wakeHost:host];
                });
                wolAlert.message = @"Successfully sent wake-up request. It may take a few moments for the PC to wake. If it never wakes up, ensure it's properly configured for Wake-on-LAN.";
            }
            [[self activeViewController] presentViewController:wolAlert animated:YES completion:nil];
        }]];
    }
    else if (host.pairState == PairStatePaired) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"View All Apps" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            self->_showHiddenApps = YES;
            [self hostClicked:host view:view];
        }]];
        
#if !TARGET_OS_TV
        if (host.isNvidiaServerSoftware) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
            }]];
        }
#endif
    }
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Test Network" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                // Perform the network test on a GCD worker thread. It may take a while.
                unsigned int portTestResult = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
                dispatch_sync(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        NSString* message;
                        
                        if (portTestResult == 0) {
                            message = @"This network does not appear to be blocking Moonlight. If you still have trouble connecting, check your PC's firewall settings.\n\nVisit the Moonlight Setup Guide on GitHub for additional setup help and troubleshooting steps.";
                        }
                        else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                            message = @"The network test could not be performed because none of Moonlight's connection testing servers were reachable. Check your Internet connection or try again later.";
                        }
                        else {
                            char blockedPorts[512];
                            LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                            message = [NSString stringWithFormat:@"Your current network connection seems to be blocking Moonlight. Streaming may not work while connected to this network.\n\nThe following network ports were blocked:\n%s", blockedPorts];
                        }
                        
                        UIAlertController* netTestAlert = [UIAlertController alertControllerWithTitle:@"Network Test Complete" message:message preferredStyle:UIAlertControllerStyleAlert];
                        [netTestAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [[self activeViewController] presentViewController:netTestAlert animated:YES completion:nil];
                    }];
                });
            });
        }];
    }]];
#if !TARGET_OS_TV
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
        }]];
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Connection Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
        }]];
    }
#endif
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Remove Host" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self->_discMan removeHostFromDiscovery:host];
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan removeHost:host];
        @synchronized(hostList) {
            [hostList removeObject:host];
            [self updateAllHosts:[hostList allObjects]];
        }
        
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    
    // these two lines are required for iPad support of UIAlertSheet
    longClickAlert.popoverPresentationController.sourceView = view;
    
    longClickAlert.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:longClickAlert animated:YES completion:nil];
}

#if !TARGET_OS_TV
#pragma mark - Sill for Mac hosts (Limelight/Sill/SillHub.swift)

- (void) presentSillAlert:(NSString*)title message:(NSString*)message {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) sillMacClicked:(SillMac*)mac view:(UIView*)view {
    BOOL canWake = [[SillHub shared] canWake:mac.name];
    if (!mac.online) {
        if (canWake) {
            [self sillWakeThenOpen:mac.name view:view];
            return;
        }
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:mac.name
                                                                        message:@"This Mac isn't on the network right now. It may be asleep: this phone can wake it, as Screens does, with its Wi-Fi (or Ethernet) address saved, or through a wake helper (UpSnap) on its network. Sill for Mac must be running, and the Mac on the same network as this phone."
                                                                 preferredStyle:UIAlertControllerStyleAlert];
        if (mac.paired) {
            [alert addAction:[UIAlertAction actionWithTitle:@"Use a Wake Helper" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                [self sillChooseHelperDevice:mac.name then:^{ [self sillWakeThenOpen:mac.name view:view]; }];
            }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"Set Wake Address" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                [self sillEditWakeAddress:mac.name then:^{ [self sillWakeThenOpen:mac.name view:view]; }];
            }]];
        }
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [[self activeViewController] presentViewController:alert animated:YES completion:nil];
        return;
    }
    // Listed is not always awake (its Wi-Fi may still answer for it): a wake costs nothing
    if (canWake) [[SillHub shared] wake:mac.name];
    if (mac.paired || [mac.door isEqualToString:@"open"] || [mac.door isEqualToString:@"plain"]) {
        [self sillStream:mac.name];
        return;
    }
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Pair with %@?", mac.name]
                                                                    message:@"The Mac will show a 12-digit code for you to type here."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Pair" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self sillAskToPair:mac.name];
    }]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

/// Wakes a sleeping Mac and opens it once it's on the network (up to 30 s, 45 s through a helper).
- (void) sillWakeThenOpen:(NSString*)name view:(UIView*)view {
    [[SillHub shared] wake:name];
    BOOL helper = [[SillHub shared] helperDeviceName:name] != nil && [SillWakeHelper shared].signedIn;
    [self showLoadingFrame:^{
        [[SillHub shared] waitOnline:name seconds:(helper ? 45 : 30) completion:^(BOOL online) {
            [self hideLoadingFrame:^{
                if (!online) {
                    NSString* why = helper
                        ? @"The Mac didn't come up here. The wake helper was asked to wake it: if this phone isn't on the Mac's network, the Mac may be awake but out of this phone's reach. Otherwise check the helper's device for it, and that \"Wake for network access\" is on in its Energy settings."
                        : @"The Mac didn't wake. Check its wake address, that \"Wake for network access\" is on in its Energy settings, and that this phone is on the same network.";
                    [self presentSillAlert:name message:why];
                    return;
                }
                for (SillMac* m in [SillHub shared].macs) {
                    if ([m.name isEqualToString:name] && m.online) { [self sillMacClicked:m view:view]; return; }
                }
            }];
        }];
    }];
}

/// Asks for the Mac's hardware address (Wake on LAN); `then` runs once a valid one is saved.
- (void) sillEditWakeAddress:(NSString*)name then:(void (^)(void))then {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Wake Address"
                                                                    message:@"The Mac's Wi-Fi (or Ethernet) hardware address, as System Settings › Wi-Fi › Details shows it (with a private Wi-Fi address, the one for this network). Leave it empty to stop waking this Mac."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"aa:bb:cc:dd:ee:ff";
        field.text = [[SillHub shared] wakeAddress:name];
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = UIKeyboardTypeASCIICapable;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        NSString* text = alert.textFields.firstObject.text ?: @"";
        if (![[SillHub shared] setWakeAddress:text for:name]) {
            [self presentSillAlert:@"Not an address" message:@"Type six pairs of hex digits, such as 02:ea:9f:76:54:4b."];
            return;
        }
        if (then && text.length > 0) then();
    }]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

/// Signs in to a wake helper (UpSnap); `then` runs once signed in.
- (void) sillHelperSignIn:(void (^)(void))then {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Wake Helper"
                                                                    message:@"An UpSnap server on the Mac's home network wakes it for this phone, from anywhere it can reach the server (over Tailscale, say). Sign in with an UpSnap user: best one only allowed to wake your Macs. The password is kept in the Keychain."
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"https://upsnap.example.ts.net";
        field.text = [SillWakeHelper shared].url;
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"User (email)";
        field.text = [SillWakeHelper shared].user;
        field.keyboardType = UIKeyboardTypeEmailAddress;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.textContentType = UITextContentTypeUsername;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"Password";
        field.secureTextEntry = YES;
        field.textContentType = UITextContentTypePassword;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Sign In" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        NSString* url = alert.textFields[0].text ?: @"";
        NSString* user = alert.textFields[1].text ?: @"";
        NSString* password = alert.textFields[2].text ?: @"";
        [self showLoadingFrame:^{
            [[SillWakeHelper shared] signInUrl:url user:user password:password completion:^(NSString* error) {
                [self hideLoadingFrame:^{
                    if (error != nil) {
                        [self presentSillAlert:@"Couldn't sign in" message:error];
                    } else if (then) {
                        then();
                    }
                }];
            }];
        }];
    }]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

/// Picks the wake helper's device for this Mac (signing in first if need be); `then` runs once one is chosen.
- (void) sillChooseHelperDevice:(NSString*)name then:(void (^)(void))then {
    if (![SillWakeHelper shared].signedIn) {
        [self sillHelperSignIn:^{ [self sillChooseHelperDevice:name then:then]; }];
        return;
    }
    [self showLoadingFrame:^{
        [[SillWakeHelper shared] devices:^(NSArray<SillWakeHelperDevice*>* devices, NSString* error) {
            [self hideLoadingFrame:^{
                NSString* current = [[SillHub shared] helperDeviceName:name];
                NSString* message = error != nil
                    ? [NSString stringWithFormat:@"Couldn't list the helper's devices: %@", error]
                    : (devices.count == 0
                       ? @"The helper shows this user no devices. Add the Mac in UpSnap (its address on that network), or let this user see it."
                       : [NSString stringWithFormat:@"Which of %@'s devices is %@?", [NSURL URLWithString:[SillWakeHelper shared].url].host ?: @"the helper", name]);
                UIAlertController* sheet = [UIAlertController alertControllerWithTitle:@"Wake Helper" message:message preferredStyle:UIAlertControllerStyleAlert];
                for (SillWakeHelperDevice* d in devices) {
                    NSString* title = [d.name isEqualToString:current] ? [NSString stringWithFormat:@"✓ %@", d.name] : d.name;
                    [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                        [[SillHub shared] setHelperDevice:d for:name];
                        if (then) then();
                    }]];
                }
                if (current != nil) {
                    [sheet addAction:[UIAlertAction actionWithTitle:@"Don't Use the Helper for This Mac" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
                        [[SillHub shared] setHelperDevice:nil for:name];
                    }]];
                }
                [sheet addAction:[UIAlertAction actionWithTitle:@"Sign In as Someone Else" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                    [self sillHelperSignIn:^{ [self sillChooseHelperDevice:name then:then]; }];
                }]];
                [sheet addAction:[UIAlertAction actionWithTitle:@"Sign Out of the Helper" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
                    [[SillWakeHelper shared] signOut];
                }]];
                [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
                [[self activeViewController] presentViewController:sheet animated:YES completion:nil];
            }];
        }];
    }];
}

- (void) sillAskToPair:(NSString*)name {
    [self showLoadingFrame:^{
        [[SillHub shared] askToPair:name completion:^(NSString* reason, NSString* message) {
            [self hideLoadingFrame:^{
                if ([reason isEqualToString:@"paired"]) {
                    [self presentSillAlert:name message:message];
                } else if ([reason isEqualToString:@"shown"] || [reason isEqualToString:@"openOnMac"]) {
                    [self sillPromptForCode:name message:message];
                } else {
                    [self presentSillAlert:@"Couldn't pair" message:message];
                }
            }];
        }];
    }];
}

- (void) sillPromptForCode:(NSString*)name message:(NSString*)message {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Pair with %@", name]
                                                                    message:[message stringByAppendingString:@"\n\nType the 12-digit code the Mac shows."]
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = @"0000 0000 0000";
        field.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Pair" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        NSString* code = alert.textFields.firstObject.text ?: @"";
        [self showLoadingFrame:^{
            [[SillHub shared] submitCode:code mac:name completion:^(BOOL ok, NSString* text) {
                [self hideLoadingFrame:^{
                    if (ok) {
                        [self sillStream:name];
                    } else {
                        [self sillPromptForCode:name message:text];
                    }
                }];
            }];
        }];
    }]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) sillStream:(NSString*)name {
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.sillMac = name;
    _streamConfig.appName = name;
    _streamConfig.width = 1920;   // until the Mac's picture says its own size
    _streamConfig.height = 1080;
    _streamConfig.frameRate = 60;
    [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
}

- (void) sillCheckSession:(NSString*)name {
    [self showLoadingFrame:^{
        [[SillHub shared] checkSession:name completion:^(BOOL ok, NSString* text) {
            [self hideLoadingFrame:^{
                [self presentSillAlert:(ok ? name : @"Couldn't connect") message:text];
            }];
        }];
    }];
}

- (void) sillMacLongClicked:(SillMac*)mac view:(UIView*)view {
    NSString* state = !mac.online ? @"Offline" : (mac.paired ? @"Online - Paired" : @"Online - Not Paired");
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ (Sill)", mac.name] message:state preferredStyle:UIAlertControllerStyleActionSheet];
    if (mac.online) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Check Connection" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self sillCheckSession:mac.name];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Pair Again" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self sillAskToPair:mac.name];
        }]];
    }
    if (mac.paired) {
        if (!mac.online && [[SillHub shared] canWake:mac.name]) {
            [sheet addAction:[UIAlertAction actionWithTitle:@"Wake" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                [self sillWakeThenOpen:mac.name view:view];
            }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:@"Wake Address…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self sillEditWakeAddress:mac.name then:nil];
        }]];
        NSString* helperDevice = [[SillHub shared] helperDeviceName:mac.name];
        NSString* helperTitle = helperDevice != nil ? [NSString stringWithFormat:@"Wake Helper (%@)…", helperDevice] : @"Wake Helper…";
        [sheet addAction:[UIAlertAction actionWithTitle:helperTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self sillChooseHelperDevice:mac.name then:nil];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Forget This Mac" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
            [[SillHub shared] forget:mac.name];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0);
    [[self activeViewController] presentViewController:sheet animated:YES completion:nil];
}
#endif

- (void) addHostClicked {
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:@"If Moonlight doesn't find your local gaming PC automatically,\nenter the IP address of your PC" preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        NSString* hostAddress = [((UITextField*)[[alertController textFields] objectAtIndex:0]).text trim];
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                [self->_discMan discoverHost:hostAddress withCallback:^(TemporaryHost* host, NSString* error){
                    if (host != nil) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                @synchronized(hostList) {
                                    [hostList addObject:host];
                                }
                                [self updateHosts];
                            }];
                        });
                    } else {
                        unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                                ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                            error = [error stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
                        }
                        
                        UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:error preferredStyle:UIAlertControllerStyleAlert];
                        [Utils addHelpOptionToDialog:hostNotFoundAlert];
                        [hostNotFoundAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                            }];
                        });
                    }
                }];
            });
        }];
    }]];
    [alertController addTextFieldWithConfigurationHandler:nil];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) prepareToStreamApp:(TemporaryApp *)app {
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = app.name;
    _streamConfig.serverCert = app.host.serverCert;
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];
    
    _streamConfig.frameRate = [streamSettings.framerate intValue];
    if (@available(iOS 10.3, *)) {
        // Don't stream more FPS than the display can show. The main screen isn't
        // necessarily the one we're on (like with the inner display of iPhone Duo).
        UIScreen* screen = self.view.window.windowScene.screen ?: [UIScreen mainScreen];
        if (_streamConfig.frameRate > screen.maximumFramesPerSecond) {
            _streamConfig.frameRate = (int)screen.maximumFramesPerSecond;
            Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
        }
    }
    
    if ([streamSettings.width intValue] == RESOLUTION_MATCH_DISPLAY_FULL ||
        [streamSettings.width intValue] == RESOLUTION_MATCH_DISPLAY_SAFE_AREA) {
        // Match the display we're about to stream on
        CGSize displayResolution = [Utils getDisplayResolutionForWindow:self.view.window
                                                               safeArea:[streamSettings.width intValue] == RESOLUTION_MATCH_DISPLAY_SAFE_AREA];
        _streamConfig.width = displayResolution.width;
        _streamConfig.height = displayResolution.height;
        Log(LOG_I, @"Matching display resolution: %dx%d", _streamConfig.width, _streamConfig.height);
    }
    else {
        _streamConfig.height = [streamSettings.height intValue];
        _streamConfig.width = [streamSettings.width intValue];
    }
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && _streamConfig.height >= 2160) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        _streamConfig.width = 1920;
        _streamConfig.height = 1080;
    }
#endif
    
    _streamConfig.bitRate = [streamSettings.bitrate intValue];
    _streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    _streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
    _streamConfig.useFramePacing = streamSettings.useFramePacing;
    _streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;
    
    // multiController must be set before calling getConnectedGamepadMask
    _streamConfig.multiController = streamSettings.multiController;
    _streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:_streamConfig];
    
    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    Log(LOG_I, @"Audio device supports %d channels", physicalOutputChannels);
    
    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }
    
    _streamConfig.serverCodecModeSupport = app.host.serverCodecModeSupport;
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            // Fall-through
            
        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through
            
        case CODEC_PREF_H264:
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }
    
    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((_streamConfig.width > 4096 || _streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
        
        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }
    
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
}

- (void)appLongClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Long clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif

    TemporaryApp* currentApp = [self findRunningApp:app.host];
    
    NSString* message;
    
    if (currentApp == nil || [app.id isEqualToString:currentApp.id]) {
        if (app.hidden) {
            message = @"Hidden";
        }
        else {
            message = @"";
        }
    }
    else {
        message = [NSString stringWithFormat:@"%@ is currently running", currentApp.name];
    }
    
    UIAlertController* alertController = [UIAlertController
                                          alertControllerWithTitle: app.name
                                          message:message
                                          preferredStyle:UIAlertControllerStyleActionSheet];
    
    [alertController addAction:[UIAlertAction
                                actionWithTitle:currentApp == nil ? @"Launch App" : ([app.id isEqualToString:currentApp.id] ? @"Resume App" : @"Resume Running App") style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        if (currentApp != nil) {
            Log(LOG_I, @"Resuming application: %@", currentApp.name);
            [self prepareToStreamApp:currentApp];
        }
        else {
            Log(LOG_I, @"Launching application: %@", app.name);
            [self prepareToStreamApp:app];
        }

        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }]];
    
    if (currentApp != nil) {
        [alertController addAction:[UIAlertAction actionWithTitle:
                                    [app.id isEqualToString:currentApp.id] ? @"Quit App" : @"Quit Running App and Start" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action){
                                        Log(LOG_I, @"Quitting application: %@", currentApp.name);
                                        [self showLoadingFrame: ^{
                                            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                                                HttpManager* hMan = [[HttpManager alloc] initWithHost:app.host];
                                                HttpResponse* quitResponse = [[HttpResponse alloc] init];
                                                HttpRequest* quitRequest = [HttpRequest requestForResponse: quitResponse withUrlRequest:[hMan newQuitAppRequest]];
                                                
                                                // Exempt this host from discovery while handling the quit operation
                                                [self->_discMan pauseDiscoveryForHost:app.host];
                                                [hMan executeRequestSynchronously:quitRequest];
                                                if (quitResponse.statusCode == 200) {
                                                    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                                                    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                                                        fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                                                    if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                                                        // On newer GFE versions, the quit request succeeds even though the app doesn't
                                                        // really quit if another client tries to kill your app. We'll patch the response
                                                        // to look like the old error in that case, so the UI behaves.
                                                        quitResponse.statusCode = 599;
                                                    }
                                                    else if ([serverInfoResp isStatusOk]) {
                                                        // Update the host object with this info
                                                        [serverInfoResp populateHost:app.host];
                                                    }
                                                }
                                                [self->_discMan resumeDiscoveryForHost:app.host];

                                                // If it fails, display an error and stop the current operation
                                                if (quitResponse.statusCode != 200) {
                                                    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Quitting App Failed"
                                                                                                message:@"Failed to quit app. If this app was started by "
                                                             "another device, you'll need to quit from that device."
                                                                                         preferredStyle:UIAlertControllerStyleAlert];
                                                    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        [self updateAppsForHost:app.host];
                                                        [self hideLoadingFrame: ^{
                                                            [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                                                        }];
                                                    });
                                                }
                                                else {
                                                    app.host.currentGame = @"0";
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        // If it succeeds and we're to start streaming, segue to the stream
                                                        if (![app.id isEqualToString:currentApp.id]) {
                                                            [self prepareToStreamApp:app];
                                                            [self hideLoadingFrame: ^{
                                                                [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                                                            }];
                                                        }
                                                        else {
                                                            // Otherwise, just hide the loading icon
                                                            [self hideLoadingFrame:nil];
                                                        }
                                                    });
                                                }
                                            });
                                        }];
                                        
                                    }]];
    }

    if (currentApp == nil || ![app.id isEqualToString:currentApp.id] || app.hidden) {
        [alertController addAction:[UIAlertAction actionWithTitle:app.hidden ? @"Show App" : @"Hide App"
                                                            style:app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
                                                          handler:^(UIAlertAction* action) {
            app.hidden = !app.hidden;
            [self updateAppEntry:app forHost:app.host];
            
            // Don't call updateAppsForHost because that will nuke this
            // app immediately if we're not showing hidden apps.
        }]];
    }
    
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    // these two lines are required for iPad support of UIAlertSheet
    alertController.popoverPresentationController.sourceView = view;
    
    alertController.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) appClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif
    
    if ([self findRunningApp:app.host]) {
        // If there's a running app, display a menu
        [self appLongClicked:app view:view];
    } else {
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }
}

- (TemporaryApp*) findRunningApp:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        if ([app.id isEqualToString:host.currentGame]) {
            return app;
        }
    }
    return nil;
}

#if !TARGET_OS_TV
- (void)revealController:(SWRevealViewController *)revealController didMoveToPosition:(FrontViewPosition)position {
    // If we moved back to the center position, we should save the settings
    if (position == FrontViewPositionLeft) {
        [(SettingsViewController*)[revealController rearViewController] saveSettings];
    }
    
    currentPosition = position;
}
#endif

#if TARGET_OS_TV
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [self appClicked:_sortedAppList[indexPath.row] view:nil];
}
#endif

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.destinationViewController isKindOfClass:[StreamFrameViewController class]]) {
        StreamFrameViewController* streamFrame = segue.destinationViewController;
        streamFrame.streamConfig = _streamConfig;
    }
}

- (void) showLoadingFrame:(void (^)(void))completion {
    [_loadingFrame showLoadingFrame:completion];
}

- (void) hideLoadingFrame:(void (^)(void))completion {
    [self enableNavigation];
    [_loadingFrame dismissLoadingFrame:completion];
}

- (void)adjustScrollViewForSafeArea:(UIScrollView*)view {
    if (@available(iOS 11.0, *)) {
        if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
            view.contentInset = UIEdgeInsetsMake(0, 20, 0, 20);
        }
    }
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
#if TARGET_OS_TV
    [self adjustScrollViewForSafeArea:self.collectionView];
    [self adjustScrollViewForSafeArea:self->hostScrollView];
#else
    [self applyHostListLayout];
#endif
}

// Below the bar: the whole height on iOS (a grid that scrolls down), the top half on tvOS (one row).
// With a host chosen, a column at the left or a row along the top, held still while the apps scroll:
// the room the apps leave it (the part of their inset that is _listInset), worked out where the
// collection view's visible part is now and then put in our view's terms. Our view isn't always the
// collection view, and needn't start at the top of the screen: taking the bar's bottom and the room
// as they are in our view is what keeps the list just below the bar and on the screen (before, the
// column of hosts beside a host's apps in landscape sat off the left edge, and the host grid started
// a bar's height too low).
- (CGRect)hostListFrame {
    UINavigationBar* bar = self.navigationController.navigationBar;
    CGFloat top = bar != nil && bar.window != nil
        ? MAX(0, CGRectGetMaxY([bar convertRect:bar.bounds toView:self.view]))
        : bar.frame.origin.y + bar.frame.size.height;
#if TARGET_OS_TV
    return CGRectMake(0, top, self.view.frame.size.width, self.view.frame.size.height / 2);
#else
    if (!_hostDetail) {
        return CGRectMake(0, top, self.view.frame.size.width, MAX(0, self.view.frame.size.height - top));
    }
    UICollectionView* cv = self.collectionView;
    UIEdgeInsets adj = cv.adjustedContentInset;
    CGFloat roomX = adj.left - _listInset.left, roomY = adj.top - _listInset.top;
    CGRect r;
    if (_hostStrip) {
        r = CGRectMake(cv.contentOffset.x + roomX, cv.contentOffset.y + roomY,
                       MAX(0, cv.bounds.size.width - roomX - adj.right), _listInset.top);
    } else {
        r = CGRectMake(cv.contentOffset.x + roomX, cv.contentOffset.y + roomY,
                       _listInset.left, MAX(0, cv.bounds.size.height - roomY));
    }
    return cv == self.view ? r : [cv convertRect:r toView:self.view];
#endif
}

#if !TARGET_OS_TV
static const CGFloat kHostColumnWidth = 136;
static const CGFloat kHostRowHeight = 128;

// Places the host list for the mode it's in (a grid alone, or beside a host's apps) and leaves the
// apps room for it. Lays the hosts out again when the mode or the list's size changes.
- (void)applyHostListLayout {
    BOOL detail = _selectedHost != nil;
    BOOL strip = detail && self.view.bounds.size.height > self.view.bounds.size.width;
    CGFloat side = (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) ? 20 : 0;
    _listInset = UIEdgeInsetsZero;
    if (strip) _listInset.top = kHostRowHeight;
    else if (detail) _listInset.left = kHostColumnWidth;
    self.collectionView.contentInset = UIEdgeInsetsMake(_listInset.top, side + _listInset.left, 0, side);
    hostScrollView.contentInset = detail ? UIEdgeInsetsZero : UIEdgeInsetsMake(0, side, 0, side);
    BOOL modeChanged = detail != _hostDetail || strip != _hostStrip;
    _hostDetail = detail;
    _hostStrip = strip;
    hostScrollView.backgroundColor = detail ? (self.collectionView.backgroundColor ?: [UIColor blackColor]) : nil;
    CGRect frame = [self hostListFrame];
    BOOL resized = !CGSizeEqualToSize(frame.size, hostScrollView.frame.size);
    hostScrollView.frame = frame;
    if (hostScrollView.superview != self.view) [self.view addSubview:hostScrollView];
    [self.view bringSubviewToFront:hostScrollView];
    if (modeChanged || resized) [self updateHosts];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != self.collectionView || !_hostDetail) return;
    hostScrollView.frame = [self hostListFrame];
    [self.view bringSubviewToFront:hostScrollView];
}
#endif

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    // Our view can change size (like when an iPhone Duo is folded or unfolded),
    // so keep the host list sized to it and lay the hosts out again if it changes.
#if TARGET_OS_TV
    CGRect hostFrame = [self hostListFrame];
    if (hostScrollView != nil && !CGSizeEqualToSize(hostScrollView.frame.size, hostFrame.size)) {
        hostScrollView.frame = hostFrame;
        [self updateHosts];
    }
#else
    if (hostScrollView != nil) [self applyHostListLayout];
#endif

#if !TARGET_OS_TV
    // The app tiles are scaled when their cells are configured, so reload them
    // if a display change means we now need a different tile size.
    BOOL largeAppTiles = [self shouldUseLargeAppTiles];
    if (largeAppTiles != _largeAppTiles) {
        _largeAppTiles = largeAppTiles;
        [self.collectionView reloadData];
    }
#endif
}

#if !TARGET_OS_TV
- (BOOL)shouldUseLargeAppTiles {
    // Use iPad-sized tiles on displays that are regular-sized in both dimensions, like
    // the inner display of iPhone Duo, rather than phone-sized tiles.
    return self.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular &&
        self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassRegular;
}

- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)collectionViewLayout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGSize itemSize = ((UICollectionViewFlowLayout*)collectionViewLayout).itemSize;
    if ([self shouldUseLargeAppTiles] && itemSize.width < 150) {
        // Same size as the iPad storyboard's tiles and our app views
        return CGSizeMake(150, 200);
    }
    return itemSize;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
#if !TARGET_OS_TV
    [self.collectionView registerClass:[UICollectionViewCell class] forCellWithReuseIdentifier:@"SteamCell"];
    [self.collectionView registerClass:[UICollectionReusableView class] forSupplementaryViewOfKind:UICollectionElementKindSectionHeader withReuseIdentifier:@"SteamHead"];
#endif
        
#if !TARGET_OS_TV
    // Set the side bar button action. When it's tapped, it'll show the sidebar.
    [_settingsButton setTarget:self.revealViewController];
    [_settingsButton setAction:@selector(revealToggle:)];
    
    // Set the host name button action. When it's tapped, it'll show the host selection view.
    [_upButton setTarget:self];
    [_upButton setAction:@selector(showHostSelectionView)];
    [self disableUpButton];
    
    // Set the gesture
    [self.view addGestureRecognizer:self.revealViewController.panGestureRecognizer];
    
    // Get callbacks associated with the viewController
    [self.revealViewController setDelegate:self];
    
    // Disable bounce-back on reveal VC otherwise the settings will snap closed
    // if the user drags all the way off the screen opposite the settings pane.
    self.revealViewController.bounceBackOnOverdraw = NO;

    // The navigation bar can sit below a reserved area at the top of the screen even
    // with the status bar hidden (like on iPhone Duo), so fill that area with the bar
    // color instead of leaving a black band above the bar.
    self.navigationController.view.backgroundColor = self.navigationController.navigationBar.barTintColor;
#else
    // The settings button will direct the user into the Settings app on tvOS
    [_settingsButton setTarget:self];
    [_settingsButton setAction:@selector(openTvSettings:)];
    
    // Restore focus on the selected app on view controller pop navigation
    self.restoresFocusAfterTransition = NO;
    self.collectionView.remembersLastFocusedIndexPath = YES;
    
    _menuRecognizer = [[UITapGestureRecognizer alloc] init];
    [_menuRecognizer addTarget:self action: @selector(showHostSelectionView)];
    _menuRecognizer.allowedPressTypes = [[NSArray alloc] initWithObjects:[NSNumber numberWithLong:UIPressTypeMenu], nil];
    
    self.navigationController.navigationBar.titleTextAttributes = [NSDictionary dictionaryWithObject:[UIColor whiteColor] forKey:NSForegroundColorAttributeName];
#endif
    
    _loadingFrame = [self.storyboard instantiateViewControllerWithIdentifier:@"loadingFrame"];
    
    // Set the current position to the center
    currentPosition = FrontViewPositionLeft;
    
    // Set up crypto
    [CryptoManager generateKeyPairUsingSSL];
    _uniqueId = [IdManager getUniqueId];
    _clientCert = [CryptoManager readCertFromFile];

    _appManager = [[AppAssetManager alloc] initWithCallback:self];
    _opQueue = [[NSOperationQueue alloc] init];
    
    // Only initialize the host picker list once
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }
    
    _boxArtCache = [[NSCache alloc] init];
        
    hostScrollView = [[ComputerScrollView alloc] init];
    hostScrollView.frame = [self hostListFrame];
    [hostScrollView setShowsHorizontalScrollIndicator:NO];
    hostScrollView.delaysContentTouches = NO;
    
    self.collectionView.delaysContentTouches = NO;
    self.collectionView.allowsMultipleSelection = NO;
#if !TARGET_OS_TV
    self.collectionView.multipleTouchEnabled = NO;
#else
    // This is the only way to get long press events on a UICollectionViewCell :(
    UILongPressGestureRecognizer* cellLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionViewLongPress:)];
    cellLongPress.delaysTouchesBegan = YES;
    [self.collectionView addGestureRecognizer:cellLongPress];
#endif
    
#if DEBUG && !TARGET_OS_TV
    _menuPreview = [[NSProcessInfo processInfo].arguments containsObject:@"-menuPreview"];
#endif
    if (!_menuPreview) [self retrieveSavedHosts];
    _discMan = [[DiscoveryManager alloc] initWithHosts:[hostList allObjects] andCallback:self];
#if !TARGET_OS_TV
    __weak MainFrameViewController* weakSelf = self;
    [SillHub shared].onChange = ^{
        [weakSelf updateHosts];
    };
    [[SillHub shared] start];
#endif
#if DEBUG && !TARGET_OS_TV
    // Simulator screenshots of the menu without a host: -menuPreview adds made-up hosts (not saved,
    // not polled), -menuPreviewApps opens the first one's apps and Steam games, -menuPreviewSettings
    // opens the settings at the side.
    NSArray *args = [NSProcessInfo processInfo].arguments;
    if (_menuPreview) {
        [self addPreviewHosts];
        if ([args containsObject:@"-menuPreviewApps"]) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self openPreviewHost]; });
        } else {
            [self updateTitle];
            [self.view addSubview:hostScrollView];
            [self updateHosts];
        }
        if ([args containsObject:@"-menuPreviewSettings"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self.revealViewController revealToggle:nil];
            });
        }
        return;
    }
#endif

    if ([hostList count] == 1) {
        [self hostClicked:[hostList anyObject] view:nil];
    }
    else {
        [self updateTitle];
        [self.view addSubview:hostScrollView];
    }
}

#if TARGET_OS_TV
-(void)handleCollectionViewLongPress:(UILongPressGestureRecognizer *)gestureRecognizer
{
    // FIXME: Something is delaying touches so we only get to the Begin state
    // before we actually want to signal the long press.
    if (gestureRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    
    CGPoint point = [gestureRecognizer locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (indexPath != nil) {
        [self appLongClicked:_sortedAppList[indexPath.row] view:nil];
    }
}

- (void)openTvSettings:(id)sender
{
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}
#endif

-(void)beginForegroundRefresh
{
    if (_menuPreview) { [self updateHosts]; return; }
    if (!_background) {
        // This will kick off box art caching
        [self updateHosts];
        
        // Reset state first so we can rediscover hosts that were deleted before
        [_discMan resetDiscoveryState];
        [_discMan startDiscovery];
        
        // This will refresh the applist when a paired host is selected
        if (_selectedHost != nil && _selectedHost.pairState == PairStatePaired) {
            [self hostClicked:_selectedHost view:nil];
        }
    }
}

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        for (TemporaryHost* host in hostList) {
            if ([host.uuid isEqualToString:delegate.pcUuidToLoad]) {
                matchingHost = host;
                break;
            }
        }
        
        // Clear the pending shortcut action
        delegate.pcUuidToLoad = nil;
        
        // Complete the request
        if (delegate.shortcutCompletionHandler != nil) {
            delegate.shortcutCompletionHandler(matchingHost != nil);
            delegate.shortcutCompletionHandler = nil;
        }
        
        if (matchingHost != nil && _selectedHost != matchingHost) {
            // Navigate to the host page
            [self hostClicked:matchingHost view:nil];
        }
    }
}

-(void)handleReturnToForeground
{
    _background = NO;
    
    [self beginForegroundRefresh];
    
    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
}

-(void)handleEnterBackground
{
    _background = YES;
    
    [_discMan stopDiscovery];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
    
    [self.navigationController setNavigationBarHidden:NO animated:YES];
    
    // Hide 1px border line
    UIImage* fakeImage = [[UIImage alloc] init];
    [self.navigationController.navigationBar setShadowImage:fakeImage];
    [self.navigationController.navigationBar setBackgroundImage:fakeImage forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
    
    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    
    // We can get here on home press while streaming
    // since the stream view segues to us just before
    // entering the background. We can't check the app
    // state here (since it's in transition), so we have
    // to use this function that will use our internal
    // state here to determine whether we're foreground.
    //
    // Note that this is neccessary here as we may enter
    // this view via an error dialog from the stream
    // view, so we won't get a return to active notification
    // for that which would normally fire beginForegroundRefresh.
    [self beginForegroundRefresh];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    
    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];
    
    // Purge the box art cache
    [_boxArtCache removeAllObjects];
    
    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#if DEBUG && !TARGET_OS_TV
- (void)addPreviewHosts {
    NSArray *names = @[@"Freyia", @"Studio Mac", @"Living Room PC"];
    NSArray *apps = @[@"Desktop", @"Steam Big Picture", @"World of Warcraft", @"Star Citizen", @"Final Fantasy XIV", @"Elite Dangerous", @"Cyberpunk 2077", @"Baldur's Gate 3"];
    @synchronized(hostList) {
        for (NSUInteger i = 0; i < names.count; i++) {
            TemporaryHost *h = [[TemporaryHost alloc] init];
            h.name = names[i];
            h.uuid = [NSString stringWithFormat:@"preview-%lu", (unsigned long)i];
            h.activeAddress = h.localAddress = [NSString stringWithFormat:@"preview%lu.invalid", (unsigned long)i];
            h.state = i == 2 ? StateOffline : StateOnline;
            h.pairState = PairStatePaired;
            NSMutableSet *list = [NSMutableSet set];
            for (NSUInteger j = 0; j < apps.count; j++) {
                TemporaryApp *a = [[TemporaryApp alloc] init];
                a.id = [NSString stringWithFormat:@"%lu", (unsigned long)j + 1];
                a.name = apps[j];
                a.host = h;
                [list addObject:a];
            }
            h.appList = list;
            [hostList addObject:h];
        }
    }
}

- (void)openPreviewHost {
    TemporaryHost *host = nil;
    for (TemporaryHost *h in hostList) if ([h.uuid isEqualToString:@"preview-0"]) host = h;
    if (host == nil) return;
    _selectedHost = host;
    [self updateTitle];
    [self enableUpButton];
    // made-up Steam games, so no helper is asked
    _steamAddress = host.activeAddress;
    NSMutableArray *games = [NSMutableArray array];
    NSArray *names = @[@"Hades II", @"Factorio", @"Satisfactory", @"Balatro", @"Elden Ring", @"Stardew Valley"];
    for (NSUInteger i = 0; i < names.count; i++) [games addObject:[[HostHelperGame alloc] initWithId:(NSInteger)i + 100 name:names[i]]];
    _steamGames = games;
    [self updateAppsForHost:host];
    [self updateHosts];
}
#endif

- (void) retrieveSavedHosts {
    DataManager* dataMan = [[DataManager alloc] init];
    NSArray* hosts = [dataMan getHosts];
    @synchronized(hostList) {
        [hostList addObjectsFromArray:hosts];
        
        // Initialize the non-persistent host state
        for (TemporaryHost* host in hostList) {
            if (host.activeAddress == nil) {
                host.activeAddress = host.localAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.externalAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.address;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.ipv6Address;
            }
        }
    }
}

- (void) updateAllHosts:(NSArray *)hosts {
    // We must copy the array here because it could be modified
    // before our main thread dispatch happens.
    NSArray* hostsCopy = [NSArray arrayWithArray:hosts];
    if (_menuPreview) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        Log(LOG_D, @"New host list:");
        for (TemporaryHost* host in hostsCopy) {
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.mac, host.pairState, host.state, host.activeAddress);
        }
        @synchronized(hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:hostsCopy];
        }
        [self updateHosts];
    });
}

- (void)updateHostShortcuts {
#if !TARGET_OS_TV
    NSMutableArray* quickActions = [[NSMutableArray alloc] init];
    
    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            // Pair state may be unknown if we haven't polled it yet, but the app list
            // count will persist from paired PCs
            if ([host.appList count] > 0) {
                UIApplicationShortcutItem* shortcut = [[UIApplicationShortcutItem alloc]
                                                       initWithType:@"PC"
                                                       localizedTitle:host.name
                                                       localizedSubtitle:nil
                                                       icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                                                       userInfo:[NSDictionary dictionaryWithObject:host.uuid forKey:@"UUID"]];
                [quickActions addObject: shortcut];
            }
        }
    }
    
    [UIApplication sharedApplication].shortcutItems = quickActions;
#endif
}

#if !TARGET_OS_TV
// The hosts in rows that wrap to the screen's width, under a heading each: Macs with Sill, then
// Moonlight hosts (and Add Host). The list scrolls down only when the rows don't fit.
- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
    [[hostScrollView subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    NSMutableArray<UIComputerView*>* sill = [NSMutableArray array];
    NSMutableArray<UIComputerView*>* moonlight = [NSMutableArray array];
    for (SillMac* mac in [SillHub shared].macs) {
        [sill addObject:[[UIComputerView alloc] initWithSillMac:mac andCallback:self]];
    }
    @synchronized (hostList) {
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
        for (TemporaryHost* comp in sortedHostList) {
            UIComputerView* v = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            [v setChosen:comp == _selectedHost];
            [moonlight addObject:v];
            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }
    [moonlight addObject:[[UIComputerView alloc] initForAddWithCallback:self]];

    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];
    // Update the title in case we now have a PC
    [self updateTitle];

    if (_hostStrip) {
        // One row along the top, beside the chosen host's apps: Sill Macs, then Moonlight hosts
        NSArray<UIComputerView*>* all = [sill arrayByAddingObjectsFromArray:moonlight];
        hostScrollView.alwaysBounceVertical = NO;
        hostScrollView.alwaysBounceHorizontal = YES;
        CGFloat cell = 112, x = 8, h = hostScrollView.bounds.size.height;
        for (UIComputerView* v in all) {
            v.center = CGPointMake(x + cell / 2, h / 2);
            [hostScrollView addSubview:v];
            x += cell;
        }
        [hostScrollView setContentSize:CGSizeMake(x + 8, h)];
        return;
    }
    hostScrollView.alwaysBounceVertical = YES;
    hostScrollView.alwaysBounceHorizontal = NO;
    CGFloat width = hostScrollView.bounds.size.width - hostScrollView.contentInset.left - hostScrollView.contentInset.right;
    CGFloat margin = 12 + MAX(self.view.safeAreaInsets.left, self.view.safeAreaInsets.right) - hostScrollView.contentInset.left;
    margin = _hostDetail ? 12 : MAX(12, margin);
    CGFloat usable = MAX(1, width - 2 * margin);
    NSInteger columns = MAX(1, (NSInteger)floor(usable / 118));
    CGFloat cell = usable / columns;
    __block CGFloat y = 10;
    void (^section)(NSString*, NSArray<UIComputerView*>*) = ^(NSString* title, NSArray<UIComputerView*>* views) {
        if (views.count == 0) return;
        UILabel* heading = [[UILabel alloc] initWithFrame:CGRectMake(margin, y, usable, 20)];
        heading.text = title.uppercaseString;
        heading.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        heading.textColor = [UIColor colorWithWhite:1 alpha:0.55];
        heading.adjustsFontSizeToFitWidth = YES;
        heading.minimumScaleFactor = 0.7;
        [self->hostScrollView addSubview:heading];
        y += 28;
        CGFloat rowHeight = 0;
        for (UIComputerView* v in views) rowHeight = MAX(rowHeight, v.frame.size.height);
        rowHeight += 16;
        for (NSUInteger i = 0; i < views.count; i++) {
            NSUInteger column = i % columns, row = i / columns;
            views[i].center = CGPointMake(margin + cell * (column + 0.5), y + row * rowHeight + rowHeight / 2);
            [self->hostScrollView addSubview:views[i]];
        }
        y += ((views.count + columns - 1) / columns) * rowHeight + 10;
    };
    section(@"Macs with Sill", sill);
    section(@"Moonlight hosts", moonlight);
    [hostScrollView setContentSize:CGSizeMake(width, y)];
}
#else
- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
    [[hostScrollView subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    UIComputerView* addComp = [[UIComputerView alloc] initForAddWithCallback:self];
    UIComputerView* compView;
    float prevEdge = -1;
    @synchronized (hostList) {
        // Sort the host list in alphabetical order
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
        for (TemporaryHost* comp in sortedHostList) {
            compView = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
            prevEdge = compView.frame.origin.x + compView.frame.size.width;
            [hostScrollView addSubview:compView];
            
            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }
    
#if !TARGET_OS_TV
    for (SillMac* mac in [SillHub shared].macs) {
        compView = [[UIComputerView alloc] initWithSillMac:mac andCallback:self];
        compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
        prevEdge = compView.frame.origin.x + compView.frame.size.width;
        [hostScrollView addSubview:compView];
    }
#endif

    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];
    
    // Update the title in case we now have a PC
    [self updateTitle];
    
    prevEdge = [self getCompViewX:addComp addComp:addComp prevEdge:prevEdge];
    addComp.center = CGPointMake(prevEdge, hostScrollView.frame.size.height / 2);
    
    [hostScrollView addSubview:addComp];
    [hostScrollView setContentSize:CGSizeMake(prevEdge + addComp.frame.size.width, hostScrollView.frame.size.height)];
}
#endif

- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    float padding;
    
#if TARGET_OS_TV
    padding = 100;
#else
    padding = addComp.frame.size.width / 2;
#endif
    
    if (prevEdge == -1) {
        return hostScrollView.frame.origin.x + comp.frame.size.width / 2 + padding;
    } else {
        return prevEdge + comp.frame.size.width / 2 + padding;
    }
}

// This function forces immediate decoding of the UIImage, rather
// than the default lazy decoding that results in janky scrolling.
+ (UIImage*) loadBoxArtForCaching:(TemporaryApp*)app {
    UIImage* boxArt;
    
    NSData* imageData = [NSData dataWithContentsOfFile:[AppAssetManager boxArtPathForApp:app]];
    if (imageData == nil) {
        // No box art on disk
        return nil;
    }
    
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, NULL);
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);
    
    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);

    boxArt = [UIImage imageWithCGImage:outputImage];
    
    CGImageRelease(outputImage);
    CGContextRelease(imageContext);
    
    CGImageRelease(cgImage);
    CFRelease(source);
    
    return boxArt;
}

- (void) updateBoxArtCacheForApp:(TemporaryApp*)app {
    if ([_boxArtCache objectForKey:app] == nil) {
        UIImage* image = [MainFrameViewController loadBoxArtForCaching:app];
        if (image != nil) {
            // Add the image to our cache if it was present
            [_boxArtCache setObject:image forKey:app];
        }
    }
}

- (void) updateAppsForHost:(TemporaryHost*)host {
    if (host != _selectedHost) {
        Log(LOG_W, @"Mismatched host during app update");
        return;
    }
    
    _sortedAppList = [host.appList allObjects];
    _sortedAppList = [_sortedAppList sortedArrayUsingSelector:@selector(compareName:)];
    
    if (!_showHiddenApps) {
        NSMutableArray* visibleAppList = [NSMutableArray array];
        for (TemporaryApp* app in _sortedAppList) {
            if (!app.hidden) {
                [visibleAppList addObject:app];
            }
        }
        _sortedAppList = visibleAppList;
    }
    
#if TARGET_OS_TV
    [hostScrollView removeFromSuperview];
#else
    [self applyHostListLayout];
    [self loadSteamGamesForHost:host];
#endif
    [self.collectionView reloadData];
}

#if !TARGET_OS_TV
// Steam games come from the host's PC helper, which also launches them (in Big Picture); the stream
// is then Apollo's own "Steam Big Picture" app, so Moonlight's controls work as usual.
- (void)loadSteamGamesForHost:(TemporaryHost*)host {
    NSString* address = host.activeAddress;
    if (address.length == 0 || [address isEqualToString:_steamAddress]) return;
    _steamAddress = address;
    _steamGames = nil;
    [[HostHelper shared] gamesWithAddress:address completion:^(NSArray<HostHelperGame*>* games) {
        if (self->_selectedHost != host || ![address isEqualToString:self->_steamAddress]) return;
        Log(LOG_I, @"PC helper at %@: %lu Steam games", address, (unsigned long)games.count);
        self->_steamGames = games;
        [self.collectionView reloadData];
    }];
}

- (UICollectionViewCell *)steamCell:(UICollectionView *)collectionView at:(NSIndexPath *)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"SteamCell" forIndexPath:indexPath];
    HostHelperGame* game = _steamGames[indexPath.row];
    for (UIView* v in cell.contentView.subviews.copy) [v removeFromSuperview];
    cell.contentView.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1];
    cell.contentView.layer.cornerRadius = 6;
    cell.contentView.clipsToBounds = YES;
    UILabel* name = [[UILabel alloc] initWithFrame:CGRectInset(cell.contentView.bounds, 6, 6)];
    name.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    name.text = game.name;
    name.numberOfLines = 0;
    name.textAlignment = NSTextAlignmentCenter;
    name.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    name.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [cell.contentView addSubview:name];
    UIImageView* cover = [[UIImageView alloc] initWithFrame:cell.contentView.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.contentMode = UIViewContentModeScaleAspectFill;
    cover.tag = game.id;
    [cell.contentView addSubview:cover];
    cell.accessibilityLabel = game.name;
    [[HostHelper shared] coverWithAddress:_steamAddress game:game.id completion:^(UIImage* image) {
        if (cover.tag == game.id) cover.image = image;   // the cell may hold another game by now
    }];
    return cell;
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView viewForSupplementaryElementOfKind:(NSString *)kind atIndexPath:(NSIndexPath *)indexPath {
    UICollectionReusableView* head = [collectionView dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:@"SteamHead" forIndexPath:indexPath];
    UILabel* label = [head viewWithTag:1];
    if (label == nil) {
        label = [[UILabel alloc] initWithFrame:CGRectInset(head.bounds, 4, 0)];
        label.tag = 1;
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        label.textColor = [UIColor colorWithWhite:1 alpha:0.55];
        [head addSubview:label];
    }
    label.text = indexPath.section == 1 ? @"STEAM · OPENS IN BIG PICTURE" : @"";
    return head;
}

- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout referenceSizeForHeaderInSection:(NSInteger)section {
    return section == 1 ? CGSizeMake(collectionView.bounds.size.width, 40) : CGSizeZero;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1 && indexPath.row < (NSInteger)_steamGames.count) {
        [self steamGameClicked:_steamGames[indexPath.row]];
    }
}

- (void)steamGameClicked:(HostHelperGame*)game {
    TemporaryHost* host = _selectedHost;
    NSString* address = _steamAddress;
    if (host == nil || address == nil) return;
    Log(LOG_I, @"Steam game %@ (%ld) on %@", game.name, (long)game.id, host.name);
    [[HostHelper shared] launchWithAddress:address game:game.id completion:^(NSInteger status) {
        if (status == 401) { [self askHelperKeyThen:^{ [self steamGameClicked:game]; }]; return; }
        if (status != 200) {
            UIAlertController* a = [UIAlertController alertControllerWithTitle:@"Couldn't Start the Game"
                message:status == 0 ? [NSString stringWithFormat:@"%@'s helper didn't answer.", host.name]
                                    : [NSString stringWithFormat:@"%@'s helper said no (%ld).", host.name, (long)status]
                preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [[self activeViewController] presentViewController:a animated:YES completion:nil];
            return;
        }
        if (self->_selectedHost != host) return;
        // Stream what's already running, else Apollo's Big Picture app, else the Desktop
        TemporaryApp* app = [self findRunningApp:host];
        for (NSString* want in @[@"big picture", @"desktop"]) {
            if (app != nil) break;
            for (TemporaryApp* a in host.appList) {
                if ([a.name.lowercaseString containsString:want]) { app = a; break; }
            }
        }
        if (app == nil) return;
        [self->_appManager stopRetrieving];
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }];
}

// The helper's shared key, once (1Password item "Freyia helper key"); kept in the Keychain.
- (void)askHelperKeyThen:(void (^)(void))then {
    UIAlertController* a = [UIAlertController alertControllerWithTitle:@"Helper Key"
        message:@"The PC's helper needs its key to start games. Paste it from 1Password (\"Freyia helper key\")."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* f) {
        f.secureTextEntry = YES;
        f.placeholder = @"Key";
        f.textContentType = UITextContentTypePassword;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction* x) {
        NSString* key = a.textFields.firstObject.text;
        if (key.length == 0) return;
        [HostHelper shared].key = key;
        then();
    }]];
    [[self activeViewController] presentViewController:a animated:YES completion:nil];
}
#endif

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
#if !TARGET_OS_TV
    if (indexPath.section == 1) return [self steamCell:collectionView at:indexPath];
#endif
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCell" forIndexPath:indexPath];
    
    TemporaryApp* app = _sortedAppList[indexPath.row];
    UIAppView* appView = [[UIAppView alloc] initWithApp:app cache:_boxArtCache andCallback:self];
    
    if (appView.bounds.size.width > 10.0) {
        CGFloat scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }
    
    [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
    [cell addSubview:appView];
    
    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
    cell.layer.masksToBounds = NO;
    cell.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
    cell.layer.shadowPath = shadowPath.CGPath;
    
#if !TARGET_OS_TV
    cell.layer.borderWidth = 1;
    cell.layer.borderColor = [[UIColor colorWithRed:0 green:0 blue:0 alpha:0.3f] CGColor];
    cell.exclusiveTouch = YES;
#endif

    return cell;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    // The host's apps, then (from its PC helper) its Steam games
    return (_selectedHost != nil && _steamGames.count > 0) ? 2 : 1;
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (section == 1) return _selectedHost != nil ? _steamGames.count : 0;
    if (_selectedHost != nil && _sortedAppList != nil) {
        return _sortedAppList.count;
    }
    else {
        return 0;
    }
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    
    // Purge the box art cache on low memory
    [_boxArtCache removeAllObjects];
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

#if !TARGET_OS_TV
- (BOOL)shouldAutorotate {
    return YES;
}

// Any way round, so a phone held upright (or a Duo half-folded) gets a full screen of hosts
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}
#endif

- (void) disableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = NO;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = NO;
}

- (void) enableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = YES;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = YES;
}

#if TARGET_OS_TV
- (BOOL)canBecomeFocused {
    return YES;
}
#endif

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    
#if !TARGET_OS_TV
    if (context.nextFocusedView != nil) {
        [context.nextFocusedView setAlpha:0.8];
    }
    [context.previouslyFocusedView setAlpha:1.0];
#endif
}

@end
