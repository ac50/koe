#import <XCTest/XCTest.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "SPHotkeyMonitor.h"
#import "SPSessionStatePolicy.h"
#import "SPTriggerResyncPolicy.h"

@interface SPAppDelegateSessionStateTestProxy : NSObject
@property (nonatomic, copy) NSString *sessionState;
@property (nonatomic, assign) BOOL hasPendingConfigReload;
@property (nonatomic, assign) NSInteger reloadCount;
- (void)reloadConfigAndApplyHotkey;
- (void)reloadConfigAndApplyHotkeyIfSafe;
- (void)applyDeferredConfigReloadIfNeeded;
@end

@implementation SPAppDelegateSessionStateTestProxy

- (void)reloadConfigAndApplyHotkey {
    self.reloadCount += 1;
}

- (void)reloadConfigAndApplyHotkeyIfSafe {
    if (!SPSessionStateAllowsConfigReload(self.sessionState)) {
        self.hasPendingConfigReload = YES;
        return;
    }

    self.hasPendingConfigReload = NO;
    [self reloadConfigAndApplyHotkey];
}

- (void)applyDeferredConfigReloadIfNeeded {
    if (!self.hasPendingConfigReload) return;
    if (!SPSessionStateAllowsConfigReload(self.sessionState)) return;

    self.hasPendingConfigReload = NO;
    [self reloadConfigAndApplyHotkey];
}

@end

// Mirrors SPAppDelegate's cancel-hotkey wiring, which cannot link into this
// bundle because SPAppDelegate.m imports the koe_core FFI. The decisions live
// in SPSessionStatePolicy (real code, compiled into this bundle); the proxy
// only records the side effects. Keep the wiring in sync with
// rustBridgeDidChangeState: and cancelActiveSessionWithToken:.
@interface SPAppDelegateCancelLifecycleTestProxy : NSObject
@property (nonatomic, copy) NSString *sessionState;
@property (nonatomic, assign) uint64_t currentSessionToken;
@property (nonatomic, assign) BOOL quitting;
@property (nonatomic, assign) BOOL showingError;
@property (nonatomic, assign) BOOL cancelArmed;
@property (nonatomic, assign) NSInteger abortCount;
- (void)rustBridgeDidChangeState:(NSString *)state;
- (void)cancelActiveSessionWithToken:(uint64_t)token;
@end

@implementation SPAppDelegateCancelLifecycleTestProxy

- (void)rustBridgeDidChangeState:(NSString *)state {
    if (self.quitting || self.showingError) return;
    self.sessionState = state;
    if (SPSessionStateIsTerminal(state)) {
        self.cancelArmed = NO;
    }
}

- (void)cancelActiveSessionWithToken:(uint64_t)token {
    if (self.quitting) return;
    BOOL tokenMatches = (token == self.currentSessionToken);
    switch (SPCancelPressActionForState(self.sessionState, tokenMatches)) {
        case SPCancelPressActionIgnore:
            return;
        case SPCancelPressActionDisarm:
            self.cancelArmed = NO;
            return;
        case SPCancelPressActionAbort:
            break;
    }
    self.abortCount += 1;
    self.cancelArmed = NO;
    self.sessionState = @"idle";
}

@end

@interface SPHotkeyMonitorTestDelegate : NSObject <SPHotkeyMonitorDelegate>
@property (nonatomic, assign) NSInteger holdStartCount;
@property (nonatomic, assign) NSInteger holdEndCount;
@property (nonatomic, assign) NSInteger tapStartCount;
@property (nonatomic, assign) NSInteger tapEndCount;
@property (nonatomic, assign) NSInteger triggerBeginCount;
@property (nonatomic, assign) NSInteger triggerCancelCount;
/// Invoked after holdEndCount increments — lets tests wait for the hold to
/// end instead of racing a fixed delay against the release debounce (loaded
/// CI runners starve the run loop for longer than any reasonable margin).
@property (nonatomic, copy) void (^onHoldEnd)(void);
@end

@implementation SPHotkeyMonitorTestDelegate

- (void)hotkeyMonitorDidBeginTrigger {
    self.triggerBeginCount += 1;
}

- (void)hotkeyMonitorDidCancelTrigger {
    self.triggerCancelCount += 1;
}

- (void)hotkeyMonitorDidDetectHoldStart {
    self.holdStartCount += 1;
}

- (void)hotkeyMonitorDidDetectHoldEnd {
    self.holdEndCount += 1;
    if (self.onHoldEnd) self.onHoldEnd();
}

- (void)hotkeyMonitorDidDetectTapStart {
    self.tapStartCount += 1;
}

- (void)hotkeyMonitorDidDetectTapEnd {
    self.tapEndCount += 1;
}

@end

@interface SPHotkeyMonitor (Tests)
- (void)handleTriggerDown;
- (void)handleTriggerUp;
- (void)holdTimerFired;
- (void)doubleTapTimerFired;
- (void)cancelDoubleTapCandidateForInterveningInput;
- (BOOL)handleNSEvent:(NSEvent *)event;
- (void)scheduleModifierRelease;
- (void)setRunning:(BOOL)running;
- (void)setTriggerDown:(BOOL)triggerDown;
- (BOOL)triggerDown;
- (NSUInteger)currentModifierFlags;
- (void)resyncTriggerStateAfterEventGap;
@end

static NSUInteger SPStubbedCurrentModifierFlags = 0;
static BOOL SPInstalledCurrentModifierFlagsStub = NO;

static NSUInteger SPCurrentModifierFlagsStub(id self, SEL _cmd) {
    return SPStubbedCurrentModifierFlags;
}

static void SPInstallCurrentModifierFlagsStub(void) {
    if (SPInstalledCurrentModifierFlagsStub) return;
    class_replaceMethod([SPHotkeyMonitor class],
                        @selector(currentModifierFlags),
                        (IMP)SPCurrentModifierFlagsStub,
                        "Q@:");
    SPInstalledCurrentModifierFlagsStub = YES;
}

@interface SPAppDelegateLogicTests : XCTestCase
@end

@implementation SPAppDelegateLogicTests

- (void)testTriggerDownBeginsAudioBeforeHoldClassification {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;

    [monitor handleTriggerDown];

    XCTAssertEqual(delegate.triggerBeginCount, 1);
    XCTAssertEqual(delegate.holdStartCount, 0);
}

- (void)testIgnoredShortHoldGestureCancelsEarlyAudio {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;

    [monitor handleTriggerDown];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.triggerBeginCount, 1);
    XCTAssertEqual(delegate.triggerCancelCount, 1);
    XCTAssertEqual(delegate.holdStartCount, 0);
}

- (void)testModifierShortReleaseCancelsBeforeHoldTimerFires {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor setTriggerDown:NO];
    [monitor scheduleModifierRelease];
    [monitor holdTimerFired];

    XCTAssertEqual(delegate.triggerCancelCount, 1);
    XCTAssertEqual(delegate.holdStartCount, 0);
}

- (void)testDefersReloadDuringActiveSession {
    SPAppDelegateSessionStateTestProxy *proxy = [SPAppDelegateSessionStateTestProxy new];
    proxy.sessionState = @"recording_hold";

    [proxy reloadConfigAndApplyHotkeyIfSafe];

    XCTAssertTrue(proxy.hasPendingConfigReload);
    XCTAssertEqual(proxy.reloadCount, 0);
}

- (void)testAppliesDeferredReloadOnceIdle {
    SPAppDelegateSessionStateTestProxy *proxy = [SPAppDelegateSessionStateTestProxy new];
    proxy.sessionState = @"recording_toggle";

    [proxy reloadConfigAndApplyHotkeyIfSafe];
    XCTAssertTrue(proxy.hasPendingConfigReload);
    XCTAssertEqual(proxy.reloadCount, 0);

    proxy.sessionState = @"idle";
    [proxy applyDeferredConfigReloadIfNeeded];

    XCTAssertFalse(proxy.hasPendingConfigReload);
    XCTAssertEqual(proxy.reloadCount, 1);
}

- (void)testIdleReloadDoesNotDefer {
    SPAppDelegateSessionStateTestProxy *proxy = [SPAppDelegateSessionStateTestProxy new];
    proxy.sessionState = @"idle";

    [proxy reloadConfigAndApplyHotkeyIfSafe];

    XCTAssertFalse(proxy.hasPendingConfigReload);
    XCTAssertEqual(proxy.reloadCount, 1);
}

#pragma mark - Session state policy

- (void)testSettledStatesAreTerminal {
    XCTAssertTrue(SPSessionStateIsTerminal(@"idle"));
    XCTAssertTrue(SPSessionStateIsTerminal(@"completed"));
    XCTAssertTrue(SPSessionStateIsTerminal(@"failed"));
    XCTAssertTrue(SPSessionStateIsTerminal(@"error"));
    XCTAssertTrue(SPSessionStateIsTerminal(@"cancelled"));
}

- (void)testInFlightStatesAreNotTerminal {
    XCTAssertFalse(SPSessionStateIsTerminal(@"recording"));
    XCTAssertFalse(SPSessionStateIsTerminal(@"recording_hold"));
    XCTAssertFalse(SPSessionStateIsTerminal(@"recording_toggle"));
    XCTAssertFalse(SPSessionStateIsTerminal(@"finalizing_asr"));
    XCTAssertFalse(SPSessionStateIsTerminal(@"correcting"));
    XCTAssertFalse(SPSessionStateIsTerminal(@"preparing_paste"));
    XCTAssertFalse(SPSessionStateIsTerminal(@"unknown"));
    XCTAssertFalse(SPSessionStateIsTerminal(@""));
    XCTAssertFalse(SPSessionStateIsTerminal(nil));
}

- (void)testCancelledIsTerminalButDefersConfigReload {
    // "cancelled" settles the session (the cancel hotkey must disarm) but the
    // Rust core follows it with "idle" almost immediately, so config reloads
    // keep waiting for the follow-up state.
    XCTAssertTrue(SPSessionStateIsTerminal(@"cancelled"));
    XCTAssertFalse(SPSessionStateAllowsConfigReload(@"cancelled"));
}

- (void)testCancelPressActionAbortsInFlightSessions {
    XCTAssertEqual(SPCancelPressActionForState(@"recording_hold", YES), SPCancelPressActionAbort);
    XCTAssertEqual(SPCancelPressActionForState(@"recording_toggle", YES), SPCancelPressActionAbort);
    XCTAssertEqual(SPCancelPressActionForState(@"finalizing_asr", YES), SPCancelPressActionAbort);
    XCTAssertEqual(SPCancelPressActionForState(@"correcting", YES), SPCancelPressActionAbort);
    XCTAssertEqual(SPCancelPressActionForState(@"preparing_paste", YES), SPCancelPressActionAbort);
}

- (void)testCancelPressActionDisarmsSettledSessions {
    XCTAssertEqual(SPCancelPressActionForState(@"idle", YES), SPCancelPressActionDisarm);
    XCTAssertEqual(SPCancelPressActionForState(@"failed", YES), SPCancelPressActionDisarm);
    XCTAssertEqual(SPCancelPressActionForState(@"error", YES), SPCancelPressActionDisarm);
    XCTAssertEqual(SPCancelPressActionForState(@"cancelled", YES), SPCancelPressActionDisarm);
}

- (void)testCancelPressActionDisarmsOnUnknownState {
    // An armed handler with no known session state is stale; disarm quietly
    // rather than firing the abort side effects (stop cue, overlay dismiss).
    XCTAssertEqual(SPCancelPressActionForState(@"", YES), SPCancelPressActionDisarm);
    XCTAssertEqual(SPCancelPressActionForState(nil, YES), SPCancelPressActionDisarm);
}

- (void)testCancelPressActionIgnoresSupersededTokens {
    XCTAssertEqual(SPCancelPressActionForState(@"recording_hold", NO), SPCancelPressActionIgnore);
    XCTAssertEqual(SPCancelPressActionForState(@"idle", NO), SPCancelPressActionIgnore);
}

#pragma mark - Cancel hotkey lifecycle

- (void)testSilentSessionSettleDisarmsCancelKey {
    // Regression: a silent recording settles with only a state change — no
    // final text, no error. The armed handler used to survive it and swallow
    // the cancel key (default ESC) system-wide until a later session settled.
    SPAppDelegateCancelLifecycleTestProxy *proxy = [SPAppDelegateCancelLifecycleTestProxy new];
    proxy.sessionState = @"recording_hold";
    proxy.currentSessionToken = 1;
    proxy.cancelArmed = YES;

    [proxy rustBridgeDidChangeState:@"idle"];

    XCTAssertFalse(proxy.cancelArmed);
    XCTAssertEqual(proxy.abortCount, 0);
}

- (void)testInFlightStateChangesKeepCancelKeyArmed {
    SPAppDelegateCancelLifecycleTestProxy *proxy = [SPAppDelegateCancelLifecycleTestProxy new];
    proxy.sessionState = @"recording_hold";
    proxy.currentSessionToken = 1;
    proxy.cancelArmed = YES;

    [proxy rustBridgeDidChangeState:@"finalizing_asr"];
    [proxy rustBridgeDidChangeState:@"correcting"];
    [proxy rustBridgeDidChangeState:@"preparing_paste"];

    XCTAssertTrue(proxy.cancelArmed);
}

- (void)testStaleCancelPressDisarmsWithoutAborting {
    // Self-heal: if a stale handler is still armed after the session settled,
    // the first cancel press must disarm it instead of early-returning and
    // leaving the key swallowed forever.
    SPAppDelegateCancelLifecycleTestProxy *proxy = [SPAppDelegateCancelLifecycleTestProxy new];
    proxy.sessionState = @"idle";
    proxy.currentSessionToken = 1;
    proxy.cancelArmed = YES;

    [proxy cancelActiveSessionWithToken:1];

    XCTAssertFalse(proxy.cancelArmed);
    XCTAssertEqual(proxy.abortCount, 0);
}

- (void)testCancelPressWithStaleTokenLeavesNewSessionArmed {
    // A cancel dispatched for an old session must not disarm the handler the
    // new session just armed.
    SPAppDelegateCancelLifecycleTestProxy *proxy = [SPAppDelegateCancelLifecycleTestProxy new];
    proxy.sessionState = @"recording_hold";
    proxy.currentSessionToken = 2;
    proxy.cancelArmed = YES;

    [proxy cancelActiveSessionWithToken:1];

    XCTAssertTrue(proxy.cancelArmed);
    XCTAssertEqual(proxy.abortCount, 0);
}

- (void)testCancelPressAbortsActiveSession {
    SPAppDelegateCancelLifecycleTestProxy *proxy = [SPAppDelegateCancelLifecycleTestProxy new];
    proxy.sessionState = @"recording_toggle";
    proxy.currentSessionToken = 1;
    proxy.cancelArmed = YES;

    [proxy cancelActiveSessionWithToken:1];

    XCTAssertEqual(proxy.abortCount, 1);
    XCTAssertFalse(proxy.cancelArmed);
    XCTAssertEqualObjects(proxy.sessionState, @"idle");
}

- (void)testModifierReleaseDebounceDoesNotEndHoldWhileModifierStillDown {
    SPInstallCurrentModifierFlagsStub();

    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;
    SPStubbedCurrentModifierFlags = monitor.targetModifierFlag;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor holdTimerFired];

    [monitor setTriggerDown:NO];
    [monitor scheduleModifierRelease];

    XCTestExpectation *expectation = [self expectationWithDescription:@"release verification window"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XCTAssertEqual(delegate.holdStartCount, 1);
        XCTAssertEqual(delegate.holdEndCount, 0);
        [expectation fulfill];
    });

    [self waitForExpectations:@[expectation] timeout:1.0];
}

- (void)testModifierReleaseDebounceIgnoresBriefFalseRelease {
    SPInstallCurrentModifierFlagsStub();

    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;
    SPStubbedCurrentModifierFlags = 0;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor holdTimerFired];

    [monitor setTriggerDown:NO];
    [monitor scheduleModifierRelease];

    XCTestExpectation *expectation = [self expectationWithDescription:@"release debounce window"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SPStubbedCurrentModifierFlags = monitor.targetModifierFlag;
        [monitor setTriggerDown:YES];
        [monitor handleTriggerDown];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XCTAssertEqual(delegate.holdStartCount, 1);
        XCTAssertEqual(delegate.holdEndCount, 0);
        [expectation fulfill];
    });

    [self waitForExpectations:@[expectation] timeout:1.0];
}

- (void)testModifierReleaseDebounceEndsHoldWhenReleasePersists {
    SPInstallCurrentModifierFlagsStub();

    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;
    SPStubbedCurrentModifierFlags = 0;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor holdTimerFired];

    [monitor setTriggerDown:NO];
    [monitor scheduleModifierRelease];

    XCTestExpectation *expectation = [self expectationWithDescription:@"release debounce fires"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XCTAssertEqual(delegate.holdStartCount, 1);
        XCTAssertEqual(delegate.holdEndCount, 1);
        [expectation fulfill];
    });

    [self waitForExpectations:@[expectation] timeout:1.0];
}

#pragma mark - Trigger resync after event gaps

- (void)testResyncPolicyReleasesWhenTriggerStuckAfterLostRelease {
    XCTAssertEqual(SPTriggerResyncActionFor(YES, YES, NO, YES),
                   SPTriggerResyncActionScheduleRelease);
    XCTAssertEqual(SPTriggerResyncActionFor(YES, YES, NO, NO),
                   SPTriggerResyncActionReleaseNow);
}

- (void)testResyncPolicyKeepsHoldWhileTriggerPhysicallyDown {
    XCTAssertEqual(SPTriggerResyncActionFor(YES, YES, YES, YES), SPTriggerResyncActionNone);
    XCTAssertEqual(SPTriggerResyncActionFor(YES, YES, YES, NO), SPTriggerResyncActionNone);
}

- (void)testResyncPolicyNeverSynthesizesPress {
    // A lost keyDown must not conjure a session out of a state poll — a
    // phantom recording is far worse than asking the user to press again.
    // Only the release direction self-heals.
    XCTAssertEqual(SPTriggerResyncActionFor(YES, NO, YES, YES), SPTriggerResyncActionNone);
    XCTAssertEqual(SPTriggerResyncActionFor(YES, NO, NO, YES), SPTriggerResyncActionNone);
}

- (void)testResyncPolicyInertWhenMonitorStopped {
    XCTAssertEqual(SPTriggerResyncActionFor(NO, YES, NO, YES), SPTriggerResyncActionNone);
    XCTAssertEqual(SPTriggerResyncActionFor(NO, YES, NO, NO), SPTriggerResyncActionNone);
}

- (void)testResyncHealsHoldStuckAfterReleaseLostInTapGap {
    // Regression: the trigger-release FlagsChanged can be dropped while the
    // event tap is being torn down and rebuilt for a mode switch (arming the
    // ESC cancel key at session start upgrades the listen-only tap to an
    // active one) — the NSEvent monitor copy is discarded too because the
    // new tap is already enabled by the time it runs. triggerDown then stays
    // YES and the hold session records until the user aborts. Resync must
    // observe the released physical state and run the normal debounced
    // release path.
    SPInstallCurrentModifierFlagsStub();

    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;
    SPStubbedCurrentModifierFlags = monitor.targetModifierFlag;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor holdTimerFired];

    // Key physically released, but the release event never arrived.
    SPStubbedCurrentModifierFlags = 0;

    // Event-driven wait: the debounced release hops global queue -> main run
    // loop, and a starved CI runner can delay it past any fixed check point
    // (observed 1.2s on a shared runner). Fulfill from the delegate instead
    // of racing a second timer against the debounce.
    XCTestExpectation *expectation = [self expectationWithDescription:@"resync release fires"];
    delegate.onHoldEnd = ^{ [expectation fulfill]; };

    [monitor resyncTriggerStateAfterEventGap];

    [self waitForExpectations:@[expectation] timeout:3.0];
    XCTAssertEqual(delegate.holdStartCount, 1);
    XCTAssertEqual(delegate.holdEndCount, 1);
    XCTAssertFalse(monitor.triggerDown);
}

- (void)testResyncLeavesActiveHoldAloneWhileKeyStillDown {
    SPInstallCurrentModifierFlagsStub();

    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeHold;
    SPStubbedCurrentModifierFlags = monitor.targetModifierFlag;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor holdTimerFired];

    [monitor resyncTriggerStateAfterEventGap];

    XCTestExpectation *expectation = [self expectationWithDescription:@"no spurious release"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XCTAssertEqual(delegate.holdStartCount, 1);
        XCTAssertEqual(delegate.holdEndCount, 0);
        XCTAssertTrue(monitor.triggerDown);
        [expectation fulfill];
    });

    [self waitForExpectations:@[expectation] timeout:1.0];
}

- (void)testToggleModeDoesNotEnterHoldFlowAfterLongPress {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeToggle;

    [monitor setTriggerDown:YES];
    [monitor handleTriggerDown];
    [monitor holdTimerFired];

    XCTAssertEqual(delegate.holdStartCount, 0);
    XCTAssertEqual(delegate.tapStartCount, 0);

    [monitor setTriggerDown:NO];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.holdStartCount, 0);
    XCTAssertEqual(delegate.holdEndCount, 0);
    XCTAssertEqual(delegate.tapStartCount, 1);
    XCTAssertEqual(delegate.tapEndCount, 0);
}

- (void)testDoubleTapModeWaitsForSecondTapBeforeStarting {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeDoubleTap;

    [monitor handleTriggerDown];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.triggerBeginCount, 0);
    XCTAssertEqual(delegate.tapStartCount, 0);

    [monitor doubleTapTimerFired];
    [monitor handleTriggerDown];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.triggerBeginCount, 0);
    XCTAssertEqual(delegate.tapStartCount, 0);
}

- (void)testDoubleTapModeStartsOnSecondTapAndStopsOnNextSingleTap {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeDoubleTap;

    [monitor handleTriggerDown];
    [monitor handleTriggerUp];
    [monitor handleTriggerDown];

    XCTAssertEqual(delegate.triggerBeginCount, 1);
    XCTAssertEqual(delegate.tapStartCount, 0);

    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.tapStartCount, 1);
    XCTAssertEqual(delegate.tapEndCount, 0);

    [monitor handleTriggerDown];

    XCTAssertEqual(delegate.tapEndCount, 0);

    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.tapStartCount, 1);
    XCTAssertEqual(delegate.tapEndCount, 1);
}

- (void)testDoubleTapModeDoesNotStopRecordingForCommandShortcut {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeDoubleTap;

    [monitor handleTriggerDown];
    [monitor handleTriggerUp];
    [monitor handleTriggerDown];
    [monitor handleTriggerUp];
    XCTAssertEqual(delegate.tapStartCount, 1);

    [monitor handleTriggerDown];
    NSEvent *commandC = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                         location:NSZeroPoint
                                    modifierFlags:NSEventModifierFlagCommand
                                        timestamp:0
                                     windowNumber:0
                                          context:nil
                                       characters:@"c"
                      charactersIgnoringModifiers:@"c"
                                         isARepeat:NO
                                           keyCode:8];
    [monitor handleNSEvent:commandC];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.tapEndCount, 0);

    [monitor handleTriggerDown];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.tapEndCount, 1);
}

- (void)testDoubleTapModeCancelsCandidateWhenAnotherKeyIsPressed {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeDoubleTap;

    [monitor handleTriggerDown];
    [monitor cancelDoubleTapCandidateForInterveningInput];
    [monitor handleTriggerUp];
    [monitor handleTriggerDown];
    [monitor handleTriggerUp];

    XCTAssertEqual(delegate.triggerBeginCount, 0);
    XCTAssertEqual(delegate.triggerCancelCount, 0);
    XCTAssertEqual(delegate.tapStartCount, 0);
}

- (void)testDoubleTapModeCancelsPreCaptureIfSecondTapBecomesShortcut {
    SPHotkeyMonitorTestDelegate *delegate = [SPHotkeyMonitorTestDelegate new];
    SPHotkeyMonitor *monitor = [[SPHotkeyMonitor alloc] initWithDelegate:delegate];
    [monitor setRunning:YES];
    monitor.triggerMode = SPHotkeyTriggerModeDoubleTap;

    [monitor handleTriggerDown];
    [monitor handleTriggerUp];
    [monitor handleTriggerDown];
    [monitor cancelDoubleTapCandidateForInterveningInput];

    XCTAssertEqual(delegate.triggerBeginCount, 1);
    XCTAssertEqual(delegate.triggerCancelCount, 1);
    XCTAssertEqual(delegate.tapStartCount, 0);
}

@end
